import { createHash, randomUUID } from 'node:crypto';
import { z } from 'zod';
import {
  estimates, sample, metric, timestamp, eventName, type EventName,
  type ChangesQuery, type DailySummaryQuery, type HealthNotesQuery,
  type HistoryQuery, type LogHealthNoteInput, type Payload, type WellnessTrendsQuery
} from './contracts.js';

export interface SqlDriver {
  exec(sql: string, ...params: unknown[]): Record<string, unknown>[];
  transaction<T>(fn: () => T): T;
}

// Unowned subscriptions keep their original ID; OAuth-owned ones hash their client in, so clients cannot collide.
export function subscriptionId(url: string, types: string[], name: EventName, owner: string | null = null) {
  const identity = ['personal', url, name, [...new Set(types)].sort()];
  return createHash('sha256').update(JSON.stringify(owner === null ? identity : [...identity, owner])).digest('hex');
}

const eventSchema = z.object({
  eventId: z.string().min(1),
  name: eventName,
  timestamp,
  data: z.object({
    batchId: z.uuid(),
    metrics: z.array(z.string()),
    sampleCount: z.number(),
    deletionCount: z.number(),
    estimatesUpdated: z.boolean().optional()
  }),
  cursor: z.null()
});
const deliverySchema = z.object({
  event_id: z.uuid(),
  target: z.string(),
  attempts: z.number(),
  lease: z.uuid(),
  url: z.string().nullable(),
  secret: z.string().nullable(),
  event: eventSchema
});
const contextNoteRow = z.object({
  id: z.uuid(),
  timestamp: z.string(),
  tags: z.array(z.string()),
  note: z.string()
});
export type Delivery = z.infer<typeof deliverySchema>;

const SCHEMA_STATEMENTS = [
  `CREATE TABLE IF NOT EXISTS batches (
    id TEXT PRIMARY KEY,
    digest TEXT NOT NULL,
    received_at_ms INTEGER NOT NULL,
    received_at TEXT NOT NULL,
    sync_timestamp TEXT NOT NULL,
    timezone TEXT NOT NULL,
    enabled_metrics TEXT,
    estimates TEXT,
    calculated_at_ms INTEGER
  )`,
  `CREATE INDEX IF NOT EXISTS batches_received ON batches (received_at_ms DESC)`,
  `CREATE INDEX IF NOT EXISTS batches_estimates ON batches (calculated_at_ms DESC, received_at_ms DESC) WHERE estimates IS NOT NULL`,
  `CREATE TABLE IF NOT EXISTS samples (
    type TEXT NOT NULL,
    id TEXT NOT NULL,
    timestamp_ms INTEGER,
    data TEXT,
    deleted INTEGER NOT NULL DEFAULT 0,
    revision INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (type, id)
  )`,
  `CREATE INDEX IF NOT EXISTS samples_history ON samples (timestamp_ms, id, type) WHERE deleted = 0`,
  `CREATE INDEX IF NOT EXISTS samples_latest ON samples (type, timestamp_ms DESC, id DESC) WHERE deleted = 0`,
  `CREATE INDEX IF NOT EXISTS samples_changes ON samples (revision, id, type)`,
  `CREATE TABLE IF NOT EXISTS events (
    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
    id TEXT NOT NULL UNIQUE,
    created_at_ms INTEGER NOT NULL,
    created_at TEXT NOT NULL,
    data TEXT NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS subscriptions (
    id TEXT PRIMARY KEY,
    url TEXT NOT NULL,
    secret TEXT NOT NULL,
    metrics TEXT NOT NULL,
    event_name TEXT NOT NULL DEFAULT 'health.updated',
    expires_at_ms INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS deliveries (
    event_id TEXT NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    target TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_attempt_ms INTEGER NOT NULL,
    lease TEXT,
    completed INTEGER NOT NULL DEFAULT 0,
    last_status INTEGER,
    PRIMARY KEY (event_id, target)
  )`,
  `CREATE INDEX IF NOT EXISTS deliveries_pending ON deliveries (completed, attempts, next_attempt_ms)`,
  `CREATE TABLE IF NOT EXISTS delivery_gate (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    next_grok_at_ms INTEGER NOT NULL
  )`,
  `INSERT INTO delivery_gate(id, next_grok_at_ms) VALUES (1, 0) ON CONFLICT DO NOTHING`,
  `CREATE TABLE IF NOT EXISTS context_notes (
    id TEXT PRIMARY KEY,
    timestamp_ms INTEGER NOT NULL,
    timestamp TEXT NOT NULL,
    tags TEXT NOT NULL DEFAULT '[]',
    note TEXT NOT NULL DEFAULT '',
    created_at_ms INTEGER NOT NULL
  )`,
  `CREATE INDEX IF NOT EXISTS context_notes_timestamp ON context_notes (timestamp_ms DESC, id DESC)`,
  `CREATE TABLE IF NOT EXISTS oauth_clients (
    client_id TEXT PRIMARY KEY,
    client_name TEXT NOT NULL,
    redirect_uris TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS oauth_codes (
    code_hash TEXT PRIMARY KEY,
    client_id TEXT NOT NULL,
    redirect_uri TEXT NOT NULL,
    code_challenge TEXT NOT NULL,
    resource TEXT,
    expires_at_ms INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS oauth_tokens (
    access_hash TEXT PRIMARY KEY,
    refresh_hash TEXT NOT NULL UNIQUE,
    client_id TEXT NOT NULL,
    scope TEXT NOT NULL,
    access_expires_at_ms INTEGER NOT NULL,
    refresh_expires_at_ms INTEGER NOT NULL,
    created_at_ms INTEGER NOT NULL
  )`,
  `CREATE INDEX IF NOT EXISTS oauth_tokens_client ON oauth_tokens (client_id)`,
  `CREATE INDEX IF NOT EXISTS oauth_codes_client ON oauth_codes (client_id)`,
  `CREATE TABLE IF NOT EXISTS event_activity (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    last_event_at_ms INTEGER,
    last_failure_at_ms INTEGER
  )`,
  `INSERT INTO event_activity(id) VALUES (1) ON CONFLICT DO NOTHING`
];

function median(values: number[]): number | null {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  const value = sorted.length % 2 === 0 ? (sorted[mid - 1]! + sorted[mid]!) / 2 : sorted[mid]!;
  return Math.round(value * 10) / 10;
}

function round1(value: number): number {
  return Math.round(value * 10) / 10;
}

function unionSleepHours(intervals: Array<{ start: number; end: number }>): { hours: number; onsetAt: string | null; wakeAt: string | null } {
  const valid = intervals.filter(item => item.end > item.start).sort((a, b) => a.start - b.start);
  if (!valid.length) return { hours: 0, onsetAt: null, wakeAt: null };
  let totalMs = 0;
  let currentStart = valid[0]!.start;
  let currentEnd = valid[0]!.end;
  for (let i = 1; i < valid.length; i++) {
    const next = valid[i]!;
    if (next.start <= currentEnd) {
      currentEnd = Math.max(currentEnd, next.end);
    } else {
      totalMs += currentEnd - currentStart;
      currentStart = next.start;
      currentEnd = next.end;
    }
  }
  totalMs += currentEnd - currentStart;
  return {
    hours: Math.round((totalMs / 3_600_000) * 100) / 100,
    onsetAt: new Date(valid[0]!.start).toISOString(),
    wakeAt: new Date(valid.reduce((max, item) => Math.max(max, item.end), valid[0]!.end)).toISOString()
  };
}

function placeholders(count: number): string {
  return Array.from({ length: count }, () => '?').join(', ');
}

export class Store {
  constructor(readonly sql: SqlDriver) {
    this.init();
  }

  init() {
    for (const statement of SCHEMA_STATEMENTS) {
      this.sql.exec(statement);
    }
    const columns = this.sql.exec('PRAGMA table_info(subscriptions)').map(row => row['name']);
    if (!columns.includes('event_name')) {
      this.sql.exec("ALTER TABLE subscriptions ADD COLUMN event_name TEXT NOT NULL DEFAULT 'health.updated'");
    }
    // NULL marks subscriptions made with MCP_TOKEN or before ownership existed. Only MCP_TOKEN can manage them.
    if (!columns.includes('owner_client_id')) {
      this.sql.exec('ALTER TABLE subscriptions ADD COLUMN owner_client_id TEXT');
    }
    this.sql.exec('CREATE INDEX IF NOT EXISTS subscriptions_owner ON subscriptions (owner_client_id)');
  }

  async ingest(id: string, digest: string, body: Payload, grokEnabled: boolean, eventsEnabled = true) {
    return this.sql.transaction(() => {
      const existing = this.sql.exec('SELECT digest FROM batches WHERE id = ?', id);
      if (existing.length > 0) {
        const existingHash = String(existing[0]!['digest']);
        return { duplicate: true, conflict: existingHash !== digest };
      }

      const nowMs = Date.now();
      const nowIso = new Date(nowMs).toISOString();
      const calculatedAtMs = body.estimates ? Date.parse(body.estimates.calculatedAt) : null;

      this.sql.exec(
        `INSERT INTO batches(id, digest, received_at_ms, received_at, sync_timestamp, timezone, enabled_metrics, estimates, calculated_at_ms)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        id,
        digest,
        nowMs,
        nowIso,
        body.syncTimestamp,
        body.deviceTimezone,
        body.enabledMetrics ? JSON.stringify(body.enabledMetrics) : null,
        body.estimates ? JSON.stringify(body.estimates) : null,
        calculatedAtMs
      );

      let newRevision = 0;
      const changedSet = new Set<string>();
      for (const item of body.samples) changedSet.add(item.type);
      for (const item of body.deletedSamples) changedSet.add(item.type);
      const changedTypes = [...changedSet].sort();

      if (body.samples.length + body.deletedSamples.length > 0 || body.estimates !== undefined) {
        const eventData = {
          batchId: id,
          metrics: changedTypes,
          // Keep per-type counts inside storage so filtered callbacks cannot expose the rest of a batch.
          counts: Object.fromEntries(changedTypes.map(type => [type, {
            samples: body.samples.filter(sample => sample.type === type).length,
            deletions: body.deletedSamples.filter(sample => sample.type === type).length
          }])),
          sampleCount: body.samples.length,
          deletionCount: body.deletedSamples.length,
          estimatesUpdated: body.estimates !== undefined
        };
        const insertedEvent = this.sql.exec(
          'INSERT INTO events(id, created_at_ms, created_at, data) VALUES (?, ?, ?, ?) RETURNING sequence',
          id,
          nowMs,
          nowIso,
          JSON.stringify(eventData)
        );
        newRevision = Number(insertedEvent[0]!['sequence']);
      }

      const seenSamples = new Set<string>();
      for (const item of body.samples) {
        if (!item.id) throw new Error('Health samples require IDs');
        const key = `${item.type}:${item.id}`;
        if (seenSamples.has(key)) throw new Error('Duplicate sample in batch');
        seenSamples.add(key);
        this.sql.exec(
          `INSERT INTO samples(type, id, timestamp_ms, data, deleted, revision)
           VALUES (?, ?, ?, ?, 0, ?)
           ON CONFLICT(type, id) DO UPDATE SET
             timestamp_ms = excluded.timestamp_ms,
             data = excluded.data,
             revision = excluded.revision
           WHERE samples.deleted = 0`,
          item.type,
          item.id,
          Date.parse(item.timestamp),
          JSON.stringify(item),
          newRevision
        );
      }

      const seenDeletions = new Set<string>();
      for (const item of body.deletedSamples) {
        const key = `${item.type}:${item.id}`;
        if (seenDeletions.has(key)) throw new Error('Duplicate deletion in batch');
        seenDeletions.add(key);
        this.sql.exec(
          `INSERT INTO samples(type, id, timestamp_ms, data, deleted, revision)
           VALUES (?, ?, NULL, NULL, 1, ?)
           ON CONFLICT(type, id) DO UPDATE SET
             deleted = 1,
             data = NULL,
             timestamp_ms = NULL,
             revision = excluded.revision`,
          item.type,
          item.id,
          newRevision
        );
      }

      if (newRevision > 0) {
        if (grokEnabled) {
          this.sql.exec(
            "INSERT INTO deliveries(event_id, target, next_attempt_ms) VALUES (?, 'grok', ?)",
            id,
            nowMs
          );
        }
        const subs = eventsEnabled ? this.sql.exec(
          'SELECT id, metrics, event_name FROM subscriptions WHERE expires_at_ms > ?',
          nowMs
        ) : [];
        for (const sub of subs) {
          const subMetrics = z.array(z.string()).parse(JSON.parse(String(sub['metrics'])));
          const matches = sub['event_name'] === 'wellness.updated' ? body.estimates !== undefined
            : subMetrics.length === 0 || subMetrics.some(type => changedSet.has(type));
          if (matches) {
            this.sql.exec(
              'INSERT INTO deliveries(event_id, target, next_attempt_ms) VALUES (?, ?, ?)',
              id,
              String(sub['id']),
              nowMs
            );
          }
        }
      }

      return { duplicate: false, conflict: false };
    });
  }

  async latest(types: string[]) {
    const filterSql = types.length ? `AND type IN (${placeholders(types.length)})` : '';
    const rows = this.sql.exec(
      `SELECT data FROM (
         SELECT data, ROW_NUMBER() OVER (PARTITION BY type ORDER BY timestamp_ms DESC, id DESC) AS rn
         FROM samples
         WHERE deleted = 0 ${filterSql}
       ) WHERE rn = 1`,
      ...types
    );
    return rows.map(row => sample.parse(JSON.parse(String(row['data']))));
  }

  async estimates(now = new Date()) {
    const rows = this.sql.exec(
      `SELECT estimates FROM batches WHERE estimates IS NOT NULL
       ORDER BY calculated_at_ms DESC, received_at_ms DESC LIMIT 1`
    );
    if (!rows.length) return null;
    const value = estimates.parse(JSON.parse(String(rows[0]!['estimates'])));
    const current = (score: typeof value.stress) => score && Date.parse(score.validUntil) > now.getTime() ? score : null;
    return {
      ...value,
      stress: current(value.stress),
      energy: current(value.energy),
      stale: !current(value.stress) && !current(value.energy),
      note: 'Personal heuristic estimates, not Welltory scores or measured psychological stress. Scores match the phone snapshot; do not recalculate them. Compare trends within the same algorithm version; a model update is not a physiological change.'
    };
  }

  async history(input: HistoryQuery) {
    const cursor = input.cursor
      ? z.object({ timestamp, id: z.uuid(), type: z.string() })
        .parse(JSON.parse(Buffer.from(input.cursor, 'base64url').toString()))
      : undefined;
    const params: unknown[] = [Date.parse(input.from), Date.parse(input.to)];
    let where = 'WHERE deleted = 0 AND timestamp_ms BETWEEN ? AND ?';
    if (input.metrics.length) {
      where += ` AND type IN (${placeholders(input.metrics.length)})`;
      params.push(...input.metrics);
    }
    if (cursor) {
      where += ' AND (timestamp_ms, id, type) > (?, ?, ?)';
      params.push(Date.parse(cursor.timestamp), cursor.id, cursor.type);
    }
    params.push(input.limit + 1);
    const rows = this.sql.exec(
      `SELECT data FROM samples ${where} ORDER BY timestamp_ms, id, type LIMIT ?`,
      ...params
    );
    const all = rows.map(row => sample.parse(JSON.parse(String(row['data']))));
    const samples = all.slice(0, input.limit);
    const last = samples.at(-1);
    const nextCursor = all.length > input.limit && last
      ? Buffer.from(JSON.stringify({ timestamp: last.timestamp, id: last.id, type: last.type })).toString('base64url')
      : null;
    return { samples, nextCursor };
  }

  async changes(input: ChangesQuery) {
    const position = z.object({ revision: z.string().regex(/^\d+$/), id: z.uuid(), type: metric });
    const cursor = input.cursor
      ? position.parse(JSON.parse(Buffer.from(input.cursor, 'base64url').toString()))
      : undefined;
    const params: unknown[] = [];
    const clauses: string[] = [];
    if (cursor) {
      clauses.push('(revision, id, type) > (?, ?, ?)');
      params.push(Number(cursor.revision), cursor.id, cursor.type);
    }
    if (input.metrics.length) {
      clauses.push(`type IN (${placeholders(input.metrics.length)})`);
      params.push(...input.metrics);
    }
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    params.push(input.limit + 1);
    const rows = this.sql.exec(
      `SELECT revision, id, type, deleted, data FROM samples ${where} ORDER BY revision, id, type LIMIT ?`,
      ...params
    );
    const parsed = rows.map(row => position.extend({
      deleted: z.boolean(),
      data: sample.nullable()
    }).parse({
      revision: String(row['revision']),
      id: String(row['id']),
      type: String(row['type']),
      deleted: Number(row['deleted']) === 1,
      data: row['data'] !== null && row['data'] !== undefined ? JSON.parse(String(row['data'])) : null
    }));
    const page = parsed.slice(0, input.limit);
    const last = page.at(-1);
    return {
      samples: page.flatMap(row => row.deleted || !row.data ? [] : [row.data]),
      deletedSamples: page.filter(row => row.deleted).map(({ id, type }) => ({ id, type })),
      cursor: last
        ? Buffer.from(JSON.stringify({ revision: last.revision, id: last.id, type: last.type })).toString('base64url')
        : input.cursor ?? null,
      hasMore: parsed.length > input.limit,
      estimates: await this.estimates()
    };
  }

  async status(now = new Date()) {
    const latestBatch = this.sql.exec('SELECT received_at, sync_timestamp FROM batches ORDER BY received_at_ms DESC LIMIT 1')[0];
    const latestEnabled = this.sql.exec('SELECT enabled_metrics FROM batches WHERE enabled_metrics IS NOT NULL ORDER BY received_at_ms DESC LIMIT 1')[0];
    const sampleCount = Number(this.sql.exec('SELECT COUNT(*) AS c FROM samples WHERE deleted = 0')[0]?.['c'] ?? 0);
    const pendingDeliveries = Number(this.sql.exec('SELECT COUNT(*) AS c FROM deliveries WHERE completed = 0 AND attempts < 8')[0]?.['c'] ?? 0);
    const failedDeliveries = Number(this.sql.exec('SELECT COUNT(*) AS c FROM deliveries WHERE completed = 0 AND attempts >= 8')[0]?.['c'] ?? 0);

    const lastReceivedAt = latestBatch ? String(latestBatch['received_at']) : null;
    const lastDeviceSyncAt = latestBatch ? String(latestBatch['sync_timestamp']) : null;
    const enabledMetrics = latestEnabled?.['enabled_metrics']
      ? z.array(z.string()).parse(JSON.parse(String(latestEnabled['enabled_metrics'])))
      : null;

    return {
      lastReceivedAt,
      lastDeviceSyncAt,
      enabledMetrics,
      sampleCount,
      pendingDeliveries,
      failedDeliveries,
      estimates: await this.estimates(now),
      stale: !lastReceivedAt || now.getTime() - Date.parse(lastReceivedAt) > 90 * 60_000,
      freshnessNote: 'Upload freshness is not measurement freshness. Check each sample timestamp. Missing data does not prove HealthKit permission was granted or denied.'
    };
  }

  async subscribe(url: string, secret: string, types: string[], ttlMs: number, name: EventName = 'health.updated', owner: string | null = null) {
    const normalized = [...new Set(types)].sort();
    const id = subscriptionId(url, normalized, name, owner);
    const now = Date.now();
    const expiresMs = now + ttlMs;
    return this.sql.transaction(() => {
      // An expired subscription may still have retries awaiting daily cleanup. Never replay them.
      this.sql.exec('DELETE FROM deliveries WHERE target = ? AND NOT EXISTS (SELECT 1 FROM subscriptions WHERE id = ? AND expires_at_ms > ?)', id, id, now);
      const saved = this.sql.exec(
        'INSERT INTO subscriptions(id, url, secret, metrics, event_name, expires_at_ms, owner_client_id) VALUES (?, ?, ?, ?, ?, ?, ?) '
        + 'ON CONFLICT(id) DO UPDATE SET secret = excluded.secret, expires_at_ms = excluded.expires_at_ms '
        + 'WHERE subscriptions.owner_client_id IS excluded.owner_client_id RETURNING id',
        id, url, secret, JSON.stringify(normalized), name, expiresMs, owner
      );
      if (!saved.length) throw new Error('Subscription belongs to another client');
      return { id, refreshBefore: new Date(expiresMs).toISOString(), cursor: null, truncated: false };
    });
  }

  async unsubscribe(url: string, types: string[], name: EventName = 'health.updated', owner: string | null = null) {
    const id = subscriptionId(url, types, name, owner);
    return this.sql.transaction(() => {
      const removed = this.sql.exec('DELETE FROM subscriptions WHERE id = ? AND owner_client_id IS ? RETURNING id', id, owner);
      if (removed.length > 0) {
        this.sql.exec('DELETE FROM deliveries WHERE target = ?', id);
        return true;
      }
      return false;
    });
  }

  async claim(grokIntervalSeconds = 900, eventsEnabled = true) {
    return this.sql.transaction(() => {
      const nowMs = Date.now();
      const lease = randomUUID();
      const leaseUntilMs = nowMs + 120_000;
      const toClaim: Array<{ event_id: string; target: string }> = [];

      const gate = this.sql.exec('SELECT next_grok_at_ms FROM delivery_gate WHERE id = 1')[0];
      const nextGrokAtMs = Number(gate?.['next_grok_at_ms'] ?? 0);
      if (nextGrokAtMs <= nowMs) {
        const latestGrok = this.sql.exec(
          `SELECT d.event_id FROM deliveries d
           JOIN events e ON e.id = d.event_id
           WHERE d.target = 'grok' AND d.completed = 0 AND d.attempts < 8 AND d.next_attempt_ms <= ?
           ORDER BY e.sequence DESC LIMIT 1`,
          nowMs
        );
        if (latestGrok.length > 0) {
          this.sql.exec(
            'UPDATE delivery_gate SET next_grok_at_ms = ? WHERE id = 1',
            nowMs + grokIntervalSeconds * 1000
          );
          toClaim.push({ event_id: String(latestGrok[0]!['event_id']), target: 'grok' });
        }
      }

      if (eventsEnabled && toClaim.length < 20) {
        const remaining = 20 - toClaim.length;
        const subRows = this.sql.exec(
          `SELECT d.event_id, d.target FROM deliveries d
           JOIN subscriptions s ON s.id = d.target
           WHERE d.completed = 0 AND d.attempts < 8 AND d.next_attempt_ms <= ? AND s.expires_at_ms > ?
           ORDER BY d.next_attempt_ms ASC LIMIT ?`,
          nowMs,
          nowMs,
          remaining
        );
        for (const row of subRows) {
          toClaim.push({ event_id: String(row['event_id']), target: String(row['target']) });
        }
      }

      const claimed: Delivery[] = [];
      for (const candidate of toClaim) {
        const updated = this.sql.exec(
          `UPDATE deliveries SET lease = ?, next_attempt_ms = ?, attempts = attempts + 1
           WHERE event_id = ? AND target = ?
           RETURNING event_id, target, attempts, lease`,
          lease,
          leaseUntilMs,
          candidate.event_id,
          candidate.target
        );
        if (!updated.length) continue;
        const row = updated[0]!;
        const ev = this.sql.exec('SELECT id, created_at, data FROM events WHERE id = ?', candidate.event_id)[0]!;
        const sub = candidate.target === 'grok'
          ? undefined
          : this.sql.exec('SELECT url, secret, metrics, event_name FROM subscriptions WHERE id = ?', candidate.target)[0];
        const name = eventName.parse(sub?.['event_name'] ?? 'health.updated');
        const filter = sub ? z.array(z.string()).parse(JSON.parse(String(sub['metrics']))) : [];
        const stored = JSON.parse(String(ev['data']));
        const data = eventSchema.shape.data.parse(stored);
        if (name === 'wellness.updated') {
          data.metrics = [];
          data.sampleCount = data.deletionCount = 0;
        } else if (filter.length) {
          const matching = data.metrics.filter(type => filter.includes(type));
          if (matching.length !== data.metrics.length) {
            // Old mixed batches have no per-type counts. Suppress them instead of leaking totals.
            if (!stored.counts) {
              this.sql.exec('DELETE FROM deliveries WHERE event_id = ? AND target = ?', candidate.event_id, candidate.target);
              continue;
            }
            data.metrics = matching;
            data.sampleCount = matching.reduce((sum, type) => sum + stored.counts[type].samples, 0);
            data.deletionCount = matching.reduce((sum, type) => sum + stored.counts[type].deletions, 0);
          }
          delete data.estimatesUpdated;
        }
        claimed.push(deliverySchema.parse({
          event_id: String(row['event_id']),
          target: String(row['target']),
          attempts: Number(row['attempts']),
          lease: String(row['lease']),
          url: sub ? String(sub['url']) : null,
          secret: sub ? String(sub['secret']) : null,
          event: {
            eventId: name === 'wellness.updated' ? 'wellness_' + String(ev['id']) : String(ev['id']),
            name,
            timestamp: String(ev['created_at']),
            data,
            cursor: null
          }
        }));
      }
      return claimed;
    });
  }

  // Earlier callbacks can yield to owner actions after the batch was claimed.
  canDeliver(item: Delivery) {
    return this.sql.exec(
      `SELECT 1 FROM deliveries d LEFT JOIN subscriptions s ON s.id = d.target
       WHERE d.event_id = ? AND d.target = ? AND d.lease = ? AND d.completed = 0
       AND (d.target = 'grok' OR s.expires_at_ms > ?)`,
      item.event_id, item.target, item.lease, Date.now()
    ).length > 0;
  }

  async finish(item: Delivery, status: number) {
    this.sql.transaction(() => {
      const nowMs = Date.now();
      const terminal = status === 410 || status === 413;
      const success = status >= 200 && status < 300;
      const seconds = Math.min(3600, 15 * 2 ** (item.attempts - 1));
      const updated = this.sql.exec(
        `UPDATE deliveries SET
           completed = ?,
           last_status = ?,
           attempts = CASE WHEN ? THEN 8 ELSE attempts END,
           next_attempt_ms = ?,
           lease = NULL
         WHERE event_id = ? AND target = ? AND lease = ?
         RETURNING event_id`,
        success ? 1 : 0,
        status,
        terminal ? 1 : 0,
        nowMs + seconds * 1000,
        item.event_id,
        item.target,
        item.lease
      );
      if (!updated.length) return;
      if (item.target !== 'grok') {
        this.sql.exec(
          success ? 'UPDATE event_activity SET last_event_at_ms = ? WHERE id = 1' : 'UPDATE event_activity SET last_failure_at_ms = ? WHERE id = 1',
          nowMs
        );
      }
      if (item.target === 'grok') {
        if (success) {
          this.sql.exec(
            `UPDATE deliveries SET completed = 1
             WHERE target = 'grok' AND completed = 0
               AND event_id IN (
                 SELECT id FROM events WHERE sequence <= (SELECT sequence FROM events WHERE id = ?)
               )`,
            item.event_id
          );
        } else {
          const retryMs = nowMs + (terminal ? 0 : seconds) * 1000;
          this.sql.exec(
            'UPDATE delivery_gate SET next_grok_at_ms = MIN(next_grok_at_ms, ?) WHERE id = 1',
            retryMs
          );
        }
      }
    });
  }

  async cleanup() {
    this.sql.transaction(() => {
      const nowMs = Date.now();
      const cutoffMs = nowMs - 7 * 86_400_000;
      this.sql.exec('DELETE FROM deliveries WHERE event_id IN (SELECT id FROM events WHERE created_at_ms < ?)', cutoffMs);
      this.sql.exec('DELETE FROM events WHERE created_at_ms < ?', cutoffMs);
      this.sql.exec('DELETE FROM subscriptions WHERE expires_at_ms <= ?', nowMs);
      this.sql.exec("DELETE FROM deliveries WHERE target <> 'grok' AND NOT EXISTS (SELECT 1 FROM subscriptions WHERE id = target)");
      this.sql.exec('DELETE FROM oauth_codes WHERE expires_at_ms <= ?', nowMs);
      this.sql.exec('DELETE FROM oauth_tokens WHERE refresh_expires_at_ms <= ?', nowMs);
    });
  }

  registerOAuthClient(clientName: string, redirectUris: string[]) {
    const clientId = `pw_${randomUUID().replaceAll('-', '')}`;
    this.sql.exec(
      'INSERT INTO oauth_clients(client_id, client_name, redirect_uris, created_at_ms) VALUES (?, ?, ?, ?)',
      clientId,
      clientName,
      JSON.stringify(redirectUris),
      Date.now()
    );
    return { clientId, clientName, redirectUris };
  }

  getOAuthClient(clientId: string) {
    const row = this.sql.exec('SELECT client_id, client_name, redirect_uris FROM oauth_clients WHERE client_id = ?', clientId)[0];
    if (!row) return null;
    return {
      clientId: String(row['client_id']),
      clientName: String(row['client_name']),
      redirectUris: z.array(z.string()).parse(JSON.parse(String(row['redirect_uris'])))
    };
  }

  createOAuthCode(codeHash: string, clientId: string, redirectUri: string, codeChallenge: string, resource: string | null) {
    const expiresAtMs = Date.now() + 5 * 60_000;
    this.sql.exec(
      'INSERT INTO oauth_codes(code_hash, client_id, redirect_uri, code_challenge, resource, expires_at_ms) VALUES (?, ?, ?, ?, ?, ?)',
      codeHash,
      clientId,
      redirectUri,
      codeChallenge,
      resource,
      expiresAtMs
    );
  }

  consumeOAuthCode(codeHash: string) {
    return this.sql.transaction(() => {
      const row = this.sql.exec(
        'DELETE FROM oauth_codes WHERE code_hash = ? RETURNING client_id, redirect_uri, code_challenge, resource, expires_at_ms',
        codeHash
      )[0];
      if (!row) return null;
      const expiresAtMs = Number(row['expires_at_ms']);
      if (expiresAtMs <= Date.now()) return null;
      return {
        clientId: String(row['client_id']),
        redirectUri: String(row['redirect_uri']),
        codeChallenge: String(row['code_challenge']),
        resource: row['resource'] ? String(row['resource']) : null
      };
    });
  }

  storeOAuthTokens(accessHash: string, refreshHash: string, clientId: string, scope: string, accessTtlMs: number, refreshTtlMs: number) {
    const nowMs = Date.now();
    this.sql.exec(
      `INSERT INTO oauth_tokens(access_hash, refresh_hash, client_id, scope, access_expires_at_ms, refresh_expires_at_ms, created_at_ms)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
      accessHash,
      refreshHash,
      clientId,
      scope,
      nowMs + accessTtlMs,
      nowMs + refreshTtlMs,
      nowMs
    );
  }

  /** Returns the owning client of a live access token, or null. */
  oauthAccessClient(accessHash: string): string | null {
    const row = this.sql.exec(
      'SELECT client_id, access_expires_at_ms FROM oauth_tokens WHERE access_hash = ?',
      accessHash
    )[0];
    return row && Number(row['access_expires_at_ms']) > Date.now() ? String(row['client_id']) : null;
  }

  managementSummary(eventsEnabled: boolean, nowMs = Date.now()) {
    const clients = this.sql.exec(
      `SELECT c.client_id, c.client_name,
         (SELECT COUNT(*) FROM subscriptions s WHERE s.owner_client_id = c.client_id AND s.expires_at_ms > ?) AS subscriptions
       FROM oauth_clients c
       WHERE EXISTS (SELECT 1 FROM oauth_tokens t WHERE t.client_id = c.client_id
         AND (t.access_expires_at_ms > ? OR t.refresh_expires_at_ms > ?))
       ORDER BY c.created_at_ms, c.client_id`,
      nowMs, nowMs, nowMs
    ).map(row => ({ id: String(row['client_id']), name: String(row['client_name']), subscriptions: Number(row['subscriptions']) }));
    const subscriptions = Number(this.sql.exec('SELECT COUNT(*) AS c FROM subscriptions WHERE expires_at_ms > ?', nowMs)[0]?.['c'] ?? 0);
    const activity = this.sql.exec('SELECT last_event_at_ms, last_failure_at_ms FROM event_activity WHERE id = 1')[0];
    const time = (value: unknown) => value === null || value === undefined ? null : Number(value);
    return {
      clients,
      subscriptions,
      lastEventAt: time(activity?.['last_event_at_ms']),
      lastFailureAt: time(activity?.['last_failure_at_ms']),
      eventsEnabled
    };
  }

  /** Revokes a client's tokens, unused codes, owned subscriptions and their retries. False when the client is unknown. */
  revokeOAuthClient(clientId: string): boolean {
    return this.sql.transaction(() => {
      if (!this.sql.exec('SELECT 1 FROM oauth_clients WHERE client_id = ?', clientId).length) return false;
      this.sql.exec('DELETE FROM oauth_tokens WHERE client_id = ?', clientId);
      this.sql.exec('DELETE FROM oauth_codes WHERE client_id = ?', clientId);
      this.sql.exec('DELETE FROM deliveries WHERE target IN (SELECT id FROM subscriptions WHERE owner_client_id = ?)', clientId);
      this.sql.exec('DELETE FROM subscriptions WHERE owner_client_id = ?', clientId);
      return true;
    });
  }

  /** Removes every event subscription, owned or not, and every subscription retry. Grok deliveries are kept. */
  clearSubscriptions() {
    this.sql.transaction(() => {
      this.sql.exec("DELETE FROM deliveries WHERE target <> 'grok'");
      this.sql.exec('DELETE FROM subscriptions');
    });
  }

  /**
   * Deletes uploaded samples, tombstones, batches (scores, sync status, idempotency receipts), change events and
   * every pending delivery. OAuth, context notes and subscriptions stay. AUTOINCREMENT keeps later revisions above
   * any cursor a client already holds.
   */
  eraseHistory() {
    this.sql.transaction(() => {
      this.sql.exec('DELETE FROM deliveries');
      this.sql.exec('DELETE FROM events');
      this.sql.exec('DELETE FROM samples');
      this.sql.exec('DELETE FROM batches');
      this.sql.exec('UPDATE delivery_gate SET next_grok_at_ms = 0 WHERE id = 1');
    });
  }

  rotateOAuthRefreshToken(oldRefreshHash: string, clientId: string, newAccessHash: string, newRefreshHash: string, accessTtlMs: number, refreshTtlMs: number): { scope: string } | null {
    return this.sql.transaction(() => {
      const row = this.sql.exec(
        'DELETE FROM oauth_tokens WHERE refresh_hash = ? AND client_id = ? RETURNING scope, refresh_expires_at_ms',
        oldRefreshHash,
        clientId
      )[0];
      if (!row || Number(row['refresh_expires_at_ms']) <= Date.now()) return null;
      const scope = String(row['scope']);
      const nowMs = Date.now();
      this.sql.exec(
        `INSERT INTO oauth_tokens(access_hash, refresh_hash, client_id, scope, access_expires_at_ms, refresh_expires_at_ms, created_at_ms)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
        newAccessHash,
        newRefreshHash,
        clientId,
        scope,
        nowMs + accessTtlMs,
        nowMs + refreshTtlMs,
        nowMs
      );
      return { scope };
    });
  }

  nextWakeupMs(eventsEnabled = true, nowMs = Date.now()): number | null {
    const candidates: number[] = [];

    const gateRow = this.sql.exec('SELECT next_grok_at_ms FROM delivery_gate WHERE id = 1')[0];
    const gateMs = Number(gateRow?.['next_grok_at_ms'] ?? 0);
    const grokRow = this.sql.exec(
      "SELECT MIN(next_attempt_ms) AS next_ms FROM deliveries WHERE target = 'grok' AND completed = 0 AND attempts < 8"
    )[0];
    if (grokRow?.['next_ms'] !== null && grokRow?.['next_ms'] !== undefined) {
      candidates.push(Math.max(Number(grokRow['next_ms']), gateMs));
    }

    if (eventsEnabled) {
      const subRow = this.sql.exec(
        `SELECT MIN(d.next_attempt_ms) AS next_ms FROM deliveries d
         JOIN subscriptions s ON s.id = d.target
         WHERE d.completed = 0 AND d.attempts < 8 AND s.expires_at_ms > ?`,
        nowMs
      )[0];
      if (subRow?.['next_ms'] !== null && subRow?.['next_ms'] !== undefined) {
        candidates.push(Number(subRow['next_ms']));
      }
    }

    const hasCleanupWork = Number(this.sql.exec('SELECT COUNT(*) AS c FROM events')[0]?.['c'] ?? 0) > 0
      || Number(this.sql.exec('SELECT COUNT(*) AS c FROM subscriptions')[0]?.['c'] ?? 0) > 0;
    if (hasCleanupWork) {
      candidates.push(nowMs + 24 * 3_600_000);
    }

    if (!candidates.length) return null;
    return Math.max(nowMs + 1000, Math.min(...candidates));
  }

  async dailySummary(input: DailySummaryQuery) {
    let timeZone = input.timezone;
    if (!timeZone) {
      const tzRow = this.sql.exec('SELECT timezone FROM batches ORDER BY received_at_ms DESC LIMIT 1')[0];
      timeZone = tzRow ? String(tzRow['timezone']) : 'UTC';
    }
    const dayFormatter = new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' });
    const toDay = (iso: string) => dayFormatter.format(new Date(iso));

    const sampleRows = this.sql.exec(
      'SELECT data FROM samples WHERE deleted = 0 AND timestamp_ms BETWEEN ? AND ? ORDER BY timestamp_ms, id',
      Date.parse(input.from),
      Date.parse(input.to)
    );
    const allSamples = sampleRows.map(row => sample.parse(JSON.parse(String(row['data']))));

    const byMetric = new Map<string, Array<z.infer<typeof sample>>>();
    for (const item of allSamples) {
      const list = byMetric.get(item.type) ?? [];
      list.push(item);
      byMetric.set(item.type, list);
    }
    const sourcesByMetric: Record<string, string> = {};
    const deduped: Array<z.infer<typeof sample>> = [];
    for (const [type, items] of byMetric.entries()) {
      const bySource = new Map<string, Array<z.infer<typeof sample>>>();
      for (const item of items) {
        const src = item.metadata?.sourceBundleIdentifier ?? 'unknown';
        const list = bySource.get(src) ?? [];
        list.push(item);
        bySource.set(src, list);
      }
      let bestSource = 'unknown';
      let bestDays = -1;
      for (const src of [...bySource.keys()].sort()) {
        const days = new Set((bySource.get(src) ?? []).map(item => toDay(item.endTimestamp ?? item.timestamp))).size;
        if (days >= bestDays) {
          bestDays = days;
          bestSource = src;
        }
      }
      sourcesByMetric[type] = bestSource;
      deduped.push(...(bySource.get(bestSource) ?? []));
    }

    const notes = await this.getNotes({ from: input.from, to: input.to, tags: [], limit: 200 });

    type DayAccumulator = {
      sleepIntervals: Array<{ start: number; end: number }>;
      hr: number[];
      restingHr: number[];
      hrvRmssd: number[];
      hrvSdnn: number[];
      hrr: number[];
      wristTemp: number[];
      respRate: number[];
      spo2: number[];
      breathingDisturbances: number;
      steps: number;
      activeEnergy: number;
      exerciseMinutes: number;
      workoutCount: number;
      workoutMinutes: number;
      daylightMinutes: number;
      vo2Max: number[];
      workoutEffort: number[];
      notes: Array<z.infer<typeof contextNoteRow>>;
    };
    const daysMap = new Map<string, DayAccumulator>();
    const ensureDay = (day: string): DayAccumulator => {
      let entry = daysMap.get(day);
      if (!entry) {
        entry = {
          sleepIntervals: [], hr: [], restingHr: [], hrvRmssd: [], hrvSdnn: [], hrr: [],
          wristTemp: [], respRate: [], spo2: [], breathingDisturbances: 0,
          steps: 0, activeEnergy: 0, exerciseMinutes: 0, workoutCount: 0, workoutMinutes: 0,
          daylightMinutes: 0, vo2Max: [], workoutEffort: [], notes: []
        };
        daysMap.set(day, entry);
      }
      return entry;
    };

    for (const item of deduped) {
      const value = item.value;
      if (value === null || value === undefined || !Number.isFinite(value)) continue;
      const dayKey = toDay(item.type === 'Sleep Analysis' ? (item.endTimestamp ?? item.timestamp) : item.timestamp);
      const day = ensureDay(dayKey);
      switch (item.type) {
        case 'Sleep Analysis':
          if ([1, 3, 4, 5].includes(value) && item.endTimestamp) {
            day.sleepIntervals.push({ start: Date.parse(item.timestamp), end: Date.parse(item.endTimestamp) });
          }
          break;
        case 'Heart Rate': day.hr.push(value); break;
        case 'Resting Heart Rate': day.restingHr.push(value); break;
        case 'HRV (RMSSD)': day.hrvRmssd.push(value); break;
        case 'Heart Rate Variability': day.hrvSdnn.push(value); break;
        case 'Heart Rate Recovery': day.hrr.push(value); break;
        case 'Sleeping Wrist Temperature': day.wristTemp.push(value); break;
        case 'Respiratory Rate': day.respRate.push(value); break;
        case 'Blood Oxygen': day.spo2.push(value <= 1 ? value * 100 : value); break;
        case 'Breathing Disturbances': day.breathingDisturbances += value; break;
        case 'Steps': day.steps += value; break;
        case 'Active Energy': day.activeEnergy += value; break;
        case 'Exercise Minutes': day.exerciseMinutes += value; break;
        case 'Workouts':
          day.workoutCount += 1;
          day.workoutMinutes += value;
          break;
        case 'Time in Daylight': day.daylightMinutes += value; break;
        case 'VO2 Max': day.vo2Max.push(value); break;
        case 'Workout Effort':
        case 'Estimated Workout Effort':
          day.workoutEffort.push(value);
          break;
        default: break;
      }
    }

    for (const note of notes) {
      ensureDay(toDay(note.timestamp)).notes.push(note);
    }

    const days = [...daysMap.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([date, acc]) => {
        const sleep = unionSleepHours(acc.sleepIntervals);
        return {
          date,
          sleep: acc.sleepIntervals.length ? { hours: sleep.hours, onsetAt: sleep.onsetAt, wakeAt: sleep.wakeAt } : null,
          heart: {
            medianBpm: median(acc.hr),
            minBpm: acc.hr.length ? round1(Math.min(...acc.hr)) : null,
            maxBpm: acc.hr.length ? round1(Math.max(...acc.hr)) : null,
            restingBpm: median(acc.restingHr),
            hrvRmssdMs: median(acc.hrvRmssd),
            hrvSdnnMs: median(acc.hrvSdnn),
            hrr1MinBpm: median(acc.hrr)
          },
          vitals: {
            wristTempC: median(acc.wristTemp),
            respiratoryRate: median(acc.respRate),
            bloodOxygenPct: median(acc.spo2),
            breathingDisturbances: acc.breathingDisturbances > 0 ? round1(acc.breathingDisturbances) : null
          },
          activity: {
            steps: Math.round(acc.steps),
            activeEnergyKcal: Math.round(acc.activeEnergy),
            exerciseMinutes: round1(acc.exerciseMinutes),
            workoutCount: acc.workoutCount,
            workoutMinutes: round1(acc.workoutMinutes),
            daylightMinutes: round1(acc.daylightMinutes),
            vo2Max: median(acc.vo2Max),
            workoutEffort: median(acc.workoutEffort)
          },
          notes: acc.notes
        };
      });

    return {
      timezone: timeZone,
      days,
      sourcesByMetric,
      note: 'Single-source provenance deduplication applied per metric to prevent double-counting overlapping HealthKit sources.'
    };
  }

  async wellnessTrends(input: WellnessTrendsQuery) {
    const cutoffMs = Date.now() - input.days * 86_400_000;
    const rows = this.sql.exec(
      `SELECT timezone, estimates FROM batches
       WHERE estimates IS NOT NULL AND calculated_at_ms >= ?
       ORDER BY calculated_at_ms ASC, received_at_ms ASC`,
      cutoffMs
    );
    const parsed = rows.map(row => ({
      timezone: String(row['timezone']),
      estimates: estimates.parse(JSON.parse(String(row['estimates'])))
    }));
    const timeZone = parsed.at(-1)?.timezone ?? 'UTC';
    let dayFormatter: Intl.DateTimeFormat;
    try {
      dayFormatter = new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' });
    } catch {
      dayFormatter = new Intl.DateTimeFormat('en-CA', { timeZone: 'UTC', year: 'numeric', month: '2-digit', day: '2-digit' });
    }

    const dailyMap = new Map<string, z.infer<typeof estimates>>();
    for (const item of parsed) {
      const day = dayFormatter.format(new Date(item.estimates.calculatedAt));
      dailyMap.set(day, item.estimates);
    }

    const daily = [...dailyMap.entries()].map(([date, snap]) => ({
      date,
      algorithm: snap.algorithm,
      calculatedAt: snap.calculatedAt,
      state: snap.state,
      stress: snap.stress?.value ?? null,
      energy: snap.energy?.value ?? null,
      readiness: snap.readiness?.score ?? null,
      readinessStatus: snap.readiness?.status ?? null,
      hrv7dRollingMs: snap.readiness?.hrv7dRollingMs ?? null,
      hrvBaselineMs: snap.readiness?.hrvBaselineMs ?? null,
      sleepRegularity: snap.sleepRegularity ?? null,
      sleepingHeartRate: snap.sleepingHeartRate ?? null,
      trainingLoadRatio: snap.trainingLoad?.ratio ?? null,
      todayTrimp: snap.trainingLoad?.todayTrimp ?? null,
      vitalsStatus: snap.vitals?.status ?? null,
      vitalOutliers: snap.vitals?.outliers ?? [],
      autonomicBalance: snap.autonomicBalance ?? null
    }));

    const avg = (nums: number[]) => nums.length ? round1(nums.reduce((a, b) => a + b, 0) / nums.length) : null;
    // Preserve history across upgrades, but never average different scoring models.
    const algorithm = daily.at(-1)?.algorithm ?? null;
    const comparable = daily.filter(day => day.algorithm === algorithm);
    const summary = {
      daysWithSnapshots: daily.length,
      algorithm,
      daysInAverages: comparable.length,
      avgStress: avg(comparable.map(d => d.stress).filter((v): v is number => v !== null)),
      avgEnergy: avg(comparable.map(d => d.energy).filter((v): v is number => v !== null)),
      avgReadiness: avg(comparable.map(d => d.readiness).filter((v): v is number => v !== null)),
      avgSleepRegularity: avg(comparable.map(d => d.sleepRegularity).filter((v): v is number => v !== null)),
      avgSleepingHeartRate: avg(comparable.map(d => d.sleepingHeartRate).filter((v): v is number => v !== null)),
      elevatedVitalsDays: comparable.filter(d => d.vitalsStatus === 'elevated').length
    };

    return {
      timezone: timeZone,
      days: daily,
      summary,
      latest: await this.estimates()
    };
  }

  async logNote(input: LogHealthNoteInput) {
    const id = randomUUID();
    const ts = input.timestamp ?? new Date().toISOString();
    const tsMs = Date.parse(ts);
    const normalizedTags = [...new Set(input.tags.map(t => t.toLowerCase()))].sort();
    this.sql.exec(
      'INSERT INTO context_notes(id, timestamp_ms, timestamp, tags, note, created_at_ms) VALUES (?, ?, ?, ?, ?, ?)',
      id,
      tsMs,
      ts,
      JSON.stringify(normalizedTags),
      input.note,
      Date.now()
    );
    return contextNoteRow.parse({ id, timestamp: ts, tags: normalizedTags, note: input.note });
  }

  async getNotes(input: HealthNotesQuery) {
    const clauses: string[] = [];
    const params: unknown[] = [];
    if (input.from) {
      clauses.push('timestamp_ms >= ?');
      params.push(Date.parse(input.from));
    }
    if (input.to) {
      clauses.push('timestamp_ms <= ?');
      params.push(Date.parse(input.to));
    }
    const normalizedTags = [...new Set(input.tags.map(t => t.toLowerCase()))];
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    const rows = this.sql.exec(
      `SELECT id, timestamp, tags, note FROM context_notes ${where} ORDER BY timestamp_ms DESC, id DESC`,
      ...params
    );
    const parsed = rows.map(row => contextNoteRow.parse({
      id: String(row['id']),
      timestamp: String(row['timestamp']),
      tags: JSON.parse(String(row['tags'])),
      note: String(row['note'])
    }));
    const filtered = normalizedTags.length
      ? parsed.filter(item => item.tags.some(tag => normalizedTags.includes(tag)))
      : parsed;
    return filtered.slice(0, input.limit);
  }
}
