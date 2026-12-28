import assert from 'node:assert/strict';
import { createHash, createHmac, randomUUID } from 'node:crypto';
import { DatabaseSync, type SQLInputValue } from 'node:sqlite';
import { after, beforeEach, test } from 'node:test';
import { createApp } from '../lib/app.js';
import { metrics, payload } from '../lib/contracts.js';
import { callbackURL, configSchema, dispatch, encryptSecret, signingHeaders, verifyCallback } from '../lib/delivery.js';
import { Store, type SqlDriver } from '../lib/store.js';

const db = new DatabaseSync(':memory:');
const driver: SqlDriver = {
  exec(sql, ...params) {
    // Durable Objects reject compound SELECTs with more than five terms; plain SQLite allows 500.
    assert.ok(sql.split(/\bUNION\b/i).length <= 5, 'Too many terms in compound SELECT');
    const stmt = db.prepare(sql);
    if (/^\s*(SELECT|WITH|PRAGMA)\b/i.test(sql) || /\bRETURNING\b/i.test(sql)) {
      return stmt.all(...(params as SQLInputValue[])) as Record<string, unknown>[];
    }
    stmt.run(...(params as SQLInputValue[]));
    return [];
  },
  transaction(fn) {
    db.exec('BEGIN');
    try {
      const result = fn();
      db.exec('COMMIT');
      return result;
    } catch (error) {
      db.exec('ROLLBACK');
      throw error;
    }
  }
};
const store = new Store(driver);
const config = configSchema.parse({
  PUBLIC_URL: 'https://pulsewire.example.invalid',
  INGEST_TOKEN: 'synthetic-ingest-token-never-use-0000',
  MCP_TOKEN: 'synthetic-mcp-token-never-use-000000',
  MCP_APPROVAL_TOKEN: 'synthetic-new-approval-never-use-000000',
  CRON_SECRET: 'synthetic-cron-token-never-use-00000',
  GROK_WEBHOOK_URL: 'https://grok.example.invalid/webhook',
  GROK_WEBHOOK_SECRET: `whsec_${Buffer.alloc(32, 7).toString('base64')}`,
  MCP_EVENTS_ENABLED: 'true',
  EVENT_CALLBACK_ORIGINS: 'https://callback.example.invalid',
  EVENT_SECRET_KEY: 'ab'.repeat(32)
});
const date = '2026-01-01T12:00:00Z';
function body(type = 'Steps', id = randomUUID()) {
  return payload.parse({ version: 1, deviceTimezone: 'UTC', syncTimestamp: date,
    enabledMetrics: [...metrics], samples: [{ id, type, timestamp: date, value: 123, unit: 'count' }], deletedSamples: [] });
}
async function ingest(input = body(), id = randomUUID(), grok = true) {
  return store.ingest(id, createHash('sha256').update(JSON.stringify(input)).digest('hex'), input, grok);
}
const tasks: Promise<unknown>[] = [];
const noNetwork: typeof fetch = async () => { throw new Error('Tests must not contact the network'); };
function app(send: typeof fetch = noNetwork) {
  return createApp(store, config, task => { tasks.push(task); }, send);
}
function request(path: string, content: unknown, token = config.INGEST_TOKEN, id: string = randomUUID()) {
  return new Request(`${config.PUBLIC_URL}${path}`, { method: 'POST', headers: {
    'content-type': 'application/json', 'x-pulsewire-token': token, 'idempotency-key': id
  }, body: JSON.stringify(content) });
}
let key: string | undefined;
function directKey() {
  return key ??= store.access.createKey('Direct assistant', config.PUBLIC_URL + '/api/mcp',
    { permissions: { mode: 'full' }, duration: 'ongoing' }).key;
}
function grantFor(token = directKey()) {
  const grant = store.access.resolve(token, config.PUBLIC_URL + '/api/mcp');
  assert.ok(grant);
  return grant;
}
function rpc(method: string, params: Record<string, unknown> = {}, modern = true, token = directKey()) {
  return new Request(`${config.PUBLIC_URL}/api/mcp`, { method: 'POST', headers: {
    'content-type': 'application/json', accept: 'application/json, text/event-stream',
    authorization: `Bearer ${token}`,
    ...(modern ? { 'mcp-protocol-version': '2026-07-28', 'mcp-method': method,
      ...(method === 'tools/call' && typeof params.name === 'string' ? { 'mcp-name': params.name } : {}) } : {})
  }, body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params: { ...params,
    ...(modern ? { _meta: { 'io.modelcontextprotocol/protocolVersion': '2026-07-28',
      'io.modelcontextprotocol/clientInfo': { name: 'synthetic-test', version: '1' },
      'io.modelcontextprotocol/clientCapabilities': {} } } : {}) } }) });
}
async function rpcBody(response: Response) {
  assert.equal(response.status, 200);
  const text = await response.text();
  return JSON.parse(text.startsWith('event:') || text.startsWith('data:')
    ? text.split('\n').find(line => line.startsWith('data:'))!.slice(5) : text);
}

beforeEach(async () => {
  await Promise.all(tasks.splice(0));
  key = undefined;
  db.exec('DELETE FROM approval_code; DELETE FROM spent_refresh; DELETE FROM assistant_cursors; DELETE FROM assistant_grants; DELETE FROM deliveries; DELETE FROM events; DELETE FROM subscriptions; DELETE FROM samples; DELETE FROM sample_total; DELETE FROM batches; DELETE FROM context_notes; DELETE FROM oauth_codes; DELETE FROM oauth_tokens; DELETE FROM oauth_clients; UPDATE delivery_gate SET next_grok_at_ms = 0; UPDATE event_activity SET last_event_at_ms = NULL, last_failure_at_ms = NULL;');
});
after(async () => { await Promise.all(tasks); db.close(); });

test('schema initialization is repeatable, stores every metric and reports configured metrics', async () => {
  store.init();
  for (const type of metrics) await ingest(body(type), randomUUID(), false);
  assert.equal((await store.latest([])).length, metrics.length);
  assert.equal((await store.status()).sampleCount, metrics.length);
  assert.deepEqual((await store.status()).enabledMetrics, [...metrics]);
});

test('idempotency is durable and conflicting reuse cannot change samples or enqueue events', async () => {
  const id = randomUUID();
  const input = body();
  assert.deepEqual(await ingest(input, id), { duplicate: false, conflict: false });
  assert.deepEqual(await ingest(input, id), { duplicate: true, conflict: false });
  assert.deepEqual(await ingest(body('Heart Rate'), id), { duplicate: true, conflict: true });
  assert.equal((await store.latest([])).length, 1);
  assert.equal((await store.claim()).length, 1);
});

test('a failed database batch rolls back its receipt, samples and notification together', async () => {
  const input = body();
  const item = input.samples[0];
  assert.ok(item);
  const id = randomUUID();
  await assert.rejects(ingest({ ...input, samples: [item, item] }, id));
  assert.equal((await store.status()).sampleCount, 0);
  assert.deepEqual(await store.claim(), []);
  assert.deepEqual(await ingest(input, id), { duplicate: false, conflict: false });
});

test('deletions remove stored data and tombstones block delayed resurrection', async () => {
  const input = body();
  const item = input.samples[0];
  assert.ok(item?.id);
  await ingest(input);
  await ingest(payload.parse({ ...input, samples: [], deletedSamples: [{ id: item.id, type: item.type }] }));
  await ingest(input);
  assert.deepEqual(await store.latest([]), []);
  const records = driver.exec('SELECT data FROM samples');
  assert.equal(records[0]?.['data'], null);
});

test('the stored sample count follows inserts, repeats, deletions, tombstones and erasure', async () => {
  const count = async () => {
    const { sampleCount } = await store.status();
    assert.equal(sampleCount, driver.exec('SELECT COUNT(*) AS c FROM samples WHERE deleted = 0')[0]?.['c']);
    return sampleCount;
  };
  const first = body();
  const item = first.samples[0]!;
  await ingest(first);
  assert.equal(await count(), 1);
  await ingest(body('Heart Rate'));
  await ingest({ ...first, samples: [{ ...item, value: 5 }] });
  assert.equal(await count(), 2);
  const deletion = { ...first, samples: [], deletedSamples: [{ id: item.id!, type: item.type }, { id: randomUUID(), type: item.type }] };
  await ingest(deletion);
  await ingest(deletion);
  await ingest(first);
  assert.equal(await count(), 1);
  // A receiver from before the counter existed starts from its real count.
  db.exec('DROP TABLE sample_total');
  store.init();
  store.init();
  assert.equal(await count(), 1);
  store.eraseHistory();
  assert.equal(await count(), 0);
});

test('changes for common and rare metrics return every row once in revision order', async () => {
  const many = () => payload.parse({ ...body(), samples: Array.from({ length: 300 }, () => body('Heart Rate').samples[0]) });
  await ingest(many());
  await ingest(body('VO2 Max'));
  await ingest(many());
  for (const [types, total] of [[['Heart Rate'], 600], [['VO2 Max'], 1], [['Heart Rate', 'VO2 Max'], 601], [[], 601]] as const) {
    const seen: string[] = [];
    let cursor: string | undefined;
    for (let more = true; more;) {
      const page = await store.changes({ metrics: [...types], limit: 250, cursor });
      seen.push(...page.samples.map(item => item.id!));
      cursor = page.cursor ?? undefined;
      more = page.hasMore;
    }
    assert.equal(seen.length, total);
    assert.equal(new Set(seen).size, total);
    const head = await store.changes({ metrics: [...types], limit: 1, headOnly: true });
    assert.equal(head.cursor, cursor);
  }
});

test('the next wake-up covers each kind of expiring record', async () => {
  assert.equal(store.nextWakeupMs(true), null);
  const now = Date.now();
  await ingest(body(), randomUUID(), false);
  const created = Number(driver.exec('SELECT created_at_ms FROM events')[0]?.['created_at_ms']);
  assert.equal(store.nextWakeupMs(true, now), created + 7 * 86_400_000);
  db.prepare("INSERT INTO oauth_codes(code_hash, client_id, redirect_uri, code_challenge, expires_at_ms) VALUES ('h', 'c', 'r', 'x', ?)")
    .run(now + 60_000);
  assert.equal(store.nextWakeupMs(true, now), now + 60_000);
});

test('history pagination handles equal timestamps without missing types or IDs', async () => {
  const id = randomUUID();
  for (const type of ['Steps', 'Heart Rate', 'HRV (RMSSD)']) await ingest(body(type, id));
  const first = await store.history({ from: date, to: date, metrics: [], limit: 2 });
  assert.equal(first.samples.length, 2);
  assert.ok(first.nextCursor);
  const second = await store.history({ from: date, to: date, metrics: [], limit: 2, cursor: first.nextCursor });
  assert.equal(second.samples.length, 1);
  assert.equal(second.nextCursor, null);
  assert.equal(new Set([...first.samples, ...second.samples].map(item => item.type)).size, 3);
  const filtered = await store.history({ from: date, to: date, metrics: ['Steps'], limit: 50 });
  assert.equal(filtered.samples.length, 1);
});

test('incremental reads include late measurements and deletions after event cleanup', async () => {
  const original = body();
  const item = original.samples[0];
  assert.ok(item?.id);
  await ingest(original);
  const first = await store.changes({ metrics: [], limit: 1 });
  assert.ok(first.cursor);
  const late = body('Heart Rate');
  late.samples[0]!.timestamp = '2025-01-01T00:00:00Z';
  await ingest(late);
  await ingest({ ...original, samples: [], deletedSamples: [{ id: item.id, type: item.type }] });
  driver.exec('UPDATE events SET created_at_ms = ?', Date.now() - 8 * 86_400_000);
  await store.cleanup();
  const second = await store.changes({ metrics: [], limit: 1, cursor: first.cursor });
  assert.equal(second.samples[0]?.timestamp, '2025-01-01T00:00:00Z');
  assert.equal(second.hasMore, true);
  assert.ok(second.cursor);
  const third = await store.changes({ metrics: [], limit: 1, cursor: second.cursor });
  assert.deepEqual(third.deletedSamples, [{ id: item.id, type: item.type }]);
  assert.equal(third.hasMore, false);
  assert.ok(third.cursor);
  const quiet = await store.changes({ metrics: [], limit: 1, cursor: third.cursor });
  assert.equal(quiet.cursor, third.cursor);
  assert.deepEqual(quiet.samples, []);
});

test('head-only changes establish an opaque baseline without returning history', async () => {
  await ingest(body('Steps'));
  const head = await callTool(directKey(), 'get_health_changes', { metrics: ['Steps'], headOnly: true });
  assert.deepEqual(head.samples, []);
  assert.deepEqual(head.deletedSamples, []);
  assert.equal(head.hasMore, false);
  assert.match(head.cursor, /^[\w-]{43}$/);

  await ingest(body('Heart Rate'));
  const quiet = await callTool(directKey(), 'get_health_changes', { metrics: ['Steps'], cursor: head.cursor });
  assert.deepEqual(quiet.samples, []);
  assert.equal(quiet.hasMore, false);
  assert.equal(quiet.cursor, head.cursor);

  await ingest(body('Steps'));
  const next = await callTool(directKey(), 'get_health_changes', { metrics: ['Steps'], cursor: head.cursor });
  assert.equal(next.samples.length, 1);
  assert.equal(next.samples[0].type, 'Steps');
});

test('invalid history and changes cursors include stable rebaseline codes', async () => {
  for (const [name, args, code] of [
    ['get_health_history', { from: date, to: date, cursor: 'bad' }, 'INVALID_HISTORY_CURSOR'],
    ['get_health_changes', { cursor: 'bad' }, 'INVALID_CHANGES_CURSOR']
  ] as const) {
    const data = await rpcBody(await app()(rpc('tools/call', { name, arguments: args })));
    assert.equal(data.result.isError, true);
    assert.equal(data.result.content[0].text, name === 'get_health_history' ? 'Invalid history cursor' : 'Invalid changes cursor');
    assert.deepEqual(data.result.structuredContent, { error: {
      code, message: data.result.content[0].text, rebaseline: true
    } });
  }
});

test('empty upload updates sync freshness but produces no change notification', async () => {
  assert.equal((await store.status()).stale, true);
  const input = body();
  await ingest({ ...input, samples: [] });
  assert.equal((await store.status()).stale, false);
  assert.deepEqual(await store.claim(), []);
});

test('receiver enforces tokens, idempotency keys, schema, content type and body limit', async () => {
  const handle = app();
  assert.equal((await handle(request('/api/health', body(), config.MCP_TOKEN))).status, 401);
  assert.equal((await handle(request('/api/health', body(), config.INGEST_TOKEN, 'bad-id'))).status, 400);
  assert.equal((await handle(request('/api/health', { ...body(), samples: [{ type: 'Steps' }] }))).status, 400);
  assert.equal((await handle(new Request(`${config.PUBLIC_URL}/api/health`, { method: 'POST', headers: {
    'x-pulsewire-token': config.INGEST_TOKEN, 'content-type': 'text/plain' }, body: '{}' }))).status, 415);
  assert.equal((await handle(request('/api/health', { ...body(), padding: 'x'.repeat(1_048_576) }))).status, 413);
  const denied = await handle(new Request(`${config.PUBLIC_URL}/api/mcp`, { headers: { authorization: `Bearer ${config.INGEST_TOKEN}` } }));
  assert.equal(denied.status, 401);
  assert.equal(denied.headers.get('cache-control'), 'no-store');
});

test('synthetic test payload is accepted without persisting data or waking Grokbot', async () => {
  const input = body();
  const response = await app()(request('/api/health', { ...input, samples: [{ type: 'Steps', timestamp: date,
    value: 1234, metadata: { test: 'true' } }] }));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { test: true });
  assert.equal((await store.status()).lastReceivedAt, null);
  assert.deepEqual(await store.claim(), []);
});

test('receiver acknowledges persisted data while delivery remains retryable', async () => {
  const handle = app();
  const id = randomUUID();
  const input = body();
  assert.equal((await handle(request('/api/health', input, config.INGEST_TOKEN, id))).status, 200);
  await Promise.all(tasks.splice(0));
  assert.equal((await store.latest([])).length, 1);
  assert.equal((await store.status()).pendingDeliveries, 1);
  assert.equal((await handle(request('/api/health', body('Heart Rate'), config.INGEST_TOKEN, id))).status, 409);
});

test('leased notifications prevent overlapping claims, retry with stable IDs and fresh signatures', async () => {
  await ingest();
  const initial = await store.claim(60);
  assert.equal(initial.length, 1);
  const item = initial[0];
  assert.ok(item);
  assert.equal((await store.claim(60)).length, 0);
  await store.finish(item, 503);
  db.exec('UPDATE deliveries SET next_attempt_ms = 0; UPDATE delivery_gate SET next_grok_at_ms = 0');
  let count = 0;
  await dispatch(store, config, async (url, options) => {
    assert.equal(url, config.GROK_WEBHOOK_URL);
    assert.equal(options?.redirect, 'manual');
    const headers = new Headers(options?.headers);
    assert.equal(headers.get('webhook-id'), item.event_id);
    const signed = `${headers.get('webhook-id')}.${headers.get('webhook-timestamp')}.${options?.body}`;
    const signature = createHmac('sha256', Buffer.alloc(32, 7)).update(signed).digest('base64');
    assert.equal(headers.get('webhook-signature'), `v1,${signature}`);
    count++;
    return new Response(null, { status: 202 });
  });
  assert.equal(count, 1);
  assert.equal((await store.status()).pendingDeliveries, 0);
});

test('Grok notifications coalesce a backlog and enforce the configured interval', async () => {
  await ingest();
  await ingest(body('Heart Rate'));
  await dispatch(store, config, async () => new Response(null, { status: 202 }));
  assert.equal((await store.status()).pendingDeliveries, 0);
  await ingest(body('HRV (RMSSD)'));
  assert.equal((await store.claim()).length, 0);
  // Alarm wakeup respects the 15-minute cooldown gate
  const wakeup = store.nextWakeupMs(true);
  assert.ok(wakeup !== null && wakeup > Date.now() + 60_000);
  driver.exec('UPDATE delivery_gate SET next_grok_at_ms = 0');
  assert.equal((await store.claim()).length, 1);
});

test('Grokbot routines receive their bearer key rather than automation HMAC headers', async () => {
  await ingest();
  const botConfig = configSchema.parse({ ...config, GROK_WEBHOOK_SECRET: undefined, GROK_WEBHOOK_TOKEN: 'synthetic-bot-key' });
  let called = false;
  await dispatch(store, botConfig, async (_url, options) => {
    const headers = new Headers(options?.headers);
    assert.equal(headers.get('authorization'), 'Bearer synthetic-bot-key');
    assert.equal(headers.has('webhook-signature'), false);
    called = true;
    return new Response(null, { status: 200 });
  });
  assert.equal(called, true);
  assert.equal((await store.status()).pendingDeliveries, 0);
});

test('expired lease can be recovered and stale workers cannot acknowledge it', async () => {
  await ingest();
  const first = (await store.claim())[0];
  assert.ok(first);
  db.exec('UPDATE deliveries SET next_attempt_ms = 0; UPDATE delivery_gate SET next_grok_at_ms = 0');
  const second = (await store.claim())[0];
  assert.ok(second);
  assert.notEqual(second.lease, first.lease);
  await store.finish(first, 503);
  const row = driver.exec('SELECT lease FROM deliveries')[0];
  assert.equal(row?.['lease'], second.lease);
  await store.finish(first, 200);
  const stillOpen = driver.exec('SELECT completed, lease FROM deliveries')[0];
  assert.equal(stillOpen?.['completed'], 0);
  assert.equal(stillOpen?.['lease'], second.lease);
});

test('failed Grok webhook respects backoff instead of locking the full rate-limit interval and schedules alarm', async () => {
  await ingest();
  const first = (await store.claim(900))[0];
  assert.ok(first);
  await store.finish(first, 503);
  const gate = driver.exec('SELECT next_grok_at_ms FROM delivery_gate WHERE id = 1')[0];
  const remainingSec = (Number(gate?.['next_grok_at_ms']) - Date.now()) / 1000;
  assert.ok(remainingSec <= 20);
  const wakeup = store.nextWakeupMs(true);
  assert.ok(wakeup !== null && wakeup - Date.now() <= 20_000);
});

test('multi-metric batch with estimates persists atomically and triggers one Grok notification', async () => {
  const now = new Date();
  const measuredAt = new Date(now.getTime() - 60_000).toISOString();
  const snapshot = {
    algorithm: 'pulsewire-wellness-v2' as const, calculatedAt: now.toISOString(),
    stress: { value: 42, measuredAt, validUntil: new Date(now.getTime() + 60_000).toISOString(), confidence: 'high' as const },
    energy: { value: 78, measuredAt, validUntil: new Date(now.getTime() + 60_000).toISOString(), confidence: 'high' as const },
    state: 'ready' as const, baselineDays: 29, context: [], inputMetrics: ['Steps', 'Heart Rate'] as const
  };
  const combined = payload.parse({
    version: 1, deviceTimezone: 'UTC', syncTimestamp: now.toISOString(),
    enabledMetrics: ['Steps', 'Heart Rate'],
    estimates: snapshot,
    samples: [
      { id: randomUUID(), type: 'Steps', timestamp: measuredAt, value: 400, unit: 'count' },
      { id: randomUUID(), type: 'Heart Rate', timestamp: measuredAt, value: 64, unit: 'count/min' }
    ],
    deletedSamples: []
  });
  await ingest(combined);
  assert.equal((await store.latest([])).length, 2);
  assert.equal((await store.estimates())?.stress?.value, 42);
  const claimed = await store.claim(900);
  assert.equal(claimed.length, 1);
  assert.deepEqual([...claimed[0]!.event.data.metrics].sort(), ['Heart Rate', 'Steps']);
  assert.equal(claimed[0]!.event.data.estimatesUpdated, true);
});

test('delivery failure is bounded and terminal callback codes are not retried', async () => {
  await ingest();
  const item = (await store.claim())[0];
  assert.ok(item);
  await store.finish(item, 410);
  assert.equal((await store.status()).failedDeliveries, 1);
  assert.deepEqual(await store.claim(), []);
});

test('callback verification validates challenge and origin and signs the exact bytes', async () => {
  assert.throws(() => callbackURL('https://evil.example.invalid/hook', [config.EVENT_CALLBACK_ORIGINS]));
  assert.throws(() => callbackURL('https://user:pass@callback.example.invalid/hook', [config.EVENT_CALLBACK_ORIGINS]));
  await verifyCallback('https://callback.example.invalid/hook', config.GROK_WEBHOOK_SECRET!, 'synthetic-sub', async (_url, options) => {
    assert.equal(options?.redirect, 'manual');
    const body = JSON.parse(String(options?.body));
    assert.equal(body.type, 'verification');
    return Response.json({ challenge: body.challenge });
  });
  await assert.rejects(verifyCallback('https://callback.example.invalid/hook', config.GROK_WEBHOOK_SECRET!, 'synthetic-sub',
    async () => Response.json({ challenge: 'wrong' })));
  const first = signingHeaders('synthetic-event', '{}', config.GROK_WEBHOOK_SECRET!, 1000);
  const second = signingHeaders('synthetic-event', '{}', config.GROK_WEBHOOK_SECRET!, 2000);
  assert.notEqual(first['webhook-signature'], second['webhook-signature']);
});

test('subscriptions filter metrics, persist encrypted secrets and stop after unsubscribe or expiry', async () => {
  const url = 'https://callback.example.invalid/hook';
  const encrypted = encryptSecret(config.GROK_WEBHOOK_SECRET!, config.EVENT_SECRET_KEY!);
  const sub = await store.subscribe(url, encrypted, ['Steps'], 60_000, 'health.updated', grantFor());
  assert.deepEqual(await store.subscribe(url, encrypted, ['Steps'], 60_000, 'health.updated', grantFor()).then(value => value.id), sub.id);
  await ingest(body('Heart Rate'), randomUUID(), false);
  await ingest(body('Steps'), randomUUID(), false);
  const send: typeof fetch = async (_url, options) => {
    assert.equal(new Headers(options?.headers).get('x-mcp-subscription-id'), sub.id);
    const delivered = JSON.parse(String(options?.body));
    assert.deepEqual(delivered.data.metrics, ['Steps']);
    assert.equal(delivered.cursor, null);
    return new Response(null, { status: 200 });
  };
  await dispatch(store, config, send);
  assert.equal((await store.status()).pendingDeliveries, 0);
  assert.equal(await store.unsubscribe(url, ['Steps'], 'health.updated', grantFor()), true);
  await ingest(body(), randomUUID(), false);
  assert.deepEqual(await store.claim(), []);
  await store.subscribe(url, encrypted, [], 60_000, 'health.updated', grantFor());
  driver.exec('UPDATE subscriptions SET expires_at_ms = ?', Date.now() - 1000);
  await ingest(body(), randomUUID(), false);
  assert.deepEqual(await store.claim(), []);
});

test('MCP 2026 discovery exposes tools and optional events; legacy tools still work', async () => {
  const handle = app();
  const discovered = await rpcBody(await handle(rpc('server/discover')));
  assert.ok(discovered.result.capabilities.events);
  const listed = await rpcBody(await handle(rpc('tools/list')));
  assert.deepEqual(listed.result.tools.map((tool: { name: string }) => tool.name).sort(),
    ['get_current_scores', 'get_daily_summary', 'get_health_changes', 'get_health_history', 'get_health_notes',
      'get_latest_health', 'get_sync_status', 'get_wellness_trends', 'log_health_note']);
  const old = await rpcBody(await handle(rpc('tools/list', {}, false)));
  assert.equal(old.result.tools.length, 9);
  await ingest();
  const called = await rpcBody(await handle(rpc('tools/call', { name: 'get_latest_health', arguments: { metrics: [] } })));
  assert.equal(called.result.structuredContent.samples.length, 1);
  const changes = await rpcBody(await handle(rpc('tools/call', { name: 'get_health_changes', arguments: {} })));
  assert.equal(changes.result.structuredContent.samples.length, 1);
  assert.equal(changes.result.structuredContent.hasMore, false);
  const listedEvents = await rpcBody(await handle(rpc('events/list')));
  assert.deepEqual(listedEvents.result.events[0].delivery, ['webhook']);
});

test('MCP event subscribe verifies, persists, refreshes and unsubscribes', async () => {
  const handle = app(async (_url, options) => Response.json({ challenge: JSON.parse(String(options?.body)).challenge }));
  const input = { name: 'health.updated', arguments: { metrics: ['Steps'] },
    delivery: { mode: 'webhook', url: 'https://callback.example.invalid/hook', secret: config.GROK_WEBHOOK_SECRET },
    cursor: null, ttlMs: 60_000 };
  const created = await rpcBody(await handle(rpc('events/subscribe', input)));
  assert.ok(created.result.id);
  assert.equal(created.result.cursor, null);
  const refreshed = await rpcBody(await handle(rpc('events/subscribe', input)));
  assert.equal(refreshed.result.id, created.result.id);
  const removed = await rpcBody(await handle(rpc('events/unsubscribe', { ...input, delivery: { url: input.delivery.url } })));
  assert.ok(removed.result);
});

test('MCP Events can be disabled without losing tools', async () => {
  const handle = createApp(store, { ...config, MCP_EVENTS_ENABLED: 'false' }, task => { tasks.push(task); }, noNetwork);
  const discovered = await rpcBody(await handle(rpc('server/discover')));
  assert.equal(discovered.result.capabilities.events, undefined);
  assert.equal((await rpcBody(await handle(rpc('tools/list')))).result.tools.length, 9);
  await store.subscribe('https://callback.example.invalid/hook', encryptSecret(config.GROK_WEBHOOK_SECRET!, config.EVENT_SECRET_KEY!), [], 60_000, 'health.updated', grantFor());
  await ingest(body(), randomUUID(), false);
  let sent = false;
  await dispatch(store, { ...config, MCP_EVENTS_ENABLED: 'false' }, async () => { sent = true; return new Response(); });
  assert.equal(sent, false);
});

test('cleanup removes old event metadata and expired subscription credentials but retains samples', async () => {
  await ingest();
  await store.subscribe('https://callback.example.invalid/hook', 'encrypted-synthetic', [], 60_000, 'health.updated', grantFor());
  driver.exec('UPDATE events SET created_at_ms = ?', Date.now() - 8 * 86_400_000);
  driver.exec('UPDATE subscriptions SET expires_at_ms = ?', Date.now() - 1000);
  await store.cleanup();
  assert.equal((await store.latest([])).length, 1);
  assert.equal((await store.status()).pendingDeliveries, 0);
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 0);
});

test('phone estimates persist unchanged, wake Grok and appear even with an unchanged changes cursor', async () => {
  const now = new Date();
  const measuredAt = new Date(now.getTime() - 60_000).toISOString();
  const snapshot = {
    algorithm: 'pulsewire-wellness-v1', calculatedAt: now.toISOString(),
    stress: { value: 62, measuredAt, validUntil: new Date(now.getTime() + 60_000).toISOString(), confidence: 'medium' },
    energy: { value: 48, measuredAt, validUntil: new Date(now.getTime() + 60_000).toISOString(), confidence: 'low' },
    state: 'ready', baselineDays: 14, context: [], inputMetrics: ['Sleep Analysis', 'HRV (RMSSD)']
  };
  await ingest();
  const cursor = (await store.changes({ metrics: [], limit: 100 })).cursor;
  assert.ok(cursor);
  const input = payload.parse({ ...body(), samples: [], estimates: snapshot });
  const id = randomUUID();
  await ingest(input, id);
  await ingest(input, id);
  const changes = await store.changes({ metrics: [], limit: 100, cursor });
  assert.deepEqual(changes.samples, []);
  assert.equal(changes.cursor, cursor);
  assert.deepEqual(changes.estimates?.stress, snapshot.stress);
  assert.deepEqual(changes.estimates?.energy, snapshot.energy);
  const event = (await store.claim(60))[0];
  assert.equal(event?.event.data.estimatesUpdated, true);
  const handle = app();
  const latest = await rpcBody(await handle(rpc('tools/call', { name: 'get_latest_health', arguments: {} })));
  assert.equal(latest.result.structuredContent.sync.estimates.energy.value, 48);
  const status = await rpcBody(await handle(rpc('tools/call', { name: 'get_sync_status', arguments: {} })));
  assert.equal(status.result.structuredContent.estimates.stress.value, 62);
  const expired = await store.estimates(new Date(now.getTime() + 60_001));
  assert.equal(expired?.stress, null);
  assert.equal(expired?.energy, null);
  assert.equal(expired?.stale, true);
  await ingest(payload.parse({ ...input, estimates: { ...snapshot, calculatedAt: new Date(now.getTime() - 1000).toISOString(), stress: { ...snapshot.stress, value: 99 } } }));
  assert.equal((await store.estimates())?.stress?.value, 62);
  await ingest(payload.parse({ ...input, estimates: { ...snapshot, calculatedAt: new Date(now.getTime() + 1000).toISOString(), stress: null, energy: null, state: 'unavailable' } }));
  assert.equal((await store.estimates())?.stress, null);
  assert.equal((await store.estimates())?.energy, null);
});

test('estimate validation rejects invented ranges, activity stress and invalid timestamps', async () => {
  const snapshot = { algorithm: 'pulsewire-wellness-v1', calculatedAt: date, state: 'ready', baselineDays: 7,
    context: [], inputMetrics: [], stress: { value: 50, measuredAt: date, validUntil: '2026-01-01T13:00:00Z', confidence: 'low' } };
  const handle = app();
  for (const stress of [{ ...snapshot.stress, value: 101 }, { ...snapshot.stress, value: -1 },
    { ...snapshot.stress, validUntil: '2026-01-02T13:00:00Z' },
    { ...snapshot.stress, measuredAt: '2026-01-01T12:30:00Z' }]) {
    assert.equal((await handle(request('/api/health', { ...body(), estimates: { ...snapshot, stress } }))).status, 400);
  }
  assert.equal((await handle(request('/api/health', { ...body(), estimates: { ...snapshot, state: 'active' } }))).status, 400);
  assert.equal((await store.status()).sampleCount, 0);
});

test('receiver accepts both old queued estimates and the proportional-drain algorithm', async () => {
  const calculatedAt = new Date().toISOString();
  const snapshot = { algorithm: 'pulsewire-wellness-v2', calculatedAt, state: 'ready', baselineDays: 14,
    context: [], inputMetrics: ['Sleep Analysis', 'HRV (RMSSD)'],
    energy: { value: 21, measuredAt: calculatedAt, validUntil: new Date(Date.parse(calculatedAt) + 60_000).toISOString(), confidence: 'medium' } };
  const input = payload.parse({ ...body(), estimates: snapshot });
  await ingest(input);
  assert.equal((await store.estimates())?.algorithm, 'pulsewire-wellness-v2');
  assert.equal((await store.estimates())?.energy?.value, 21);
  const legacy = payload.parse({ ...input, estimates: { ...snapshot, algorithm: 'pulsewire-wellness-v1', calculatedAt: new Date(Date.parse(calculatedAt) - 1000).toISOString(), energy: { ...snapshot.energy, measuredAt: new Date(Date.parse(calculatedAt) - 1000).toISOString() } } });
  await ingest(legacy);
  assert.equal((await store.estimates())?.algorithm, 'pulsewire-wellness-v2');
  assert.throws(() => payload.parse({ ...input, estimates: { ...snapshot, algorithm: 'invented-algorithm' } }));
});

test('receiver accepts pulsewire-wellness-v3 with readiness, SRI, TRIMP workload, vitals and autonomic balance', async () => {
  const calculatedAt = new Date().toISOString();
  const v3 = {
    algorithm: 'pulsewire-wellness-v3' as const,
    calculatedAt,
    state: 'ready' as const,
    baselineDays: 45,
    context: [],
    inputMetrics: ['Sleep Analysis', 'Heart Rate', 'HRV (RMSSD)'] as const,
    stress: { value: 32, measuredAt: calculatedAt, validUntil: new Date(Date.parse(calculatedAt) + 60_000).toISOString(), confidence: 'high' as const },
    energy: { value: 76, measuredAt: calculatedAt, validUntil: new Date(Date.parse(calculatedAt) + 60_000).toISOString(), confidence: 'high' as const },
    readiness: { score: 82, status: 'normal' as const, hrv7dRollingMs: 52.3, hrvBaselineMs: 50.1, hrv7dCVPercent: 4.2, nightsInWindow: 7 },
    sleepRegularity: 88.5,
    sleepingHeartRate: 53.5,
    trainingLoad: { todayTrimp: 42.1, acute7d: 38.4, chronic28d: 34.0, ratio: 1.1, source: 'trimp' as const },
    vitals: { status: 'normal' as const, outlierCount: 0, outliers: [] },
    autonomicBalance: { stressMinutes: 30, recoveryMinutes: 120, activeMinutes: 45, observedMinutes: 240 }
  };
  const input = payload.parse({ ...body(), estimates: v3 });
  await ingest(input);
  const stored = await store.estimates();
  assert.equal(stored?.algorithm, 'pulsewire-wellness-v3');
  assert.equal(stored?.readiness?.score, 82);
  assert.equal(stored?.sleepRegularity, 88.5);
  assert.equal(stored?.sleepingHeartRate, 53.5);
  assert.equal(stored?.trainingLoad?.source, 'trimp');
  assert.equal(stored?.vitals?.status, 'normal');
  assert.equal(stored?.autonomicBalance?.recoveryMinutes, 120);
});

test('get_daily_summary deduplicates overlapping sources, unions sleep stages and attaches context notes', async () => {
  const day1 = '2026-01-10T08:00:00Z';
  const day2 = '2026-01-11T08:00:00Z';
  const input = payload.parse({
    version: 1, deviceTimezone: 'UTC', syncTimestamp: day2,
    samples: [
      { id: randomUUID(), type: 'Steps', timestamp: day1, value: 4000, unit: 'count', metadata: { sourceBundleIdentifier: 'com.apple.watch' } },
      { id: randomUUID(), type: 'Steps', timestamp: day2, value: 6500, unit: 'count', metadata: { sourceBundleIdentifier: 'com.apple.watch' } },
      { id: randomUUID(), type: 'Steps', timestamp: day2, value: 6200, unit: 'count', metadata: { sourceBundleIdentifier: 'com.apple.iphone' } },
      { id: randomUUID(), type: 'Sleep Analysis', timestamp: '2026-01-10T23:00:00Z', endTimestamp: '2026-01-11T05:00:00Z', value: 3, metadata: { stage: 'core', sourceBundleIdentifier: 'com.apple.watch' } },
      { id: randomUUID(), type: 'Sleep Analysis', timestamp: '2026-01-11T03:00:00Z', endTimestamp: '2026-01-11T07:00:00Z', value: 5, metadata: { stage: 'rem', sourceBundleIdentifier: 'com.apple.watch' } },
      { id: randomUUID(), type: 'Heart Rate Recovery', timestamp: '2026-01-11T10:00:00Z', value: 34, unit: 'count/min', metadata: { sourceBundleIdentifier: 'com.apple.watch' } },
      { id: randomUUID(), type: 'Time in Daylight', timestamp: '2026-01-11T12:00:00Z', value: 40, unit: 'min', metadata: { sourceBundleIdentifier: 'com.apple.watch' } }
    ],
    deletedSamples: []
  });
  await ingest(input, randomUUID(), false);
  const handle = app();
  const logged = await rpcBody(await handle(rpc('tools/call', {
    name: 'log_health_note',
    arguments: { timestamp: '2026-01-11T21:00:00Z', tags: ['Alcohol', 'late_meal'], note: 'Two drinks at dinner' }
  })));
  assert.deepEqual(logged.result.structuredContent.tags, ['alcohol', 'late_meal']);

  const summaryRes = await rpcBody(await handle(rpc('tools/call', {
    name: 'get_daily_summary',
    arguments: { from: '2026-01-10T00:00:00Z', to: '2026-01-12T00:00:00Z', timezone: 'UTC' }
  })));
  const summary = summaryRes.result.structuredContent;
  assert.equal(summary.sourcesByMetric['Steps'], 'com.apple.watch');
  const jan11 = summary.days.find((d: { date: string }) => d.date === '2026-01-11');
  assert.equal(jan11.activity.steps, 6500);
  assert.equal(jan11.activity.daylightMinutes, 40);
  assert.equal(jan11.sleep.hours, 8);
  assert.equal(jan11.sleep.coreMinutes, 240);
  assert.equal(jan11.sleep.remMinutes, 240);
  assert.equal(jan11.sleep.deepMinutes, 0);
  assert.equal(jan11.sleep.awakeMinutes, 0);
  assert.equal(jan11.sleep.coreMinutes + jan11.sleep.remMinutes + jan11.sleep.deepMinutes,
    jan11.sleep.hours * 60);
  assert.equal(jan11.heart.hrr1MinBpm, 34);
  assert.equal(jan11.notes.length, 1);
  assert.equal(jan11.notes[0].note, 'Two drinks at dinner');

  const notesRes = await rpcBody(await handle(rpc('tools/call', {
    name: 'get_health_notes',
    arguments: { tags: ['alcohol'] }
  })));
  assert.equal(notesRes.result.structuredContent.notes.length, 1);
});

test('daily summary attributes a duration-bearing resting heart sample to its end day', async () => {
  const input = payload.parse({
    version: 1, deviceTimezone: 'Asia/Calcutta', syncTimestamp: '2026-12-20T12:00:00Z',
    samples: [
      { id: randomUUID(), type: 'Resting Heart Rate', timestamp: '2026-12-18T12:00:00Z', endTimestamp: '2026-12-18T12:01:00Z', value: 73, unit: 'count/min' },
      { id: randomUUID(), type: 'Resting Heart Rate', timestamp: '2026-12-18T18:28:00Z', endTimestamp: '2026-12-19T18:29:00Z', value: 68, unit: 'count/min' }
    ],
    deletedSamples: []
  });
  await ingest(input, randomUUID(), false);
  const summary = await callTool(directKey(), 'get_daily_summary', {
    from: '2026-12-14T00:00:00+05:30', to: '2026-12-20T00:00:00+05:30', timezone: 'Asia/Calcutta'
  });
  const dec18 = summary.days.find((day: { date: string }) => day.date === '2026-12-18');
  const dec19 = summary.days.find((day: { date: string }) => day.date === '2026-12-19');
  assert.equal(dec18.heart.restingBpm, 73);
  assert.equal(dec19.heart.restingBpm, 68);
});

test('get_wellness_trends aggregates daily estimate snapshots and averages', async () => {
  const now = Date.now();
  const mkSnap = (daysAgo: number, stress: number, energy: number, readiness: number, vitalsStatus: 'normal' | 'elevated') => {
    const t = new Date(now - daysAgo * 86_400_000).toISOString();
    const validUntil = new Date(now - daysAgo * 86_400_000 + 60 * 60_000).toISOString();
    return {
      algorithm: 'pulsewire-wellness-v3' as const,
      calculatedAt: t,
      state: 'ready' as const,
      baselineDays: 30,
      context: [],
      inputMetrics: ['Sleep Analysis', 'HRV (RMSSD)'] as const,
      stress: { value: stress, measuredAt: t, validUntil, confidence: 'high' as const },
      energy: { value: energy, measuredAt: t, validUntil, confidence: 'high' as const },
      readiness: { score: readiness, status: 'normal' as const, hrv7dRollingMs: 50, hrvBaselineMs: 49, hrv7dCVPercent: 3.5, nightsInWindow: 7 },
      sleepRegularity: 86,
      sleepingHeartRate: 54,
      vitals: { status: vitalsStatus, outlierCount: vitalsStatus === 'elevated' ? 2 : 0, outliers: vitalsStatus === 'elevated' ? ['Sleeping Wrist Temperature', 'Overnight Heart Rate'] : [] }
    };
  };
  await ingest(payload.parse({ ...body(), samples: [], estimates: mkSnap(2, 40, 70, 75, 'normal') }), randomUUID(), false);
  await ingest(payload.parse({ ...body(), samples: [], estimates: mkSnap(1, 60, 50, 65, 'elevated') }), randomUUID(), false);
  await ingest(payload.parse({ ...body(), samples: [], estimates: mkSnap(0, 20, 90, 85, 'normal') }), randomUUID(), false);

  const handle = app();
  const res = await rpcBody(await handle(rpc('tools/call', {
    name: 'get_wellness_trends',
    arguments: { days: 7 }
  })));
  const trends = res.result.structuredContent;
  assert.equal(trends.days.length, 3);
  assert.equal(trends.summary.avgStress, 40);
  assert.equal(trends.summary.avgEnergy, 70);
  assert.equal(trends.summary.avgReadiness, 75);
  assert.equal(trends.summary.elevatedVitalsDays, 1);

  const v4 = { ...mkSnap(0, 35, 80, 74, 'normal'), algorithm: 'pulsewire-wellness-v4' };
  await ingest(payload.parse({ ...body(), samples: [], estimates: v4 }), randomUUID(), false);
  const upgraded = await store.wellnessTrends({ days: 7 });
  assert.equal(upgraded.days.length, 3);
  assert.equal(upgraded.days[0]?.algorithm, 'pulsewire-wellness-v3');
  assert.equal(upgraded.summary.algorithm, v4.algorithm);
  assert.equal(upgraded.summary.daysInAverages, 1);
  assert.equal(upgraded.summary.avgStress, 35);
  assert.equal(upgraded.summary.avgEnergy, 80);
  assert.equal(upgraded.summary.elevatedVitalsDays, 0);
});

test('MCP OAuth 2.1 discovery, DCR, PKCE authorization code, MCP bearer auth and refresh rotation', async () => {
  const handle = app();

  // 1. 401 on /api/mcp advertises protected resource metadata
  const unauth = await handle(new Request(`${config.PUBLIC_URL}/api/mcp`, { method: 'POST' }));
  assert.equal(unauth.status, 401);
  assert.match(unauth.headers.get('www-authenticate') ?? '', /resource_metadata="https:\/\/pulsewire\.example\.invalid\/\.well-known\/oauth-protected-resource"/);

  // 2. Protected resource & authorization server metadata
  const prm = await (await handle(new Request(`${config.PUBLIC_URL}/.well-known/oauth-protected-resource`))).json() as { resource: string; authorization_servers: string[] };
  assert.equal(prm.resource, `${config.PUBLIC_URL}/api/mcp`);
  assert.deepEqual(prm.authorization_servers, [config.PUBLIC_URL]);
  const asm = await (await handle(new Request(`${config.PUBLIC_URL}/.well-known/oauth-authorization-server`))).json() as { authorization_endpoint: string; token_endpoint: string; registration_endpoint: string };
  assert.equal(asm.authorization_endpoint, `${config.PUBLIC_URL}/oauth/authorize`);
  assert.equal(asm.token_endpoint, `${config.PUBLIC_URL}/oauth/token`);
  assert.equal(asm.registration_endpoint, `${config.PUBLIC_URL}/oauth/register`);

  // 3. Dynamic Client Registration
  const regRes = await handle(new Request(`${config.PUBLIC_URL}/oauth/register`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ client_name: 'Grokbot', redirect_uris: ['https://grokbot.example.invalid/oauth/callback'] })
  }));
  assert.equal(regRes.status, 201);
  const client = await regRes.json() as { client_id: string };
  assert.ok(client.client_id.startsWith('pw_'));

  // 4. GET /oauth/authorize renders approval form
  const verifier = 'synthetic-pkce-verifier-value-with-enough-entropy-123456';
  const challenge = createHash('sha256').update(verifier).digest('base64url');
  const authUrl = new URL(`${config.PUBLIC_URL}/oauth/authorize`);
  authUrl.searchParams.set('client_id', client.client_id);
  authUrl.searchParams.set('redirect_uri', 'https://grokbot.example.invalid/oauth/callback');
  authUrl.searchParams.set('response_type', 'code');
  authUrl.searchParams.set('code_challenge', challenge);
  authUrl.searchParams.set('code_challenge_method', 'S256');
  authUrl.searchParams.set('state', 'xyz-state');
  const formRes = await handle(new Request(authUrl));
  assert.equal(formRes.status, 200);
  assert.equal(formRes.headers.get('referrer-policy'), 'same-origin');
  const consent = await formRes.text();
  assert.match(consent, /Connect to Pulsewire/);
  assert.ok(consent.indexOf('value="allow"') < consent.indexOf('value="deny"'));

  // 5. POST /oauth/authorize rejects wrong token and approves explicit full access with the private approval token
  const formBody = (tok: string) => new URLSearchParams({
    client_id: client.client_id,
    redirect_uri: 'https://grokbot.example.invalid/oauth/callback',
    code_challenge: challenge,
    code_challenge_method: 'S256',
    state: 'xyz-state',
    scope: 'mcp',
    resource: `${config.PUBLIC_URL}/api/mcp`,
    mode: 'full', confirmFull: 'yes', duration: 'month', token: tok
  }).toString();

  const badAuth = await handle(new Request(`${config.PUBLIC_URL}/oauth/authorize`, {
    method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: formBody('wrong-token')
  }));
  assert.equal(badAuth.status, 401);

  const okAuth = await handle(new Request(`${config.PUBLIC_URL}/oauth/authorize`, {
    method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: formBody(config.MCP_APPROVAL_TOKEN!)
  }));
  assert.equal(okAuth.status, 302);
  const redirect = new URL(okAuth.headers.get('location')!);
  assert.equal(redirect.searchParams.get('state'), 'xyz-state');
  const code = redirect.searchParams.get('code')!;
  assert.ok(code);

  // 6. Exchange code with valid PKCE verifier
  const tokenRes = await handle(new Request(`${config.PUBLIC_URL}/oauth/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      code,
      client_id: client.client_id,
      redirect_uri: 'https://grokbot.example.invalid/oauth/callback',
      code_verifier: verifier
    }).toString()
  }));
  assert.equal(tokenRes.status, 200);
  const tokens = await tokenRes.json() as { access_token: string; refresh_token: string };
  assert.ok(tokens.access_token.startsWith('pwat_'));
  assert.ok(tokens.refresh_token.startsWith('pwrt_'));

  // 7. Reusing code fails
  const replayRes = await handle(new Request(`${config.PUBLIC_URL}/oauth/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      code,
      client_id: client.client_id,
      redirect_uri: 'https://grokbot.example.invalid/oauth/callback',
      code_verifier: verifier
    }).toString()
  }));
  assert.equal(replayRes.status, 400);

  // 8. Access token authenticates /api/mcp
  const mcpReq = new Request(`${config.PUBLIC_URL}/api/mcp`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      accept: 'application/json, text/event-stream',
      authorization: `Bearer ${tokens.access_token}`
    },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/list', params: {} })
  });
  const mcpResult = await rpcBody(await handle(mcpReq));
  assert.equal(mcpResult.result.tools.length, 9);

  // 9. Refresh token rotates tokens and invalidates old refresh token
  const refreshRes = await handle(new Request(`${config.PUBLIC_URL}/oauth/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'refresh_token',
      refresh_token: tokens.refresh_token,
      client_id: client.client_id
    }).toString()
  }));
  assert.equal(refreshRes.status, 200);
  const rotated = await refreshRes.json() as { access_token: string; refresh_token: string };
  assert.notEqual(rotated.access_token, tokens.access_token);
  const oldRefreshReplay = await handle(new Request(`${config.PUBLIC_URL}/oauth/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'refresh_token',
      refresh_token: tokens.refresh_token,
      client_id: client.client_id
    }).toString()
  }));
  assert.equal(oldRefreshReplay.status, 400);
  assert.equal((await handle(rpc('tools/list', {}, true, rotated.access_token))).status, 401);
});

test('public discovery lists capabilities without exposing user data or secrets', async () => {
  await ingest();
  const discovery = new Request(config.PUBLIC_URL + '/.well-known/oauth-protected-resource/api/mcp');
  const metadata = await (await app()(discovery)).json() as Record<string, unknown>;
  assert.deepEqual(metadata.pulsewire_events, ['health.updated', 'wellness.updated']);
  assert.equal(metadata.resource, config.PUBLIC_URL + '/api/mcp');
  assert.deepEqual(Object.keys(metadata).sort(), ['authorization_servers', 'bearer_methods_supported',
    'pulsewire_events', 'pulsewire_oauth_ready', 'pulsewire_permissions', 'resource', 'scopes_supported']);
  const off = createApp(store, { ...config, MCP_EVENTS_ENABLED: 'false' }, () => {}, noNetwork);
  assert.deepEqual((await (await off(discovery)).json() as Record<string, unknown>).pulsewire_events, []);
});

test('mixed uploads deliver only matching metrics and counts, with a separate signed wellness notification', async () => {
  const delivery = { mode: 'webhook', url: 'https://callback.example.invalid/mixed', secret: config.GROK_WEBHOOK_SECRET! };
  let challenges = 0;
  const handle = app(async (_url, options) => {
    challenges++;
    return Response.json({ challenge: JSON.parse(String(options?.body)).challenge });
  });
  const input = { name: 'health.updated', arguments: { metrics: ['Steps'] }, delivery };
  const health = await rpcBody(await handle(rpc('events/subscribe', input)));
  const wellnessInput = { name: 'wellness.updated', arguments: {}, delivery };
  const wellness = await rpcBody(await handle(rpc('events/subscribe', wellnessInput)));
  assert.ok(wellness.result.id);
  assert.notEqual(health.result.id, wellness.result.id);
  await handle(rpc('events/subscribe', wellnessInput));
  assert.equal(challenges, 2);
  await ingest(body('Heart Rate'), randomUUID(), false);
  assert.deepEqual(await store.claim(), []);
  const mixed = payload.parse({ ...body(), samples: [...body().samples, ...body('Heart Rate').samples],
    deletedSamples: [{ type: 'Steps', id: randomUUID() }, { type: 'Sleep Analysis', id: randomUUID() }],
    estimates: { algorithm: 'pulsewire-wellness-v4', calculatedAt: date, state: 'calibrating',
      baselineDays: 3, context: ['private'], inputMetrics: ['Heart Rate'] } });
  const batchId = randomUUID();
  await ingest(mixed, batchId, false);
  await ingest(mixed, batchId, false);
  const sent: { body: string; headers: Headers }[] = [];
  const send: typeof fetch = async (_url, options) => {
    sent.push({ body: String(options?.body), headers: new Headers(options?.headers) });
    return new Response(null, { status: 204 });
  };
  await dispatch(store, config, send);
  assert.equal(sent.length, 2);
  assert.equal(new Set(sent.map(item => item.headers.get('webhook-id'))).size, 2);
  for (const item of sent) {
    const event = JSON.parse(item.body);
    assert.equal(item.headers.get('webhook-id'), event.eventId);
    const timestamp = Number(item.headers.get('webhook-timestamp')) * 1000;
    assert.equal(item.headers.get('webhook-signature'), signingHeaders(event.eventId, item.body, delivery.secret, timestamp)['webhook-signature']);
    if (item.headers.get('x-mcp-subscription-id') === wellness.result.id) {
      assert.equal(event.name, 'wellness.updated');
      assert.deepEqual(event.data, { batchId: event.eventId.replace(/^wellness_/, ''), estimatesUpdated: true, metrics: [], sampleCount: 0, deletionCount: 0 });
    } else {
      assert.equal(item.headers.get('x-mcp-subscription-id'), health.result.id);
      assert.equal(event.name, 'health.updated');
      assert.deepEqual(event.data, { batchId: event.eventId, metrics: ['Steps'], sampleCount: 1, deletionCount: 1 });
    }
  }
  const removed = await rpcBody(await handle(rpc('events/unsubscribe', { ...wellnessInput, delivery: { url: delivery.url } })));
  assert.ok(removed.result);
  const repeated = await rpcBody(await handle(rpc('events/unsubscribe', { ...wellnessInput, delivery: { url: delivery.url } })));
  assert.equal(repeated.result.resultType, 'complete');
  await ingest(mixed, randomUUID(), false);
  assert.deepEqual((await store.claim()).map(row => row.target), [health.result.id]);
});

test('full event callbacks receive subscriber-specific batch IDs', async () => {
  const handle = app(challengeOk);
  const first = await rpcBody(await handle(rpc('events/subscribe', subscribeInput('https://callback.example.invalid/one'))));
  const second = await rpcBody(await handle(rpc('events/subscribe', subscribeInput('https://callback.example.invalid/two'))));
  assert.notEqual(first.result.id, second.result.id);
  await ingest(body(), randomUUID(), false);
  const items = await store.claim();
  assert.equal(items.length, 2);
  assert.notEqual(items[0]?.event.data.batchId, items[1]?.event.data.batchId);
  assert.equal(items[0]?.event.data.batchId, items[0]?.event.eventId);
  assert.equal(items[1]?.event.data.batchId, items[1]?.event.eventId);
});

test('cleanup removes abandoned OAuth registrations after a day', async () => {
  const stale = store.registerOAuthClient('Abandoned', [assistantRedirect]);
  const active = store.registerOAuthClient('Active', [assistantRedirect]);
  driver.exec('UPDATE oauth_clients SET created_at_ms = ? WHERE client_id = ?', Date.now() - 2 * dayMs, stale.clientId);
  await store.cleanup();
  assert.equal(store.getOAuthClient(stale.clientId), null);
  assert.equal(store.getOAuthClient(active.clientId)?.clientId, active.clientId);
});

test('rejected callbacks and unknown filters never create broad subscriptions', async () => {
  let attempted = 0;
  const handle = app(async () => { attempted++; return Response.json({ challenge: 'wrong' }); });
  const delivery = { mode: 'webhook', url: 'https://untrusted.example.invalid/hook', secret: config.GROK_WEBHOOK_SECRET! };
  const input = { name: 'health.updated', arguments: {}, delivery };
  const denied = await rpcBody(await handle(rpc('events/subscribe', input)));
  assert.equal(denied.error.code, -32015);
  delivery.url = 'https://callback.example.invalid/wrong';
  const invalid = await rpcBody(await handle(rpc('events/subscribe', { ...input, arguments: { metric: 'Steps' } })));
  assert.ok(invalid.error);
  assert.equal(attempted, 0);
  const wrong = await rpcBody(await handle(rpc('events/subscribe', input)));
  assert.equal(wrong.error.code, -32015);
  assert.equal(attempted, 1);
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 0);
});

test('expired subscriptions and disabled event periods do not replay on reactivation', async () => {
  const url = 'https://callback.example.invalid/reactivation';
  await store.subscribe(url, 'secret', [], 60_000, 'health.updated', grantFor());
  await ingest(body(), randomUUID(), false);
  driver.exec('UPDATE subscriptions SET expires_at_ms = 0');
  await store.subscribe(url, 'new-secret', [], 60_000, 'health.updated', grantFor());
  await store.ingest(randomUUID(), 'digest', body(), false, false);
  assert.deepEqual(await store.claim(), []);
});

test('MCP Events are discoverable to Streamable HTTP clients and through the modern catalog', async () => {
  const handle = app();
  const initialized = await rpcBody(await handle(rpc('initialize', {
    protocolVersion: '2025-11-25', capabilities: {}, clientInfo: { name: 'test', version: '1' }
  }, false)));
  assert.ok(initialized.result.capabilities.events);
  for (const modern of [true, false]) {
    const listed = await rpcBody(await handle(rpc('events/list', {}, modern)));
    assert.deepEqual(listed.result.events.map((event: { name: string }) => event.name), ['health.updated', 'wellness.updated']);
  }
});

test('existing health subscriptions survive schema migration without broadening their scope', async () => {
  const url = 'https://callback.example.invalid/migration';
  const existing = await store.subscribe(url, 'secret', ['Steps'], 60_000, 'health.updated', grantFor());
  db.exec('ALTER TABLE subscriptions DROP COLUMN event_name');
  store.init();
  store.init();
  await ingest(body('Heart Rate'), randomUUID(), false);
  await ingest(body('Steps'), randomUUID(), false);
  const items = await store.claim();
  assert.equal(items.length, 1);
  assert.equal(items[0]?.target, existing.id);
  assert.equal(items[0]?.event.name, 'health.updated');
});

const MANAGEMENT_TOKEN = 'synthetic-manage-token-never-use-000';
const manageConfig = configSchema.parse({ ...config, MANAGEMENT_TOKEN });
function manageApp(send: typeof fetch = noNetwork) {
  return createApp(store, manageConfig, task => { tasks.push(task); }, send);
}
function manage(content?: unknown, headers: Record<string, string> = {}) {
  return new Request(`${config.PUBLIC_URL}/api/manage`, content === undefined
    ? { headers: { authorization: `Bearer ${MANAGEMENT_TOKEN}`, ...headers } }
    : { method: 'POST', headers: { authorization: `Bearer ${MANAGEMENT_TOKEN}`, 'content-type': 'application/json', ...headers },
      body: JSON.stringify(content) });
}
const challengeOk: typeof fetch = async (_url, options) => Response.json({ challenge: JSON.parse(String(options?.body)).challenge });
const assistantRedirect = 'https://assistant.example.invalid/oauth/callback';
async function approveCode(handle: (request: Request) => Promise<Response>, clientId: string,
  selection: Record<string, string> = { mode: 'full', confirmFull: 'yes', duration: 'month' }) {
  const redirectUri = assistantRedirect;
  const verifier = `synthetic-verifier-${randomUUID()}-${randomUUID()}`;
  const approved = await handle(new Request(`${config.PUBLIC_URL}/oauth/authorize`, { method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({
      client_id: clientId, redirect_uri: redirectUri, code_challenge_method: 'S256', token: config.MCP_APPROVAL_TOKEN!, ...selection,
      code_challenge: createHash('sha256').update(verifier).digest('base64url') }).toString() }));
  assert.equal(approved.status, 302);
  const code = new URL(approved.headers.get('location')!).searchParams.get('code')!;
  return () => new Request(`${config.PUBLIC_URL}/oauth/token`, { method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({
      grant_type: 'authorization_code', code, client_id: clientId, redirect_uri: redirectUri, code_verifier: verifier }).toString() });
}
async function connectClient(handle: (request: Request) => Promise<Response>, name: string, exchange = true) {
  const registered = await (await handle(new Request(`${config.PUBLIC_URL}/oauth/register`, { method: 'POST',
    headers: { 'content-type': 'application/json' }, body: JSON.stringify({ client_name: name, redirect_uris: [assistantRedirect] }) }))).json() as { client_id: string };
  const tokenRequest = await approveCode(handle, registered.client_id);
  if (!exchange) return { clientId: registered.client_id, access: '', refresh: '' };
  const tokens = await (await handle(tokenRequest())).json() as { access_token: string; refresh_token: string };
  return { clientId: registered.client_id, access: tokens.access_token, refresh: tokens.refresh_token };
}
function subscribeInput(url = 'https://callback.example.invalid/owned', metrics: string[] = []) {
  return { name: 'health.updated', arguments: { metrics },
    delivery: { mode: 'webhook', url, secret: config.GROK_WEBHOOK_SECRET! }, ttlMs: 60_000 };
}

test('management token is optional, at least 32 characters and never shared with another credential', () => {
  assert.equal(configSchema.parse({ ...config, MANAGEMENT_TOKEN: '' }).MANAGEMENT_TOKEN, undefined);
  assert.equal(config.MANAGEMENT_TOKEN, undefined);
  assert.equal(configSchema.safeParse({ ...config, MANAGEMENT_TOKEN: 'short' }).success, false);
  for (const reused of [config.INGEST_TOKEN, config.MCP_TOKEN, config.CRON_SECRET, config.EVENT_SECRET_KEY, config.GROK_WEBHOOK_SECRET]) {
    assert.equal(configSchema.safeParse({ ...config, MANAGEMENT_TOKEN: reused }).success, false);
  }
  const botToken = 'synthetic-grok-bot-token-never-use-00';
  assert.equal(configSchema.safeParse({ ...config, GROK_WEBHOOK_SECRET: undefined, GROK_WEBHOOK_TOKEN: botToken,
    MANAGEMENT_TOKEN: botToken }).success, false);
});

test('management endpoint accepts only the management bearer from non-browser same-origin requests', async () => {
  const off = await app()(manage());
  assert.equal(off.status, 404);
  assert.equal(off.headers.get('cache-control'), 'no-store');
  const handle = manageApp();
  const client = await connectClient(handle, 'Synthetic Assistant');
  const rejected = [
    manage(undefined, { authorization: '' }),
    manage(undefined, { authorization: `Bearer ${MANAGEMENT_TOKEN}x` }),
    manage(undefined, { authorization: MANAGEMENT_TOKEN }),
    manage(undefined, { authorization: `Basic ${MANAGEMENT_TOKEN}` }),
    ...[config.INGEST_TOKEN, config.MCP_TOKEN, config.CRON_SECRET, client.access, client.refresh]
      .map(token => manage(undefined, { authorization: `Bearer ${token}` })),
    new Request(`${config.PUBLIC_URL}/api/manage`, { headers: { 'x-pulsewire-token': MANAGEMENT_TOKEN } })
  ];
  for (const item of rejected) {
    const response = await handle(item);
    assert.equal(response.status, 401);
    assert.equal(response.headers.get('cache-control'), 'no-store');
  }
  const browserHeaders: Record<string, string>[] = [{ origin: config.PUBLIC_URL }, { 'sec-fetch-site': 'same-origin' }, { 'sec-fetch-mode': 'cors' }];
  for (const headers of browserHeaders) {
    assert.equal((await handle(manage(undefined, headers))).status, 403);
    assert.equal((await handle(manage({ action: 'clearSubscriptions' }, headers))).status, 403);
  }
  assert.equal((await handle(manage(undefined, { origin: 'https://evil.example.invalid' }))).status, 403);
  assert.equal((await handle(new Request('https://other.example.invalid/api/manage', {
    headers: { authorization: `Bearer ${MANAGEMENT_TOKEN}` } }))).status, 403);
  const preflight = await handle(new Request(`${config.PUBLIC_URL}/api/manage`, { method: 'OPTIONS',
    headers: { authorization: `Bearer ${MANAGEMENT_TOKEN}` } }));
  assert.equal(preflight.status, 405);
  assert.equal(preflight.headers.get('access-control-allow-origin'), null);
  assert.equal((await handle(rpc('tools/list', {}, true, MANAGEMENT_TOKEN))).status, 401);
  const ok = await handle(manage());
  assert.equal(ok.status, 200);
  assert.equal(ok.headers.get('cache-control'), 'no-store');
});

test('management actions validate their JSON body strictly', async () => {
  const handle = manageApp();
  for (const content of [{}, { action: 'unknown' }, { action: 'eraseHistory' }, { action: 'eraseHistory', confirm: 'erase' },
    { action: 'eraseHistory', confirm: true }, { action: 'clearSubscriptions', extra: 1 }, { action: 'revoke' },
    { action: 'revoke', clientId: 'not-a-client' }, { action: 'revoke', clientId: `pw_${'a'.repeat(32)}`, all: true }, []]) {
    const response = await handle(manage(content));
    assert.equal(response.status, 400, JSON.stringify(content));
    assert.equal(response.headers.get('cache-control'), 'no-store');
  }
  const notJson = new Request(`${config.PUBLIC_URL}/api/manage`, { method: 'POST',
    headers: { authorization: `Bearer ${MANAGEMENT_TOKEN}`, 'content-type': 'text/plain' }, body: '{"action":"clearSubscriptions"}' });
  assert.equal((await handle(notJson)).status, 415);
  assert.equal((await handle(manage({ action: 'clearSubscriptions', padding: 'x'.repeat(5000) }))).status, 413);
  assert.equal((await handle(new Request(`${config.PUBLIC_URL}/api/manage`, { method: 'DELETE',
    headers: { authorization: `Bearer ${MANAGEMENT_TOKEN}` } }))).status, 405);
  const unknown = await handle(manage({ action: 'revoke', clientId: `pw_${'a'.repeat(32)}` }));
  assert.equal(unknown.status, 404);
});

test('management summary lists active authorized clients and subscription totals without health data or credentials', async () => {
  const handle = manageApp(challengeOk);
  assert.deepEqual(await (await handle(manage())).json(),
    { grants: [], eventOrigins: ['https://callback.example.invalid'], clients: [], subscriptions: 0, lastEventAt: null, lastFailureAt: null, eventsEnabled: true });
  const active = await connectClient(handle, 'Synthetic Assistant');
  const expired = await connectClient(handle, 'Expired Assistant');
  await connectClient(handle, 'Pending Assistant', false);
  driver.exec('UPDATE oauth_tokens SET access_expires_at_ms = 0, refresh_expires_at_ms = 0 WHERE client_id = ?', expired.clientId);
  assert.ok((await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, active.access)))).result.id);
  assert.ok((await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, directKey())))).result.id);
  await store.subscribe('https://callback.example.invalid/stale', 'encrypted-synthetic', [], 60_000, 'health.updated', grantFor(active.access));
  driver.exec("UPDATE subscriptions SET expires_at_ms = 0 WHERE url = 'https://callback.example.invalid/stale'");
  await ingest(body(), randomUUID(), false);
  const before = Date.now();
  let status = 204;
  await dispatch(store, config, async () => new Response(null, { status }));
  const delivered = await (await handle(manage())).json() as Record<string, unknown>;
  assert.ok(Number(delivered.lastEventAt) >= before);
  assert.equal(delivered.lastFailureAt, null);
  status = 500;
  await ingest(body(), randomUUID(), false);
  await dispatch(store, config, async () => new Response(null, { status }));

  const response = await handle(manage());
  const text = await response.text();
  for (const secret of ['/owned', 'whsec_', 'pwat_', 'pwrt_', directKey(), config.MCP_TOKEN!, 'Steps', '/oauth/callback']) {
    assert.equal(text.includes(secret), false, secret);
  }
  const summary = JSON.parse(text);
  assert.deepEqual(Object.keys(summary).sort(), ['clients', 'eventOrigins', 'eventsEnabled', 'grants', 'lastEventAt', 'lastFailureAt', 'subscriptions']);
  assert.deepEqual(summary.clients, [{ id: active.clientId, name: 'Synthetic Assistant', subscriptions: 1 }]);
  assert.equal(summary.subscriptions, 2);
  assert.equal(summary.lastEventAt, delivered.lastEventAt);
  assert.ok(summary.lastFailureAt >= before);
  const disabled = createApp(store, { ...manageConfig, MCP_EVENTS_ENABLED: 'false' }, () => {}, noNetwork);
  assert.equal(((await (await disabled(manage())).json()) as { eventsEnabled: boolean }).eventsEnabled, false);
});

test('event subscriptions are isolated per OAuth client and from individually approved direct keys', async () => {
  const handle = manageApp(challengeOk);
  const first = await connectClient(handle, 'First Assistant');
  const second = await connectClient(handle, 'Second Assistant');
  const input = subscribeInput('https://callback.example.invalid/shared', ['Steps']);
  const ids = [];
  for (const token of [first.access, second.access, directKey()]) {
    ids.push((await rpcBody(await handle(rpc('events/subscribe', input, true, token)))).result.id);
  }
  assert.equal(new Set(ids).size, 3);
  assert.equal(ids[2], (await store.subscribe(input.delivery.url, 'encrypted-synthetic', ['Steps'], 60_000, 'health.updated', grantFor())).id);
  assert.equal((await rpcBody(await handle(rpc('events/subscribe', input, false, first.access)))).result.id, ids[0]);
  const owners = () => driver.exec('SELECT owner_client_id FROM subscriptions ORDER BY owner_client_id IS NOT NULL, owner_client_id')
    .map(row => row['owner_client_id']);
  assert.deepEqual(owners(), [grantFor().clientId, first.clientId, second.clientId].sort());
  const unsubscribe = { ...input, delivery: { url: input.delivery.url } };
  await rpcBody(await handle(rpc('events/unsubscribe', unsubscribe, true, second.access)));
  await rpcBody(await handle(rpc('events/unsubscribe', unsubscribe, false, second.access)));
  assert.equal(await store.unsubscribe(input.delivery.url, ['Steps'], 'health.updated', grantFor()), true);
  assert.deepEqual(owners(), [first.clientId]);
  assert.equal(await store.unsubscribe(input.delivery.url, ['Steps'], 'health.updated', grantFor(second.access)), false);
  driver.exec('UPDATE subscriptions SET owner_client_id = ? WHERE owner_client_id = ?', second.clientId, first.clientId);
  await assert.rejects(store.subscribe(input.delivery.url, 'encrypted-synthetic', ['Steps'], 60_000, 'health.updated', grantFor(first.access)));
  assert.equal(await store.unsubscribe(input.delivery.url, ['Steps'], 'health.updated', grantFor(first.access)), false);
});

test('revocation stops later deliveries in a batch already claimed by the worker', async () => {
  const handle = manageApp(challengeOk);
  const client = await connectClient(handle, 'Disconnecting Assistant');
  await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, client.access)));
  await ingest(body(), randomUUID(), false);
  await ingest(body(), randomUUID(), false);
  assert.equal(driver.exec('SELECT * FROM deliveries').length, 2);
  let sent = 0;
  const attempts = await dispatch(store, config, async () => {
    sent++;
    store.revokeOAuthClient(client.clientId);
    return new Response(null, { status: 204 });
  });
  assert.equal(sent, 1);
  assert.equal(attempts, 1);
});

test('revocation during callback verification cannot restore a subscription', async () => {
  const client = await connectClient(manageApp(), 'Pending Assistant');
  const handle = manageApp(async (url, options) => {
    store.revokeOAuthClient(client.clientId);
    return challengeOk(url, options);
  });
  const response = await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, client.access)));
  assert.equal(response.error.code, -32001);
  assert.equal(store.managementSummary(true).subscriptions, 0);
});

test('revoking a client removes its tokens, codes, owned subscriptions and retries only', async () => {
  const handle = manageApp(challengeOk);
  const revoked = await connectClient(handle, 'Revoked Assistant');
  const pendingCode = await approveCode(handle, revoked.clientId);
  const kept = await connectClient(handle, 'Kept Assistant');
  for (const token of [revoked.access, kept.access, directKey()]) {
    await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, token)));
  }
  await ingest(body(), randomUUID(), false);
  assert.equal(driver.exec("SELECT * FROM deliveries WHERE target <> 'grok'").length, 3);

  const response = await handle(manage({ action: 'revoke', clientId: revoked.clientId }));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { ok: true });
  assert.equal((await handle(rpc('tools/list', {}, true, revoked.access))).status, 401);
  const refresh = await handle(new Request(`${config.PUBLIC_URL}/oauth/token`, { method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'refresh_token', refresh_token: revoked.refresh, client_id: revoked.clientId }).toString() }));
  assert.equal(refresh.status, 400);
  assert.equal(driver.exec('SELECT * FROM oauth_codes').length, 0);
  assert.equal((await handle(pendingCode())).status, 400);
  assert.deepEqual(driver.exec('SELECT owner_client_id FROM subscriptions ORDER BY owner_client_id').map(row => row['owner_client_id']),
    [kept.clientId, grantFor().clientId].sort());
  assert.equal(driver.exec("SELECT * FROM deliveries WHERE target <> 'grok'").length, 2);
  assert.equal(driver.exec('SELECT * FROM oauth_clients WHERE client_id = ?', revoked.clientId).length, 1);
  assert.equal((await rpcBody(await handle(rpc('tools/list', {}, true, kept.access)))).result.tools.length, 9);
  const summary = await (await handle(manage())).json() as { clients: { id: string }[]; subscriptions: number };
  assert.deepEqual(summary.clients.map(client => client.id), [kept.clientId]);
  assert.equal(summary.subscriptions, 2);
  assert.deepEqual(await (await handle(manage({ action: 'revoke', clientId: revoked.clientId }))).json(), { ok: true });
});

test('clearing subscriptions removes OAuth and direct subscriptions with their retries but keeps Grok and OAuth', async () => {
  const handle = manageApp(challengeOk);
  const client = await connectClient(handle, 'Synthetic Assistant');
  await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, client.access)));
  await store.subscribe('https://callback.example.invalid/legacy', 'encrypted-synthetic', [], 60_000, 'health.updated', grantFor());
  await ingest();
  driver.exec("INSERT INTO deliveries(event_id, target, next_attempt_ms) SELECT id, 'orphan-subscription', 0 FROM events");
  const response = await handle(manage({ action: 'clearSubscriptions' }));
  assert.deepEqual(await response.json(), { ok: true });
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 0);
  assert.deepEqual(driver.exec('SELECT target FROM deliveries').map(row => row['target']), ['grok']);
  assert.equal((await rpcBody(await handle(rpc('tools/list', {}, true, client.access)))).result.tools.length, 9);
  assert.equal((await (await handle(manage())).json() as { subscriptions: number }).subscriptions, 0);
});

test('erasing history deletes health data, change records, deliveries and sync state but keeps OAuth, notes and subscriptions', async () => {
  const handle = manageApp(challengeOk);
  const client = await connectClient(handle, 'Synthetic Assistant');
  await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, client.access)));
  await store.logNote({ tags: ['travel'], note: 'Synthetic note' });
  const now = new Date();
  const kept = body();
  await ingest(payload.parse({ ...kept, estimates: { algorithm: 'pulsewire-wellness-v4', calculatedAt: now.toISOString(),
    state: 'calibrating', baselineDays: 3, context: [], inputMetrics: ['Steps'] } }));
  await ingest(payload.parse({ ...body(), samples: [], deletedSamples: [{ id: randomUUID(), type: 'Heart Rate' }] }));
  const cursor = (await store.changes({ metrics: [], limit: 100 })).cursor;
  assert.ok(cursor);
  assert.equal(driver.exec('SELECT * FROM deliveries').length > 0, true);

  const response = await handle(manage({ action: 'eraseHistory', confirm: 'ERASE' }));
  assert.deepEqual(await response.json(), { ok: true });
  for (const table of ['samples', 'batches', 'events', 'deliveries']) {
    assert.equal(driver.exec(`SELECT * FROM ${table}`).length, 0, table);
  }
  const status = await store.status();
  assert.equal(status.lastReceivedAt, null);
  assert.equal(status.enabledMetrics, null);
  assert.equal(status.estimates, null);
  assert.equal(status.sampleCount, 0);
  assert.equal((await store.wellnessTrends({ days: 60 })).days.length, 0);
  assert.equal((await store.changes({ metrics: [], limit: 100 })).samples.length, 0);
  assert.equal((await store.getNotes({ tags: [], limit: 50 })).length, 1);
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 1);
  assert.equal((await rpcBody(await handle(rpc('tools/list', {}, true, client.access)))).result.tools.length, 9);

  const fresh = body('Heart Rate');
  await ingest(fresh);
  const after = await store.changes({ metrics: [], limit: 100, cursor });
  assert.deepEqual(after.samples.map(item => item.id), [fresh.samples[0]!.id]);
  assert.equal(driver.exec("SELECT * FROM deliveries WHERE target <> 'grok'").length, 1);
});

test('cutover removes unscoped legacy access, subscriptions and retries, preserving readings and Grok deliveries', async () => {
  const url = 'https://callback.example.invalid/migration-owner';
  await store.subscribe(url, 'secret', [], 60_000, 'health.updated', grantFor());
  const oldKey = directKey();
  await ingest();
  const client = await connectClient(app(), 'Legacy OAuth');
  const pending = await approveCode(app(), client.clientId);
  for (const table of ['subscriptions', 'oauth_codes', 'oauth_tokens']) {
    db.exec(`DROP INDEX ${table}_grant; ALTER TABLE ${table} DROP COLUMN grant_id`);
  }
  db.exec('DROP INDEX subscriptions_owner; ALTER TABLE subscriptions DROP COLUMN owner_client_id; DROP TABLE event_activity');
  store.init();
  store.init();
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 0);
  assert.equal((await app()(pending())).status, 400);
  for (const token of [oldKey, client.access, client.refresh, config.MCP_TOKEN!, config.MCP_APPROVAL_TOKEN!]) {
    assert.equal((await app()(rpc('tools/list', {}, true, token))).status, 401);
  }
  assert.deepEqual(store.managementSummary(true), { grants: [], clients: [], subscriptions: 0, lastEventAt: null, lastFailureAt: null, eventsEnabled: true });
  assert.equal((await store.latest([])).length, 1);
  assert.deepEqual((await store.claim()).map(item => item.target), ['grok']);
});

const dayMs = 86_400_000;
const iso = (offset = 0) => new Date(Date.now() + offset).toISOString();

function scoreData(at: number) {
  const timing = { measuredAt: new Date(at - 60_000).toISOString(),
    validUntil: new Date(at + 60_000).toISOString(), confidence: 'medium' };
  return { algorithm: 'pulsewire-wellness-v4', calculatedAt: new Date(at).toISOString(),
    stress: { ...timing, value: 62 }, energy: { ...timing, value: 48 }, sleepRegularity: 80,
    state: 'ready', baselineDays: 14, context: ['hidden-context'], inputMetrics: ['Blood Oxygen'] };
}
async function scoped(permissions: Record<string, unknown>, duration = 'week', name = 'Scoped key') {
  const response = await manageApp()(manage({
    action: 'createKey', name, request: { permissions: { mode: 'custom', ...permissions }, duration }
  }));
  assert.equal(response.status, 200);
  const key = await response.json() as { id: string; key: string; expiresAt: number | null };
  assert.match(key.key, /^pwk_[\w-]{43}$/);
  return key;
}
async function toolNames(token: string, modern = true) {
  const data = await rpcBody(await app()(rpc('tools/list', {}, modern, token)));
  return data.result.tools.map((tool: { name: string }) => tool.name).sort() as string[];
}
async function callTool(token: string, name: string, args: Record<string, unknown> = {}, modern = true) {
  const data = await rpcBody(await app()(rpc('tools/call', { name, arguments: args }, modern, token)));
  assert.equal(data.error, undefined);
  assert.ok(data.result.structuredContent, JSON.stringify(data.result));
  assert.deepEqual(JSON.parse(data.result.content[0].text), data.result.structuredContent);
  return data.result.structuredContent;
}
async function forbidden(token: string, name: string, args: Record<string, unknown> = {}) {
  const response = await app()(rpc('tools/call', { name, arguments: args }, true, token));
  const text = await response.text();
  assert.doesNotMatch(text, /hidden-context|sensitive-source|private-note/);
  assert.match(text, /"error"|"isError":true/);
}

test('bearers and approval secrets are not interchangeable, and shared MCP credentials have no fallback', async () => {
  const handle = manageApp();
  const token = (await scoped({ current: ['stress'] })).key;
  for (const secret of [config.MCP_TOKEN!, config.MCP_APPROVAL_TOKEN!, config.INGEST_TOKEN, MANAGEMENT_TOKEN]) {
    assert.equal((await handle(rpc('tools/list', {}, true, secret))).status, 401);
  }
  assert.equal((await handle(manage(undefined, { authorization: 'Bearer ' + token }))).status, 401);
  assert.equal((await handle(request('/api/health', body(), token))).status, 401);
  for (const other of [config.MCP_TOKEN, config.INGEST_TOKEN, config.CRON_SECRET, MANAGEMENT_TOKEN]) {
    assert.equal(configSchema.safeParse({ ...manageConfig, MCP_APPROVAL_TOKEN: other }).success, false);
  }
  const { clientId } = store.registerOAuthClient('Synthetic', [assistantRedirect]);
  const params = { client_id: clientId, redirect_uri: assistantRedirect, code_challenge_method: 'S256',
    code_challenge: 'A'.repeat(43), state: 'request-state', scope: 'mcp' };
  const post = (values: Record<string, string> = {}, extra = '') => new Request(config.PUBLIC_URL + '/oauth/authorize', {
    method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ ...params, token: config.MCP_APPROVAL_TOKEN!, ...values }).toString() + extra });
  for (const invalid of [config.MCP_TOKEN!, token, MANAGEMENT_TOKEN]) {
    assert.equal((await handle(post({ token: invalid, mode: 'full', duration: 'week' }))).status, 401);
  }
  assert.equal((await handle(post())).status, 400);
  assert.equal((await handle(post({ mode: 'custom', duration: 'month' }))).status, 400);
  assert.equal((await handle(post({ mode: 'custom', duration: 'week', current: 'stress' }, '&mode=full'))).status, 400);
  assert.equal((await handle(post({ mode: 'custom', duration: 'week', readings: 'Steps', readingDays: '90' }))).status, 400);
  for (const origin of ['null', 'https://other.example.invalid']) {
    const forged = post({ mode: 'custom', duration: 'month', current: 'energy' });
    forged.headers.set('origin', origin);
    assert.equal((await handle(forged)).status, 403);
  }
  const denied = await handle(post({ decision: 'deny', token: '' }));
  const location = new URL(denied.headers.get('location')!);
  assert.equal(location.searchParams.get('error'), 'access_denied');
  assert.equal(location.searchParams.get('state'), 'request-state');
  assert.equal(driver.exec('SELECT * FROM oauth_codes').length, 0);
  const unconfigured = createApp(store, { ...config, MCP_APPROVAL_TOKEN: undefined }, () => {}, noNetwork);
  assert.equal((await unconfigured(post({ mode: 'full', duration: 'month' }))).status, 503);
  assert.equal((await unconfigured(rpc('tools/list', {}, true, token))).status, 200);
});

test('management validates every grant, preserves explicit full access and returns the key just once', async () => {
  const handle = manageApp();
  for (const invalid of [{}, { current: ['stress', 'stress'] }, { current: ['sleep'] }, { readings: ['Unknown'] },
    { times: true }, { writeNotes: 'true' }, { eventMetrics: ['Steps'] }, { noteDays: 31 },
    { eventOrigin: 'https://other.example.invalid', wellnessEvents: true },
    { current: ['energy'], eventOrigin: 'https://callback.example.invalid' }, { mode: 'full', readings: ['Steps'] }]) {
    assert.equal((await handle(manage({ action: 'createKey', name: 'Test',
      request: { permissions: { mode: 'custom', ...invalid }, duration: 'month' } }))).status, 400);
  }
  for (const permissions of [{ mode: 'full' }, { mode: 'custom', current: ['energy'], writeNotes: true }]) {
    assert.equal((await handle(manage({ action: 'createKey', name: 'Test', request: { permissions, duration: 'once' } }))).status, 400);
  }
  const full = await scoped({ mode: 'full' }, 'ongoing');
  assert.equal(full.expiresAt, null);
  assert.equal((await toolNames(full.key)).length, 9);
  assert.ok((await callTool(full.key, 'get_sync_status')).supportedMetrics.includes('Steps'));
  const status = await (await handle(manage())).json() as ReturnType<Store['managementSummary']>;
  assert.doesNotMatch(JSON.stringify(status), /pwk_|hidden-context/);
  assert.equal(status.grants.length, 1);
  assert.ok(status.grants[0]?.lastUsedAt);
  assert.equal(status.grants[0]?.permissions.mode, 'full');
  assert.doesNotMatch(JSON.stringify(driver.exec('SELECT * FROM oauth_tokens')), /pwk_/);
  assert.equal((await handle(manage({ action: 'revokeGrant', id: full.id }))).status, 200);
  assert.equal((await handle(rpc('tools/list', {}, true, full.key))).status, 401);
  assert.equal(driver.exec("SELECT * FROM oauth_clients WHERE redirect_uris = '[]'").length, 0);
});

test('two approvals for one OAuth client remain separate through narrowing, rotation and revocation', async () => {
  const handle = manageApp();
  const owner = await connectClient(handle, 'Same recipient');
  const tokenRequest = await approveCode(handle, owner.clientId,
    { mode: 'custom', duration: 'week', current: 'stress', readings: 'Steps', readingDays: '7' });
  const issued = await (await handle(tokenRequest())).json() as { access_token: string; refresh_token: string };
  const limited = grantFor(issued.access_token);
  assert.notEqual(grantFor(owner.access).id, limited.id);
  assert.deepEqual(await toolNames(issued.access_token), ['get_current_scores', 'get_health_changes', 'get_health_history', 'get_latest_health']);
  const narrow = (version: number, permissions: object) => handle(manage({ action: 'narrow', id: limited.id, version, permissions }));
  assert.equal((await narrow(1, { mode: 'full' })).status, 409);
  assert.equal((await narrow(1, { mode: 'custom', readings: ['Steps'], readingDays: 30 })).status, 409);
  assert.equal((await narrow(1, { mode: 'custom', readings: ['Steps'] })).status, 409);
  assert.equal((await narrow(1, { mode: 'custom', current: ['stress'] })).status, 200);
  assert.equal((await narrow(1, { mode: 'custom', current: ['stress'] })).status, 409);
  assert.deepEqual(await toolNames(issued.access_token, false), ['get_current_scores']);
  const rotate = () => handle(new Request(config.PUBLIC_URL + '/oauth/token', { method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'refresh_token', client_id: owner.clientId,
      refresh_token: issued.refresh_token }).toString() }));
  const rotated = await (await rotate()).json() as { access_token: string };
  assert.equal(grantFor(rotated.access_token).expiresAt, limited.expiresAt);
  assert.deepEqual(await toolNames(rotated.access_token), ['get_current_scores']);
  assert.equal((await handle(rpc('tools/list', {}, true, issued.access_token))).status, 401);
  assert.equal((await handle(manage({ action: 'revokeGrant', id: limited.id }))).status, 200);
  assert.equal((await handle(rpc('tools/list', {}, true, rotated.access_token))).status, 401);
  assert.equal((await toolNames(owner.access)).length, 9);
});

test('once is consumed only by one successful approved score read, including parallel calls', async () => {
  const handle = manageApp();
  const { clientId } = store.registerOAuthClient('Scores', [assistantRedirect]);
  const tokenRequest = await approveCode(handle, clientId, { mode: 'custom', current: 'energy', duration: 'once' });
  const issued = await (await handle(tokenRequest())).json() as { access_token: string; refresh_token?: string; expires_in: number };
  assert.equal(issued.refresh_token, undefined);
  assert.ok(issued.expires_in <= 600);
  const token = issued.access_token;
  assert.deepEqual(await toolNames(token), ['get_current_scores']);
  await forbidden(token, 'get_current_scores', { scores: ['energy', 'stress'] });
  const absent = { scores: { energy: { value: null, freshness: 'unavailable' } } };
  assert.deepEqual(await callTool(token, 'get_current_scores'), absent);
  await ingest(payload.parse({ ...body(), estimates: scoreData(Date.now() - 120000) }));
  assert.deepEqual(await callTool(token, 'get_current_scores'), absent);
  await ingest(payload.parse({ ...body(), estimates: scoreData(Date.now()) }));
  const calls = await Promise.all([1, 2].map(async () =>
    (await handle(rpc('tools/call', { name: 'get_current_scores', arguments: {} }, true, token))).text()));
  assert.equal(calls.filter(text => text.includes('structuredContent')).length, 1);
  for (const text of calls) assert.doesNotMatch(text, /stress|hidden-context|measuredAt|baselineDays|Blood Oxygen/);
  assert.match(calls.join(''), /"energy":\{"value":48,"freshness":"current"\}/);
  assert.equal((await handle(rpc('tools/list', {}, true, token))).status, 401);
});

test('disjoint grants expose only their own tools, including direct calls and the legacy MCP transport', async () => {
  const { key: latest } = await scoped({ readings: ['Steps'] });
  const { key: scores } = await scoped({ current: ['energy'] });
  const step = { ...body().samples[0]!, timestamp: iso(-1234), metadata: { source: 'sensitive-source' } };
  await ingest(payload.parse({ ...body(), samples: [step, { ...body('Heart Rate').samples[0], timestamp: iso(-500) }],
    estimates: scoreData(Date.now()) }));
  for (const modern of [true, false]) {
    assert.deepEqual(await toolNames(latest, modern), ['get_latest_health']);
    assert.deepEqual(await toolNames(scores, modern), ['get_current_scores']);
    const result = await callTool(latest, 'get_latest_health', {}, modern);
    assert.deepEqual(result, { samples: [{ id: step.id, type: 'Steps', unit: 'count', timestamp: step.timestamp, value: 123 }] });
    assert.deepEqual(await callTool(scores, 'get_current_scores', {}, modern),
      { scores: { energy: { value: 48, freshness: 'current' } } });
  }
  for (const name of await toolNames(directKey())) {
    if (name !== 'get_current_scores') await forbidden(scores, name);
    if (name !== 'get_latest_health') await forbidden(latest, name);
  }
  await forbidden(latest, 'get_latest_health', { metrics: ['Steps', 'Heart Rate'] });
  await forbidden(scores, 'get_current_scores', { scores: ['stress'] });
  assert.equal((await callTool(directKey(), 'get_latest_health')).samples.length, 2);
});

test('bounded history and changes filter intervals before pagination and bind opaque cursors to the grant', async () => {
  const permission = { readings: ['Steps', 'Active Energy'], readingDays: 7 };
  const first = await scoped(permission);
  const other = await scoped(permission);
  const samples = [-14 * dayMs, -7 * dayMs - 500, -2 * dayMs, -5000, -1000].map(offset => ({
    ...body().samples[0]!, timestamp: iso(offset), metadata: { source: 'sensitive-source' }
  }));
  const invisible = { ...body('Heart Rate').samples[0]!, timestamp: iso(-6000) };
  const boundary = { ...body().samples[0]!, timestamp: iso(-2000), endTimestamp: iso(dayMs) };
  await ingest(payload.parse({ ...body(), samples: [...samples, invisible, boundary], estimates: scoreData(Date.now()) }));
  const range = { from: iso(-30 * dayMs), to: iso(dayMs), limit: 2 };
  const page = await callTool(first.key, 'get_health_history', range);
  assert.deepEqual(page.samples.map((s: { id: string }) => s.id), samples.slice(2, 4).map(s => s.id));
  assert.match(page.nextCursor, /^[\w-]{43}$/);
  assert.doesNotMatch(JSON.stringify(page), /metadata|sensitive-source|estimates|revision|Heart Rate/);
  const last = await callTool(first.key, 'get_health_history', { ...range, cursor: page.nextCursor, metrics: [] });
  assert.deepEqual(last.samples.map((s: { id: string }) => s.id), [samples[4]?.id]);
  assert.equal(last.nextCursor, null);
  await forbidden(other.key, 'get_health_history', { ...range, cursor: page.nextCursor });
  await forbidden(first.key, 'get_health_history', { ...range, cursor: page.nextCursor, metrics: ['Steps'] });
  await forbidden(first.key, 'get_health_history', { ...range, cursor: page.nextCursor, to: iso(2 * dayMs) });
  await forbidden(first.key, 'get_health_changes', { cursor: page.nextCursor });
  await forbidden(first.key, 'get_health_changes', { metrics: ['Heart Rate', 'Steps'] });
  const changes = await callTool(first.key, 'get_health_changes', {});
  assert.equal(changes.samples.length, 3);
  assert.equal(changes.hasMore, false);
  assert.match(changes.cursor, /^[\w-]{43}$/);
  assert.doesNotMatch(JSON.stringify(changes), /sensitive-source|estimates|revision|Heart Rate/);
  await ingest(body('Blood Oxygen'));
  const empty = await callTool(first.key, 'get_health_changes', { cursor: changes.cursor });
  assert.deepEqual(empty, { samples: [], deletedSamples: [], cursor: changes.cursor, hasMore: false });
  const deletedSamples = [samples[0]!, samples[4]!, invisible, boundary, body().samples[0]!].map(({ type, id }) => ({ type, id }));
  await ingest(payload.parse({ ...body(), samples: [], deletedSamples }));
  const deleted = await callTool(first.key, 'get_health_changes', { cursor: changes.cursor });
  assert.deepEqual(deleted.deletedSamples, [deletedSamples[1]]);
  await forbidden(other.key, 'get_health_changes', { cursor: deleted.cursor });
  assert.equal((await manageApp()(manage({ action: 'narrow', id: first.id, version: 1,
    permissions: { mode: 'custom', readings: ['Steps'], readingDays: 7 } }))).status, 200);
  await forbidden(first.key, 'get_health_changes', { cursor: deleted.cursor });
});

test('summaries and trends return only approved UTC day fields and never raw provenance or notes', async () => {
  const { key } = await scoped({ summaries: ['sleep'], summaryDays: 7, trends: ['energy'], trendDays: 7 });
  const midnight = Math.floor(Date.now() / dayMs) * dayMs;
  const start = midnight - 12 * 3600000;
  const end = start + 7 * 3600000;
  const sleep = { ...body('Sleep Analysis').samples[0], timestamp: new Date(start).toISOString(),
    endTimestamp: new Date(end).toISOString(), value: 3, metadata: { sourceBundleIdentifier: 'sensitive-source' } };
  await ingest(payload.parse({ ...body(), samples: [sleep,
    { ...body('Heart Rate').samples[0], timestamp: new Date(start + 3000).toISOString() }],
    estimates: scoreData(end) }));
  await ingest(payload.parse({ ...body(), samples: [{ ...sleep, id: randomUUID(),
    timestamp: new Date(start - 6 * dayMs).toISOString(), endTimestamp: new Date(end - 6 * dayMs).toISOString() }],
    estimates: scoreData(end - 6 * dayMs) }));
  await store.logNote({ tags: [], note: 'private-note', timestamp: new Date(start).toISOString() });
  const day = new Date(start).toISOString().slice(0, 10);
  const summary = await callTool(key, 'get_daily_summary', { from: iso(-40 * dayMs), to: iso() });
  assert.deepEqual(summary, { timezone: 'UTC', days: [{ date: day,
    sleep: { hours: 7, coreMinutes: 420, deepMinutes: 0, remMinutes: 0, awakeMinutes: 0 } }] });
  const slice = { from: new Date(start + 1).toISOString(), to: new Date(start + 2).toISOString() };
  assert.deepEqual(await callTool(key, 'get_daily_summary', slice), summary);
  await forbidden(key, 'get_daily_summary', { ...slice, timezone: 'Asia/Kolkata' });
  assert.deepEqual(await callTool(key, 'get_wellness_trends', { days: 60 }),
    { days: [{ date: day, energy: 48 }], averages: { energy: 48 } });
});

test('receiver note reads and writes are separate and bounded even with an explicit outside window', async () => {
  const reader = await scoped({ noteDays: 7 });
  const writer = await scoped({ writeNotes: true });
  assert.deepEqual(await toolNames(writer.key), ['log_health_note']);
  assert.deepEqual(await toolNames(reader.key), ['get_health_notes']);
  await forbidden(writer.key, 'get_health_notes');
  await forbidden(reader.key, 'log_health_note', { note: 'post' });
  for (const [offset, note] of [[-15 * dayMs, 'older'], [-10000, 'recent'], [dayMs, 'future']] as const) {
    const result = await callTool(writer.key, 'log_health_note', { note, timestamp: iso(offset) });
    assert.deepEqual(result, { saved: true });
  }
  const data = await callTool(reader.key, 'get_health_notes', { from: iso(-30 * dayMs), to: iso(30 * dayMs) });
  assert.deepEqual(data.notes.map((n: { note: string }) => n.note), ['recent']);
  const all = await callTool(directKey(), 'get_health_notes');
  assert.equal(all.notes.length, 3);
  assert.match(data.notes[0].author, /^assistant-[a-f0-9]{12}$/);
  assert.equal(data.notes[0].author, all.notes[1].author);
});

test('event-only grants restrict origin, type, measurements and counts, and narrowing clears pending delivery', async () => {
  const handle = manageApp(challengeOk);
  const { key, id } = await scoped({ eventMetrics: ['Steps'], eventOrigin: 'https://callback.example.invalid', current: ['stress'] });
  async function handleRequest(method: string, params: object) {
    return handle(rpc(method, { ...params }, true, key));
  }
  const list = await rpcBody(await handleRequest('events/list', {}));
  assert.deepEqual(list.result.events.map((s: { name: string }) => s.name), ['health.updated']);
  assert.ok((await rpcBody(await handleRequest('events/subscribe', subscribeInput(undefined, ['Heart Rate'])))).error);
  assert.ok((await rpcBody(await handleRequest('events/subscribe', subscribeInput('https://other.example.invalid/hook')))).error);
  const subscribed = await rpcBody(await handleRequest('events/subscribe', subscribeInput()));
  assert.ok(subscribed.result.id);
  const older = { ...body().samples[0], timestamp: iso(-dayMs) };
  await ingest(payload.parse({ ...body(), samples: [older] }), randomUUID(), false);
  assert.deepEqual(await store.claim(), []);
  const visible = { ...body().samples[0], timestamp: iso() };
  const hidden = { ...body('Heart Rate').samples[0], timestamp: iso() };
  await ingest(payload.parse({ ...body(), samples: [older, visible, hidden], estimates: scoreData(Date.now()) }), randomUUID(), false);
  const items = await store.claim();
  assert.equal(items.length, 1);
  assert.notEqual(items[0]?.event.data.batchId, items[0]?.event_id);
  assert.deepEqual(items[0]?.event.data, { batchId: items[0]?.event.eventId, metrics: ['Steps'], sampleCount: 1, deletionCount: 0 });
  assert.ok(store.canDeliver(items[0]!));
  await store.finish(items[0]!, 503);
  assert.equal((await handle(manage({ action: 'narrow', id, version: 1, permissions: { mode: 'custom', current: ['stress'] } }))).status, 200);
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 0);
  assert.equal(driver.exec('SELECT * FROM deliveries').length, 0);
  assert.ok(!store.canDeliver(items[0]!));
});

test('revocation during callback verification cannot resurrect a subscription', async () => {
  const { key, id } = await scoped({ eventOrigin: 'https://callback.example.invalid', wellnessEvents: true });
  const handle = manageApp(async (url, init) => {
    store.access.revoke(id);
    return challengeOk(url, init);
  });
  const input = { ...subscribeInput(), name: 'wellness.updated', arguments: {} };
  const response = await handle(rpc('events/subscribe', input, true, key));
  assert.match(await response.text(), /"error"/);
  assert.equal(driver.exec('SELECT * FROM subscriptions').length, 0);
});

test('expired grants disable access, queued deliveries and refresh even before cleanup', async () => {
  const handle = manageApp(challengeOk);
  const client = await connectClient(handle, 'Expires');
  const grant = grantFor(client.access);
  await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, client.access)));
  await ingest(body(), randomUUID(), false);
  const claimed = await store.claim();
  assert.equal(claimed.length, 1);
  driver.exec('UPDATE assistant_grants SET expires_at_ms = ? WHERE id = ?', Date.now() - 1, grant.id);
  assert.equal(store.canDeliver(claimed[0]!), false);
  assert.equal((await handle(rpc('tools/list', {}, true, client.access))).status, 401);
  const response = await handle(new Request(config.PUBLIC_URL + '/oauth/token', { method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({
      grant_type: 'refresh_token', client_id: client.clientId, refresh_token: client.refresh }).toString() }));
  assert.equal(response.status, 400);
  await store.cleanup();
  assert.equal(driver.exec('SELECT * FROM assistant_grants').length, 0);
  assert.equal(driver.exec('SELECT * FROM deliveries').length, 0);
});

test('a five-minute approval code is single-use, replaceable, and sufficient without a standing browser credential', async () => {
  const handle = createApp(store, { ...manageConfig, MCP_APPROVAL_TOKEN: undefined }, () => {}, noNetwork);
  const issue = async () => {
    const response = await handle(manage({ action: 'createApproval' }));
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    const data = await response.json() as { code: string; expiresAt: number };
    assert.match(data.code, /^pwa_[a-zA-Z0-9_-]{43}$/);
    assert.ok(data.expiresAt <= Date.now() + 300000);
    return data.code;
  };
  const client = store.registerOAuthClient('Test', [assistantRedirect]);
  const post = (token: string, confirmed = true) => handle(new Request(config.PUBLIC_URL + '/oauth/authorize', {
    method: 'POST', headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ client_id: client.clientId, redirect_uri: assistantRedirect,
      code_challenge_method: 'S256', code_challenge: 'A'.repeat(43), mode: 'full',
      duration: 'ongoing', ...(confirmed ? { confirmFull: 'yes' } : {}), token }).toString()
  }));
  const old = await issue();
  const current = await issue();
  const wake = store.nextWakeupMs(false);
  assert.ok(wake && wake <= Date.now() + 300000);
  assert.equal((await handle(rpc('tools/list', {}, true, current))).status, 401);
  assert.equal((await post(old)).status, 401);
  assert.equal((await post(current, false)).status, 400);
  assert.doesNotMatch(JSON.stringify(driver.exec('SELECT * FROM approval_code')), /pwa_/);
  assert.deepEqual((await Promise.all([post(current), post(current)])).map(r => r.status).sort(), [302, 401]);
  const expired = await issue();
  driver.exec('UPDATE approval_code SET expires_at_ms = ?', Date.now() - 1);
  assert.equal((await post(expired)).status, 401);
  await store.cleanup();
  assert.equal(driver.exec('SELECT * FROM approval_code').length, 0);
});

test('owner can shorten but never extend an ongoing key or turn bounded history into all-time latest', async () => {
  const handle = manageApp();
  const { key, id } = await scoped({ mode: 'full' }, 'ongoing');
  const reduce = (version: number, readingDays: number, limitDays?: number) => handle(manage({
    action: 'narrow', id, version, permissions: { mode: 'custom', readings: ['Steps'], readingDays }, limitDays
  }));
  await ingest(payload.parse({ ...body(), samples: [{ ...body().samples[0], timestamp: iso(-20 * dayMs) }] }));
  assert.equal((await reduce(1, 30, 30)).status, 200);
  assert.equal((await callTool(key, 'get_latest_health')).samples.length, 1);
  assert.equal((await reduce(2, 7, 7)).status, 200);
  assert.deepEqual((await callTool(key, 'get_latest_health')).samples, []);
  assert.equal((await reduce(3, 7, 30)).status, 409);
  assert.equal((await reduce(3, 0)).status, 409);
  assert.deepEqual((await callTool(key, 'get_latest_health')).samples, []);
  assert.ok(grantFor(key).expiresAt <= Date.now() + 7 * dayMs);
  const latest = await scoped({ readings: ['Steps'] });
  assert.equal((await callTool(latest.key, 'get_latest_health')).samples.length, 1);
  assert.equal((await handle(manage({ action: 'narrow', id: latest.id, version: 1,
    permissions: { mode: 'custom', readings: ['Steps'], readingDays: 7 } }))).status, 409);
});

test('a damaged grant fails closed without blocking healthy connections, management, or new uploads', async () => {
  const handle = manageApp(challengeOk);
  const broken = await scoped({ mode: 'full' });
  const healthy = await scoped({ readings: ['Steps'] });
  await rpcBody(await handle(rpc('events/subscribe', subscribeInput(), true, broken.key)));
  for (const corrupt of ['{', '{"mode":"unknown"}', '{"mode":"full","unrecognized":true}']) {
    driver.exec('UPDATE assistant_grants SET permissions = ? WHERE id = ?', corrupt, broken.id);
    assert.equal((await handle(rpc('tools/list', {}, true, broken.key))).status, 401);
    assert.equal((await handle(request('/api/health', body()))).status, 200);
    assert.deepEqual(await toolNames(healthy.key), ['get_latest_health']);
    assert.deepEqual(store.managementSummary(true).grants.map(g => g.id), [healthy.id]);
  }
});

test('limited UTC sleep is split at midnight and a single heart sample cannot produce an exact pulse', async () => {
  const { key } = await scoped({ summaries: ['sleep', 'heart'] });
  const midnight = Math.floor(Date.now() / dayMs) * dayMs - dayMs;
  const hour = (value: number) => new Date(midnight + value * 3600000).toISOString();
  const sleep = { ...body('Sleep Analysis').samples[0], timestamp: hour(-1), endTimestamp: hour(7), value: 3 };
  await ingest(payload.parse({ ...body(), samples: [sleep, { ...body('Heart Rate').samples[0], timestamp: hour(3) }] }));
  const { days } = await callTool(key, 'get_daily_summary', { from: hour(-1), to: hour(7) });
  assert.deepEqual(days.map((d: { sleep: object }) => d.sleep), [
    { hours: 1, coreMinutes: 60, deepMinutes: 0, remMinutes: 0, awakeMinutes: 0 },
    { hours: 7, coreMinutes: 420, deepMinutes: 0, remMinutes: 0, awakeMinutes: 0 }
  ]);
  assert.equal(days[1].heart.medianBpm, null);
  assert.equal(Object.hasOwn(days[1].heart, 'minBpm'), false);
  assert.equal(Object.hasOwn(days[1].heart, 'maxBpm'), false);
  const subset = await callTool(key, 'get_daily_summary', { from: hour(1), to: hour(2) });
  assert.deepEqual(subset.days, [days[1]]);
});
