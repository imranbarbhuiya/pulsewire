import { DurableObject } from 'cloudflare:workers';
import { createApp } from '../lib/app.js';
import { configSchema, dispatch } from '../lib/delivery.js';
import { Store, type SqlDriver } from '../lib/store.js';

export interface Env {
  PULSEWIRE_HUB: DurableObjectNamespace<PulsewireHub>;
  PUBLIC_URL?: string;
  INGEST_TOKEN?: string;
  MCP_TOKEN?: string;
  MCP_APPROVAL_TOKEN?: string;
  CRON_SECRET?: string;
  GROK_WEBHOOK_URL?: string;
  GROK_WEBHOOK_TOKEN?: string;
  GROK_WEBHOOK_SECRET?: string;
  GROK_MIN_INTERVAL_SECONDS?: string;
  MCP_EVENTS_ENABLED?: string;
  EVENT_CALLBACK_ORIGINS?: string;
  EVENT_SECRET_KEY?: string;
  MANAGEMENT_TOKEN?: string;
}

export class PulsewireHub extends DurableObject<Env> {
  private readonly store: Store;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    const driver: SqlDriver = {
      exec: (sql, ...params) => ctx.storage.sql.exec(sql, ...params).toArray() as Record<string, unknown>[],
      transaction: fn => ctx.storage.transactionSync(fn)
    };
    this.store = new Store(driver);
  }

  private async scheduleNextAlarm(eventsEnabled: boolean) {
    const nextMs = this.store.nextWakeupMs(eventsEnabled);
    if (nextMs !== null) {
      const current = await this.ctx.storage.getAlarm();
      if (!current || current <= Date.now() || current > nextMs) await this.ctx.storage.setAlarm(nextMs);
    }
  }

  override async fetch(request: Request): Promise<Response> {
    const parsed = configSchema.safeParse(this.env);
    if (!parsed.success) {
      return Response.json(
        { error: 'Server configuration incomplete' },
        { status: 503, headers: { 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' } }
      );
    }
    const config = parsed.data;
    const eventsEnabled = config.MCP_EVENTS_ENABLED === 'true';
    const app = createApp(this.store, config, task => {
      this.ctx.waitUntil(
        task
          .catch(() => undefined)
          .finally(() => this.scheduleNextAlarm(eventsEnabled).catch(() => undefined))
      );
    });
    const response = await app(request);
    const path = new URL(request.url).pathname;
    if (path === '/api/dispatch' || (request.method === 'POST' && response.status < 400 &&
        ['/api/manage', '/oauth/authorize', '/oauth/token', '/api/mcp'].includes(path))) {
      // Do not turn a committed, non-repeatable grant response into a failure if alarm setup fails.
      this.ctx.waitUntil(this.scheduleNextAlarm(eventsEnabled).catch(() => undefined));
    }
    return response;
  }

  override async alarm(): Promise<void> {
    const parsed = configSchema.safeParse(this.env);
    if (!parsed.success) return;
    const config = parsed.data;
    await dispatch(this.store, config);
    await this.store.cleanup();
    await this.scheduleNextAlarm(config.MCP_EVENTS_ENABLED === 'true');
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname.startsWith('/api/') || url.pathname.startsWith('/.well-known/') || url.pathname.startsWith('/oauth/')) {
      const stub = env.PULSEWIRE_HUB.getByName('personal');
      return stub.fetch(request);
    }
    return new Response(null, { status: 404, headers: { 'cache-control': 'no-store' } });
  }
};
