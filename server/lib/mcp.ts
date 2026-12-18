import { createHash } from 'node:crypto';
import { createMcpHandler, McpServer, ProtocolError, type AuthInfo } from '@modelcontextprotocol/server';
import { z } from 'zod';
import {
  changesQuery, dailySummaryQuery, filters, healthNotesQuery,
  historyQuery, logHealthNoteInput, metrics, subscription, subscriptionIdentity, eventName, wellnessTrendsQuery
} from './contracts.js';
import { callbackURL, encryptSecret, verifyCallback, type Config } from './delivery.js';
import { STATIC_MCP_CLIENT } from './oauth.js';
import { subscriptionId, type Store } from './store.js';

// Reuse a recent successful challenge only for an identical subscription and signing key.
const verified = new WeakMap<Store, Map<string, number>>();

// Fail closed: every authenticated request carries authInfo, so a missing one is a wiring bug, not legacy access.
function subscriptionOwner(authInfo: AuthInfo | undefined) {
  if (!authInfo?.clientId) throw new Error('MCP request is missing authentication');
  return authInfo.clientId === STATIC_MCP_CLIENT ? null : authInfo.clientId;
}

export function mcpHandler(store: Store, config: Config, send: typeof fetch) {
  return createMcpHandler(({ authInfo }) => {
    const owner = subscriptionOwner(authInfo);
    const server = new McpServer({ name: 'pulsewire', version: '1.0.0' });
    server.registerTool('get_latest_health', {
      description: 'Latest uploaded sample per selected metric, plus phone-calculated stress/energy estimates in sync.estimates. Empty metrics means all metrics. Check individual timestamps; these are measurements, not daily totals or validated stress/energy scores.',
      inputSchema: filters,
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async ({ metrics }) => {
      const result = { samples: await store.latest(metrics), sync: await store.status() };
      return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
    });
    server.registerTool('get_health_history', {
      description: 'Read all uploaded sample types over a date range, including sleep stages, workouts, HRV, heart rate, activity and energy burned. Follow nextCursor until null. Deleted records are excluded. Do not sum overlapping records blindly.',
      inputSchema: historyQuery,
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async input => {
      try {
        const result = await store.history(input);
        return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
      } catch (error) {
        if (error instanceof SyntaxError || error instanceof z.ZodError) {
          return { isError: true, content: [{ type: 'text', text: 'Invalid history cursor' }] };
        }
        throw error;
      }
    });
    server.registerTool('get_sync_status', {
      description: 'Inspect last upload, enabled metrics, freshness and pending or exhausted notification deliveries. Data may be absent because no measurement exists or HealthKit access was withheld.',
      inputSchema: z.object({}),
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async () => {
      const result = { ...await store.status(), supportedMetrics: metrics,
        derivedScores: { stress: 'Phone-calculated approximate physiological activation; see estimates', energy: 'Phone-calculated approximate recovery battery; see estimates. Active Energy samples are calories, not this score.' } };
      return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
    });
    server.registerTool('get_health_changes', {
      description: 'Incremental health sync by upload revision, including late-arriving old measurements and deletions. First call without cursor reads all retained state. Apply samples by type/UUID, remove deletedSamples, save returned cursor after processing, and continue while hasMore. Keep metrics unchanged for a cursor. Intermediate versions may coalesce into the current state. Also read estimates on every response, even when samples are empty; these phone-calculated stress/energy scores match Slack and have independent validity timestamps.',
      inputSchema: changesQuery,
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async input => {
      try {
        const result = await store.changes(input);
        return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
      } catch (error) {
        if (error instanceof SyntaxError || error instanceof z.ZodError) {
          return { isError: true, content: [{ type: 'text', text: 'Invalid changes cursor' }] };
        }
        throw error;
      }
    });
    server.registerTool('get_daily_summary', {
      description: 'Per-day rolled-up health summary over a date range (up to 92 days) with single-source HealthKit provenance deduplication, unioned sleep duration/timing, heart/HRV/vitals medians, activity/workouts, and any logged context notes.',
      inputSchema: dailySummaryQuery,
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async input => {
      try {
        const result = await store.dailySummary(input);
        return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
      } catch (error) {
        if (error instanceof RangeError) {
          return { isError: true, content: [{ type: 'text', text: 'Invalid timezone identifier' }] };
        }
        throw error;
      }
    });
    server.registerTool('get_wellness_trends', {
      description: 'Daily history across versions and averages for the latest algorithm only (summary.daysInAverages) of phone-calculated wellness estimates over the past 1-60 days, including stress, energy, readiness (7d rolling HRV vs 60d SWC), sleep regularity (SRI), sleeping HR, TRIMP workload ratio, and overnight vitals status.',
      inputSchema: wellnessTrendsQuery,
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async input => {
      const result = await store.wellnessTrends(input);
      return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
    });
    server.registerTool('log_health_note', {
      description: 'Record a lightweight lifestyle or symptom context tag/note (e.g. alcohol, late_meal, caffeine, travel, sick, hard_workout, high_stress) to correlate with overnight HRV, sleeping HR, temperature, and energy trends.',
      inputSchema: logHealthNoteInput,
      annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false }
    }, async input => {
      const result = await store.logNote(input);
      return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
    });
    server.registerTool('get_health_notes', {
      description: 'Query logged lifestyle or symptom context notes and tags by date range and optional tag filter.',
      inputSchema: healthNotesQuery,
      annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }
    }, async input => {
      const result = { notes: await store.getNotes(input) };
      return { content: [{ type: 'text', text: JSON.stringify(result) }], structuredContent: result };
    });

    if (config.MCP_EVENTS_ENABLED === 'true') {
      const capabilities = { experimental: { 'pulsewire/mcp-events': {} }, events: {} };
      server.server.registerCapabilities(capabilities);
      server.server.setRequestHandler('events/list', { params: z.object({}) }, async () => ({
        events: eventName.options.map(name => ({
          name,
          description: name === 'wellness.updated'
            ? 'The phone uploaded a wellness estimate snapshot. Check get_sync_status for availability and freshness. No scores in the notification.'
            : 'Health samples, deletions or estimates arrived. Optional metrics restrict notifications to matching samples and deletions. Use get_health_changes for details.',
          delivery: ['webhook'],
          inputSchema: z.toJSONSchema(name === 'wellness.updated' ? z.strictObject({}) : filters.strict(), { io: 'input' }),
          payloadSchema: {
            type: 'object',
            properties: {
              batchId: { type: 'string' }, metrics: { type: 'array', items: { type: 'string' } },
              sampleCount: { type: 'integer' }, deletionCount: { type: 'integer' }, estimatesUpdated: { type: 'boolean' }
            },
            required: ['batchId', 'metrics', 'sampleCount', 'deletionCount'], additionalProperties: false
          }
        }))
      }));
      server.server.setRequestHandler('events/subscribe', { params: subscription }, async input => {
        if (!config.EVENT_SECRET_KEY) throw new ProtocolError(-32603, 'Event encryption is not configured');
        let url: string;
        try { url = callbackURL(input.delivery.url, config.EVENT_CALLBACK_ORIGINS.split(',').map(value => value.trim())); }
        catch { throw new ProtocolError(-32015, 'CallbackEndpointError', { reason: 'url_rejected' }); }
        const types = input.name === 'health.updated' ? input.arguments.metrics : [];
        const id = subscriptionId(url, types, input.name, owner);
        const key = createHash('sha256').update(id).update(input.delivery.secret).digest('hex');
        const cache = verified.get(store) ?? new Map<string, number>();
        if ((cache.get(key) ?? 0) <= Date.now()) {
          try { await verifyCallback(url, input.delivery.secret, id, send); }
          catch { throw new ProtocolError(-32015, 'CallbackEndpointError', { reason: 'challenge_failed' }); }
          if (cache.size >= 128) cache.clear();
          cache.set(key, Date.now() + 5 * 60_000);
          verified.set(store, cache);
        }
        // Callback verification awaits a remote service. The owner may revoke access while it runs.
        if (owner !== null && (!authInfo || store.oauthAccessClient(createHash('sha256').update(authInfo.token).digest('hex')) !== owner)) {
          throw new ProtocolError(-32001, 'Authorization expired. Reconnect the assistant.');
        }
        const lifetime = Math.min(86_400_000, input.ttlMs ?? 86_400_000);
        return store.subscribe(url, encryptSecret(input.delivery.secret, config.EVENT_SECRET_KEY), types, lifetime, input.name, owner);
      });
      server.server.setRequestHandler('events/unsubscribe', {
        params: subscriptionIdentity.and(z.object({ delivery: z.object({ url: z.url(), mode: z.literal('webhook').optional() }) }))
      }, async input => {
        const types = input.name === 'health.updated' ? input.arguments.metrics : [];
        await store.unsubscribe(new URL(input.delivery.url).toString(), types, input.name, owner);
        return {};
      });
    }
    return server;
  }, { legacy: 'stateless', maxRequestBodySize: 65536 });
}
