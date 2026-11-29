import { createHash, randomUUID } from 'node:crypto';
import { z } from 'zod';
import { estimates, sample, metric, type ChangesQuery, type HistoryQuery, type Payload, timestamp } from './contracts.js';

export type Query = (sql: string, values?: unknown[]) => Promise<unknown[]>;
const event = z.object({ eventId: z.uuid(), name: z.literal('health.updated'), timestamp,
  data: z.object({ batchId: z.uuid(), metrics: z.array(z.string()), sampleCount: z.number(), deletionCount: z.number(), estimatesUpdated: z.boolean().optional() }),
  cursor: z.null() });
const delivery = z.object({ event_id: z.uuid(), target: z.string(), attempts: z.number(), lease: z.uuid(),
  url: z.string().nullable(), secret: z.string().nullable(), event });
export type Delivery = z.infer<typeof delivery>;

export class Store {
  constructor(readonly query: Query) {}

  async ingest(id: string, digest: string, body: Payload, grokEnabled: boolean) {
    const rows = await this.query('SELECT ingest_health($1, $2, $3::jsonb, $4) AS result',
      [id, digest, JSON.stringify(body), grokEnabled]);
    return z.object({ result: z.object({ duplicate: z.boolean(), conflict: z.boolean() }) }).parse(rows[0]).result;
  }

  async latest(types: string[]) {
    const rows = await this.query(`SELECT DISTINCT ON (type) data FROM samples
      WHERE NOT deleted AND ($1::jsonb = '[]'::jsonb OR $1::jsonb ? type)
      ORDER BY type, timestamp DESC, id DESC`, [JSON.stringify(types)]);
    return rows.map(row => z.object({ data: sample }).parse(row).data);
  }

  async estimates(now = new Date()) {
    const rows = await this.query(`SELECT estimates FROM batches WHERE estimates IS NOT NULL
      ORDER BY (estimates->>'calculatedAt')::timestamptz DESC, received_at DESC LIMIT 1`);
    if (!rows.length) return null;
    const value = z.object({ estimates }).parse(rows[0]).estimates;
    const current = (score: typeof value.stress) => score && Date.parse(score.validUntil) > now.getTime() ? score : null;
    return { ...value, stress: current(value.stress), energy: current(value.energy),
      stale: !current(value.stress) && !current(value.energy),
      note: 'Personal heuristic estimates, not Welltory scores or measured psychological stress. Scores match the phone snapshot; do not recalculate them. Compare trends within the same algorithm version; a model update is not a physiological change.' };
  }

  async history(input: HistoryQuery) {
    const cursor = input.cursor ? z.object({ timestamp, id: z.uuid(), type: z.string() })
      .parse(JSON.parse(Buffer.from(input.cursor, 'base64url').toString())) : undefined;
    const rows = await this.query(`SELECT data FROM samples WHERE NOT deleted
      AND timestamp BETWEEN $1::timestamptz AND $2::timestamptz
      AND ($3::jsonb = '[]'::jsonb OR $3::jsonb ? type)
      AND ($4::timestamptz IS NULL OR (timestamp, id, type) > ($4::timestamptz, $5::uuid, $6::text))
      ORDER BY timestamp, id, type LIMIT $7`,
      [input.from, input.to, JSON.stringify(input.metrics), cursor?.timestamp ?? null,
        cursor?.id ?? null, cursor?.type ?? null, input.limit + 1]);
    const all = rows.map(row => z.object({ data: sample }).parse(row).data);
    const samples = all.slice(0, input.limit);
    const last = samples.at(-1);
    const nextCursor = all.length > input.limit && last ? Buffer.from(JSON.stringify({
      timestamp: last.timestamp, id: last.id, type: last.type
    })).toString('base64url') : null;
    return { samples, nextCursor };
  }

  async changes(input: ChangesQuery) {
    const position = z.object({ revision: z.string().regex(/^\d+$/), id: z.uuid(), type: metric });
    const cursor = input.cursor ? position.parse(JSON.parse(Buffer.from(input.cursor, 'base64url').toString())) : undefined;
    const rows = await this.query(`SELECT revision::text, id, type, deleted, data FROM samples
      WHERE ($1::bigint IS NULL OR (revision, id, type) > ($1::bigint, $2::uuid, $3::text))
        AND ($4::jsonb = '[]'::jsonb OR $4::jsonb ? type)
      ORDER BY revision, id, type LIMIT $5`,
      [cursor?.revision ?? null, cursor?.id ?? null, cursor?.type ?? null, JSON.stringify(input.metrics), input.limit + 1]);
    const parsed = rows.map(row => position.extend({ deleted: z.boolean(), data: sample.nullable() }).parse(row));
    const page = parsed.slice(0, input.limit);
    const last = page.at(-1);
    return {
      samples: page.flatMap(row => row.deleted || !row.data ? [] : [row.data]),
      deletedSamples: page.filter(row => row.deleted).map(({ id, type }) => ({ id, type })),
      cursor: last ? Buffer.from(JSON.stringify({ revision: last.revision, id: last.id, type: last.type })).toString('base64url')
        : input.cursor ?? null,
      hasMore: parsed.length > input.limit,
      estimates: await this.estimates()
    };
  }

  async status(now = new Date()) {
    const rows = await this.query(`SELECT jsonb_build_object(
      'lastReceivedAt', (SELECT received_at FROM batches ORDER BY received_at DESC LIMIT 1),
      'lastDeviceSyncAt', (SELECT sync_timestamp FROM batches ORDER BY received_at DESC LIMIT 1),
      'enabledMetrics', (SELECT enabled_metrics FROM batches WHERE enabled_metrics IS NOT NULL ORDER BY received_at DESC LIMIT 1),
      'sampleCount', (SELECT count(*) FROM samples WHERE NOT deleted),
      'pendingDeliveries', (SELECT count(*) FROM deliveries WHERE NOT completed AND attempts < 8),
      'failedDeliveries', (SELECT count(*) FROM deliveries WHERE NOT completed AND attempts >= 8)
    ) AS status`);
    const result = z.object({ status: z.object({
      lastReceivedAt: z.string().nullable(), lastDeviceSyncAt: z.string().nullable(),
      enabledMetrics: z.array(z.string()).nullable(), sampleCount: z.number(),
      pendingDeliveries: z.number(), failedDeliveries: z.number()
    }) }).parse(rows[0]).status;
    return { ...result, estimates: await this.estimates(now), stale: !result.lastReceivedAt || now.getTime() - Date.parse(result.lastReceivedAt) > 90 * 60_000,
      freshnessNote: 'Upload freshness is not measurement freshness. Check each sample timestamp. Missing data does not prove HealthKit permission was granted or denied.' };
  }

  async subscribe(url: string, secret: string, types: string[], ttlMs: number) {
    const metrics = [...new Set(types)].sort();
    const id = createHash('sha256').update(JSON.stringify(['personal', url, 'health.updated', metrics])).digest('hex');
    const expires = new Date(Date.now() + ttlMs).toISOString();
    await this.query(`INSERT INTO subscriptions(id, url, secret, metrics, expires_at) VALUES($1,$2,$3,$4::jsonb,$5)
      ON CONFLICT(id) DO UPDATE SET secret = EXCLUDED.secret, expires_at = EXCLUDED.expires_at`,
      [id, url, secret, JSON.stringify(metrics), expires]);
    return { id, refreshBefore: expires, cursor: null, truncated: false };
  }

  async unsubscribe(url: string, types: string[]) {
    const id = createHash('sha256').update(JSON.stringify(['personal', url, 'health.updated', [...new Set(types)].sort()])).digest('hex');
    const rows = await this.query(`WITH removed AS (DELETE FROM subscriptions WHERE id = $1 RETURNING id),
      cleared AS (DELETE FROM deliveries WHERE target IN (SELECT id FROM removed) RETURNING event_id)
      SELECT id FROM removed`, [id]);
    return rows.length > 0;
  }

  async claim(grokIntervalSeconds = 900, eventsEnabled = true) {
    const rows = await this.query(`WITH gate AS (
      UPDATE delivery_gate SET next_grok_at = now() + $2 * interval '1 second'
      WHERE next_grok_at <= now() AND EXISTS (SELECT 1 FROM deliveries
        WHERE target = 'grok' AND NOT completed AND attempts < 8 AND next_attempt <= now()) RETURNING id
    ), pending AS (
      SELECT d.event_id, d.target FROM deliveries d
      LEFT JOIN subscriptions s ON s.id = d.target
      WHERE NOT d.completed AND d.attempts < 8 AND d.next_attempt <= now()
        AND ((d.target = 'grok' AND EXISTS (SELECT 1 FROM gate) AND d.event_id = (
          SELECT x.event_id FROM deliveries x JOIN events e ON e.id = x.event_id
          WHERE x.target = 'grok' AND NOT x.completed AND x.attempts < 8 AND x.next_attempt <= now()
          ORDER BY e.sequence DESC LIMIT 1)) OR ($3 AND s.expires_at > now()))
      ORDER BY d.next_attempt LIMIT 20 FOR UPDATE OF d SKIP LOCKED
    ), claimed AS (
      UPDATE deliveries d SET lease = $1, next_attempt = now() + interval '2 minutes', attempts = attempts + 1
      FROM pending p WHERE d.event_id = p.event_id AND d.target = p.target RETURNING d.*
    ) SELECT c.event_id, c.target, c.attempts, c.lease, s.url, s.secret,
      jsonb_build_object('eventId', e.id, 'name', 'health.updated', 'timestamp', e.created_at,
        'data', e.data, 'cursor', NULL) AS event
    FROM claimed c JOIN events e ON e.id = c.event_id LEFT JOIN subscriptions s ON s.id = c.target`,
      [randomUUID(), grokIntervalSeconds, eventsEnabled]);
    return rows.map(row => delivery.parse(row));
  }

  async finish(item: Delivery, status: number) {
    const terminal = status === 410 || status === 413;
    const success = status >= 200 && status < 300;
    const seconds = Math.min(3600, 15 * 2 ** (item.attempts - 1));
    const updated = await this.query(`UPDATE deliveries SET completed = $4, last_status = $5,
      attempts = CASE WHEN $6 THEN 8 ELSE attempts END,
      next_attempt = now() + $7 * interval '1 second', lease = NULL
      WHERE event_id = $1 AND target = $2 AND lease = $3 RETURNING event_id`,
      [item.event_id, item.target, item.lease, success, status, terminal, seconds]);
    if (!updated.length) return;
    if (item.target === 'grok') {
      if (success) {
        await this.query(`UPDATE deliveries SET completed = true WHERE target = 'grok' AND NOT completed
          AND event_id IN (SELECT id FROM events WHERE sequence <= (SELECT sequence FROM events WHERE id = $1))`, [item.event_id]);
      } else {
        await this.query(`UPDATE delivery_gate SET next_grok_at = LEAST(next_grok_at, now() + $1 * interval '1 second') WHERE id`,
          [terminal ? 0 : seconds]);
      }
    }
  }

  async cleanup() {
    await this.query("DELETE FROM events WHERE created_at < now() - interval '7 days'");
    await this.query('DELETE FROM subscriptions WHERE expires_at <= now()');
    await this.query("DELETE FROM deliveries WHERE target <> 'grok' AND NOT EXISTS (SELECT 1 FROM subscriptions WHERE id = target)");
  }
}
