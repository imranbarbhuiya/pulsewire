import { createHash, randomUUID } from 'node:crypto';
import { z } from 'zod';
import { AccessStore } from './access.js';
import { dayMs, summaryMetrics, type Grant, type Selection } from './permissions.js';
import {
  estimates, sample, metric, metrics, timestamp, eventName, type EventName,
  type ChangesQuery, type DailySummaryQuery, type HealthNotesQuery,
  type HistoryQuery, type LogHealthNoteInput, type Payload, type WellnessTrendsQuery
} from './contracts.js';

export interface SqlDriver {
  exec(sql: string, ...params: unknown[]): Record<string, unknown>[];
  transaction<T>(fn: () => T): T;
}

// Independent approvals may have identical clients, endpoints and filters.
export function subscriptionId(url: string, types: string[], name: EventName, owner: string) {
  const identity = ['personal', url, name, [...new Set(types)].sort()];
  return createHash('sha256').update(JSON.stringify([...identity, owner])).digest('hex');
}

// Keep retries stable without exposing the ingest id across restricted subscriptions.
function localBatchId(target: string, batch: string) {
  const hex = createHash('sha256').update(target).update(batch).digest('hex');
  return [hex.slice(0, 8), hex.slice(8, 12), '8' + hex.slice(13, 16), '8' + hex.slice(17, 20), hex.slice(20, 32)].join('-');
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
  note: z.string(),
  author: z.string().optional()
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
  // Empty until the first status read counts the samples. Uploads keep it current from then on.
  `CREATE TABLE IF NOT EXISTS sample_total (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    live INTEGER NOT NULL
  )`,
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

type SleepInterval = { start: number; end: number; stage: number };

function unionDuration(intervals: Array<{ start: number; end: number }>): number {
  const valid = intervals.filter(item => item.end > item.start).sort((a, b) => a.start - b.start);
  if (!valid.length) return 0;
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
  return totalMs;
}

function unionSleepHours(intervals: SleepInterval[]): {
  hours: number;
  onsetAt: string | null;
  wakeAt: string | null;
  coreMinutes: number;
  deepMinutes: number;
  remMinutes: number;
  awakeMinutes: number;
} {
  const valid = intervals.filter(item => item.end > item.start).sort((a, b) => a.start - b.start);
  if (!valid.length) {
    return { hours: 0, onsetAt: null, wakeAt: null, coreMinutes: 0, deepMinutes: 0, remMinutes: 0, awakeMinutes: 0 };
  }
  // HealthKit can contain overlapping stage records. Partition the timeline so
  // each instant is counted once, preferring the most specific stage.
  const priority: Record<number, number> = { 4: 5, 5: 4, 3: 3, 2: 2, 1: 1 };
  const boundaries = [...new Set(valid.flatMap(item => [item.start, item.end]))].sort((a, b) => a - b);
  const assigned: SleepInterval[] = [];
  for (let index = 0; index + 1 < boundaries.length; index += 1) {
    const start = boundaries[index]!;
    const end = boundaries[index + 1]!;
    const covering = valid.filter(item => item.start <= start && item.end >= end);
    const stage = covering.sort((a, b) => (priority[b.stage] ?? 0) - (priority[a.stage] ?? 0))[0]?.stage;
    if (stage !== undefined && end > start) assigned.push({ start, end, stage });
  }
  const asleep = assigned.filter(item => item.stage !== 2);
  const stageMinutes = (stage: number) => round1(unionDuration(assigned.filter(item => item.stage === stage)) / 60_000);
  return {
    hours: Math.round((unionDuration(asleep) / 3_600_000) * 100) / 100,
    onsetAt: asleep.length ? new Date(asleep[0]!.start).toISOString() : null,
    wakeAt: asleep.length ? new Date(asleep.reduce((max, item) => Math.max(max, item.end), asleep[0]!.end)).toISOString() : null,
    coreMinutes: stageMinutes(3),
    deepMinutes: stageMinutes(4),
    remMinutes: stageMinutes(5),
    awakeMinutes: stageMinutes(2)
  };
}

function placeholders(count: number): string {
  return Array.from({ length: count }, () => '?').join(', ');
}

// Old rows predate end_ms. Unknown intervals do not qualify for bounded reads.
const sampleEnd = `COALESCE(end_ms, CASE WHEN json_extract(data, '$.endTimestamp') IS NULL THEN timestamp_ms
  ELSE ROUND((julianday(json_extract(data, '$.endTimestamp')) - 2440587.5) * 86400000) END)`;
export type Window = { start: number; end: number };

export class Store {
  readonly access: AccessStore;

  constructor(readonly sql: SqlDriver) {
    this.access = new AccessStore(sql);
    this.init();
  }

  init() {
    // Runs on every cold start, and each lookup by name would scan the whole catalog.
    const existing = new Set(this.sql.exec('SELECT name FROM sqlite_master').map(row => String(row['name'])));
    for (const statement of SCHEMA_STATEMENTS) {
      const object = statement.match(/CREATE\s+(?:UNIQUE\s+)?(?:TABLE|INDEX)\s+IF\s+NOT\s+EXISTS\s+([A-Za-z0-9_]+)/i)?.[1];
      if (object && existing.has(object)) continue;
      this.sql.exec(statement);
    }
    const columns = this.sql.exec('PRAGMA table_info(subscriptions)').map(row => row['name']);
    if (!columns.includes('event_name')) {
      this.sql.exec("ALTER TABLE subscriptions ADD COLUMN event_name TEXT NOT NULL DEFAULT 'health.updated'");
    }
    // Keep client ownership for backwards-compatible client-wide revocation.
    if (!columns.includes('owner_client_id')) {
      this.sql.exec('ALTER TABLE subscriptions ADD COLUMN owner_client_id TEXT');
    }
    this.sql.exec('CREATE INDEX IF NOT EXISTS subscriptions_owner ON subscriptions (owner_client_id)');
    if (!this.sql.exec('PRAGMA table_info(samples)').some(row => row.name === 'end_ms')) {
      this.sql.exec('ALTER TABLE samples ADD COLUMN end_ms INTEGER');
    }
    if (!this.sql.exec('PRAGMA table_info(context_notes)').some(row => row.name === 'author')) {
      this.sql.exec('ALTER TABLE context_notes ADD COLUMN author TEXT');
    }
    this.access.init(existing);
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

      const isDeleted = (type: string, sampleId: string) => {
        const row = this.sql.exec('SELECT deleted FROM samples WHERE type = ? AND id = ?', type, sampleId)[0];
        return row && Number(row['deleted']) === 1;
      };
      let liveChange = 0;
      const seenSamples = new Set<string>();
      for (const item of body.samples) {
        if (!item.id) throw new Error('Health samples require IDs');
        const key = `${item.type}:${item.id}`;
        if (seenSamples.has(key)) throw new Error('Duplicate sample in batch');
        seenSamples.add(key);
        if (isDeleted(item.type, item.id) === undefined) liveChange += 1;
        this.sql.exec(
          `INSERT INTO samples(type, id, timestamp_ms, data, deleted, revision, end_ms)
           VALUES (?, ?, ?, ?, 0, ?, ?)
           ON CONFLICT(type, id) DO UPDATE SET
             timestamp_ms = excluded.timestamp_ms,
             end_ms = excluded.end_ms,
             data = excluded.data,
             revision = excluded.revision
           WHERE samples.deleted = 0`,
          item.type,
          item.id,
          Date.parse(item.timestamp),
          JSON.stringify(item),
          newRevision,
          Date.parse(item.endTimestamp ?? item.timestamp)
        );
      }

      const seenDeletions = new Set<string>();
      for (const item of body.deletedSamples) {
        const key = `${item.type}:${item.id}`;
        if (seenDeletions.has(key)) throw new Error('Duplicate deletion in batch');
        seenDeletions.add(key);
        if (isDeleted(item.type, item.id) === false) liveChange -= 1;
        this.sql.exec(
          `INSERT INTO samples(type, id, timestamp_ms, data, deleted, revision)
           VALUES (?, ?, NULL, NULL, 1, ?)
           ON CONFLICT(type, id) DO UPDATE SET
             deleted = 1,
             data = NULL,
             end_ms = ${sampleEnd},
             revision = excluded.revision`,
          item.type,
          item.id,
          newRevision
        );
      }

      if (liveChange !== 0) this.sql.exec('UPDATE sample_total SET live = live + ? WHERE id = 1', liveChange);

      if (newRevision > 0) {
        if (grokEnabled) {
          this.sql.exec(
            "INSERT INTO deliveries(event_id, target, next_attempt_ms) VALUES (?, 'grok', ?)",
            id,
            nowMs
          );
        }
        const subs = eventsEnabled ? this.sql.exec(
          'SELECT id, metrics, event_name, url, grant_id, owner_client_id FROM subscriptions WHERE expires_at_ms > ?',
          nowMs
        ) : [];
        for (const sub of subs) {
          const subMetrics = z.array(z.string()).parse(JSON.parse(String(sub['metrics'])));
          const matches = sub['event_name'] === 'wellness.updated' ? body.estimates !== undefined
            : subMetrics.length === 0 || subMetrics.some(type => changedSet.has(type));
          if (matches && this.visibleEvent(sub, newRevision, nowMs)) {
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

  async latest(types: string[], window?: Window) {
    // One index lookup per type. A window function over all types reads every stored sample.
    return [...(types.length ? types : metrics)].sort().flatMap(type => {
      const row = this.sql.exec(
        `SELECT data FROM samples WHERE deleted = 0 AND type = ?
         ${window ? `AND timestamp_ms >= ? AND ${sampleEnd} <= ?` : ''}
         ORDER BY timestamp_ms DESC, id DESC LIMIT 1`,
        type, ...(window ? [window.start, window.end] : [])
      )[0];
      return row ? [sample.parse(JSON.parse(String(row['data'])))] : [];
    });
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

  async history(input: HistoryQuery, window?: Window) {
    const cursor = input.cursor
      ? z.object({ timestamp, id: z.uuid(), type: z.string() })
        .parse(JSON.parse(Buffer.from(input.cursor, 'base64url').toString()))
      : undefined;
    const params: unknown[] = [Date.parse(input.from), Date.parse(input.to)];
    let where = 'WHERE deleted = 0 AND timestamp_ms BETWEEN ? AND ?';
    if (window) {
      where += ` AND timestamp_ms >= ? AND ${sampleEnd} <= ?`;
      params.push(window.start, window.end);
    }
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

  /**
   * Type filter for reads in revision order. Common types walk the revision index (the unary plus keeps SQLite off
   * the type index), or every call would read and sort all their samples. Rare types are cheaper to read and sort.
   */
  private typeFilter(types: string[]) {
    const list = placeholders(types.length);
    const rare = this.sql.exec(`SELECT 1 FROM samples WHERE type IN (${list}) LIMIT 500`, ...types).length < 500;
    return `${rare ? '' : '+'}type IN (${list})`;
  }

  async changes(input: Omit<ChangesQuery, 'headOnly'> & { headOnly?: boolean }, window?: Window) {
    const position = z.object({ revision: z.string().regex(/^\d+$/), id: z.uuid(), type: metric });
    if (input.headOnly) {
      const clauses: string[] = [];
      const params: unknown[] = [];
      if (window) {
        clauses.push(`timestamp_ms >= ? AND ${sampleEnd} <= ?`);
        params.push(window.start, window.end);
      }
      if (input.metrics.length) {
        clauses.push(this.typeFilter(input.metrics));
        params.push(...input.metrics);
      }
      const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
      const row = this.sql.exec(
        `SELECT revision, id, type FROM samples ${where} ORDER BY revision DESC, id DESC, type DESC LIMIT 1`,
        ...params
      )[0];
      // If no permitted row exists, use the current event head with a valid
      // sentinel tuple. Future uploads always receive a higher revision.
      const revision = row ? String(row['revision']) : String(this.sql.exec('SELECT COALESCE(MAX(sequence), 0) AS revision FROM events')[0]?.['revision'] ?? 0);
      const id = row ? String(row['id']) : '00000000-0000-0000-0000-000000000000';
      const type = row ? String(row['type']) : 'Sleep Analysis';
      const cursor = position.parse({ revision, id, type });
      return {
        samples: [], deletedSamples: [],
        cursor: Buffer.from(JSON.stringify(cursor)).toString('base64url'),
        hasMore: false,
        estimates: window ? undefined : await this.estimates()
      };
    }
    const cursor = input.cursor
      ? position.parse(JSON.parse(Buffer.from(input.cursor, 'base64url').toString()))
      : undefined;
    const params: unknown[] = [];
    const clauses: string[] = [];
    if (window) {
      clauses.push(`timestamp_ms >= ? AND ${sampleEnd} <= ?`);
      params.push(window.start, window.end);
    }
    if (cursor) {
      clauses.push('(revision, id, type) > (?, ?, ?)');
      params.push(Number(cursor.revision), cursor.id, cursor.type);
    }
    if (input.metrics.length) {
      clauses.push(this.typeFilter(input.metrics));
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
      estimates: window ? undefined : await this.estimates()
    };
  }

  private sampleCount() {
    const stored = this.sql.exec('SELECT live FROM sample_total WHERE id = 1')[0]
      ?? this.sql.exec('INSERT INTO sample_total(id, live) SELECT 1, COUNT(*) FROM samples WHERE deleted = 0 RETURNING live')[0];
    return Number(stored?.['live'] ?? 0);
  }

  async status(now = new Date()) {
    const latestBatch = this.sql.exec('SELECT received_at, sync_timestamp FROM batches ORDER BY received_at_ms DESC LIMIT 1')[0];
    const latestEnabled = this.sql.exec('SELECT enabled_metrics FROM batches WHERE enabled_metrics IS NOT NULL ORDER BY received_at_ms DESC LIMIT 1')[0];
    const sampleCount = this.sampleCount();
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

  private visibleEvent(sub: Record<string, unknown>, revision: number, now: number) {
    const grant = this.access.find(String(sub.grant_id));
    if (!grant || grant.clientId !== sub.owner_client_id || grant.once) return null;
    const p = grant.permissions;
    if (p.mode === 'full') return { full: true } as const;
    if (!p.eventOrigin || p.eventOrigin !== new URL(String(sub.url)).origin) return null;
    if (sub.event_name === 'wellness.updated') {
      if (!p.wellnessEvents) return null;
      const recent = this.sql.exec(`SELECT 1 FROM batches b JOIN events e ON b.id = e.id
        WHERE e.sequence = ? AND b.calculated_at_ms BETWEEN ? AND ?`, revision, grant.createdAt, now);
      return recent.length ? { full: false, metrics: [], sampleCount: 0, deletionCount: 0, estimatesUpdated: true } as const : null;
    }
    const types = z.array(metric).parse(JSON.parse(String(sub.metrics)));
    if (!types.length || !types.every(t => p.eventMetrics.includes(t))) return null;
    // Only count selected changes measured since approval. Recheck the current revision on
    // retries so a superseded, erased or out-of-window record cannot wake the assistant.
    const counts = this.sql.exec(`SELECT type, SUM(1-deleted) AS added, SUM(deleted) AS removed FROM samples
      WHERE revision = ? AND timestamp_ms >= ? AND ${sampleEnd} <= ?
        AND type IN (${placeholders(types.length)}) GROUP BY type ORDER BY type`, revision, grant.createdAt, now, ...types);
    if (!counts.length) return null;
    return { full: false, metrics: counts.map(row => String(row.type)),
      sampleCount: counts.reduce((sum, row) => sum + Number(row.added), 0),
      deletionCount: counts.reduce((sum, row) => sum + Number(row.removed), 0) } as const;
  }

  async subscribe(url: string, secret: string, types: string[], ttlMs: number, name: EventName, grant: Grant) {
    const normalized = [...new Set(types)].sort();
    const id = subscriptionId(url, normalized, name, grant.id);
    const active = this.access.find(grant.id);
    if (!active || active.version !== grant.version || active.once || active.clientId !== grant.clientId) {
      throw new Error('Approval expired');
    }
    const p = active.permissions;
    if (p.mode === 'custom' && (p.eventOrigin !== new URL(url).origin ||
        (name === 'wellness.updated' ? !p.wellnessEvents : !types.length || !types.every(t => p.eventMetrics.some(v => v === t))))) {
      throw new Error('Event outside grant');
    }
    const now = Date.now();
    const expiresMs = Math.min(now + ttlMs, active.expiresAt);
    return this.sql.transaction(() => {
      // An expired subscription may still have retries awaiting daily cleanup. Never replay them.
      this.sql.exec('DELETE FROM deliveries WHERE target = ? AND NOT EXISTS (SELECT 1 FROM subscriptions WHERE id = ? AND expires_at_ms > ?)', id, id, now);
      const saved = this.sql.exec(
        'INSERT INTO subscriptions(id, url, secret, metrics, event_name, expires_at_ms, owner_client_id, grant_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?) '
        + 'ON CONFLICT(id) DO UPDATE SET secret = excluded.secret, expires_at_ms = excluded.expires_at_ms '
        + 'WHERE subscriptions.owner_client_id = excluded.owner_client_id AND subscriptions.grant_id = excluded.grant_id RETURNING id',
        id, url, secret, JSON.stringify(normalized), name, expiresMs, grant.clientId, grant.id
      );
      if (!saved.length) throw new Error('Subscription belongs to another client');
      return { id, refreshBefore: new Date(expiresMs).toISOString(), cursor: null, truncated: false };
    });
  }

  async unsubscribe(url: string, types: string[], name: EventName, grant: Grant) {
    const id = subscriptionId(url, types, name, grant.id);
    return this.sql.transaction(() => {
      const removed = this.sql.exec('DELETE FROM subscriptions WHERE id = ? AND grant_id = ? AND owner_client_id = ? RETURNING id',
        id, grant.id, grant.clientId);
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
        const ev = this.sql.exec('SELECT id, created_at, data, sequence FROM events WHERE id = ?', candidate.event_id)[0]!;
        const sub = candidate.target === 'grok'
          ? undefined
          : this.sql.exec('SELECT url, secret, metrics, event_name, grant_id, owner_client_id FROM subscriptions WHERE id = ?', candidate.target)[0];
        const name = eventName.parse(sub?.['event_name'] ?? 'health.updated');
        const filter = sub ? z.array(z.string()).parse(JSON.parse(String(sub['metrics']))) : [];
        const stored = JSON.parse(String(ev['data']));
        const data = eventSchema.shape.data.parse(stored);
        const visible = sub ? this.visibleEvent(sub, Number(ev.sequence), nowMs) : null;
        if (candidate.target !== 'grok' && !visible) {
          this.sql.exec('DELETE FROM deliveries WHERE event_id = ? AND target = ?', candidate.event_id, candidate.target);
          continue;
        }
        if (visible) {
          // Every subscriber gets a stable, subscriber-specific event ID. This keeps
          // two callbacks from correlating the ingest batch that produced an event.
          data.batchId = localBatchId(candidate.target, data.batchId);
        }
        if (visible && !visible.full) {
          data.metrics = [...visible.metrics];
          data.sampleCount = visible.sampleCount;
          data.deletionCount = visible.deletionCount;
          if (name === 'health.updated') delete data.estimatesUpdated;
        } else if (name === 'wellness.updated') {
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
            eventId: name === 'wellness.updated' ? 'wellness_' + data.batchId : data.batchId,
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
    const now = Date.now();
    const row = this.sql.exec(
      `SELECT s.url, s.metrics, s.grant_id, s.owner_client_id, s.event_name, e.sequence FROM deliveries d
       JOIN events e ON e.id = d.event_id LEFT JOIN subscriptions s ON s.id = d.target
       WHERE d.event_id = ? AND d.target = ? AND d.lease = ? AND d.completed = 0
       AND (d.target = 'grok' OR s.expires_at_ms > ?)`,
      item.event_id, item.target, item.lease, now
    )[0];
    if (!row) return false;
    if (item.target === 'grok') return true;
    const visible = this.visibleEvent(row, Number(row.sequence), now);
    if (!visible) return false;
    if (!visible.full) {
      item.event.data.metrics = [...visible.metrics];
      item.event.data.sampleCount = visible.sampleCount;
      item.event.data.deletionCount = visible.deletionCount;
    }
    return true;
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
      // Events are stored in time order, so stop at the first one to keep instead of scanning them all.
      const keep = this.sql.exec('SELECT sequence FROM events WHERE created_at_ms > ? ORDER BY sequence LIMIT 1', cutoffMs)[0];
      const before = keep ? Number(keep['sequence']) : Number.MAX_SAFE_INTEGER;
      this.sql.exec('DELETE FROM deliveries WHERE event_id IN (SELECT id FROM events WHERE sequence < ?)', before);
      this.sql.exec('DELETE FROM events WHERE sequence < ?', before);
      if (this.sql.exec('DELETE FROM subscriptions WHERE expires_at_ms <= ? RETURNING id', nowMs).length) {
        this.sql.exec("DELETE FROM deliveries WHERE target <> 'grok' AND NOT EXISTS (SELECT 1 FROM subscriptions WHERE id = target)");
      }
      this.access.cleanup(nowMs);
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

  managementSummary(eventsEnabled: boolean, nowMs = Date.now()) {
    const clients = this.sql.exec(
      `SELECT c.client_id, c.client_name,
         (SELECT COUNT(*) FROM subscriptions s WHERE s.owner_client_id = c.client_id AND s.expires_at_ms > ?) AS subscriptions
       FROM oauth_clients c
       WHERE c.redirect_uris <> '[]' AND EXISTS (SELECT 1 FROM oauth_tokens t JOIN assistant_grants g ON g.id = t.grant_id WHERE t.client_id = c.client_id AND g.expires_at_ms > ?
         AND (t.access_expires_at_ms > ? OR t.refresh_expires_at_ms > ?))
       ORDER BY c.created_at_ms, c.client_id`,
      nowMs, nowMs, nowMs, nowMs
    ).map(row => ({ id: String(row['client_id']), name: String(row['client_name']), subscriptions: Number(row['subscriptions']) }));
    const subscriptions = Number(this.sql.exec('SELECT COUNT(*) AS c FROM subscriptions WHERE expires_at_ms > ?', nowMs)[0]?.['c'] ?? 0);
    const activity = this.sql.exec('SELECT last_event_at_ms, last_failure_at_ms FROM event_activity WHERE id = 1')[0];
    const time = (value: unknown) => value === null || value === undefined ? null : Number(value);
    return {
      grants: this.access.list(nowMs),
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
      this.access.removeClient(clientId);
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
      this.sql.exec('UPDATE sample_total SET live = 0 WHERE id = 1');
      this.sql.exec('DELETE FROM assistant_cursors');
      this.sql.exec('DELETE FROM batches');
      this.sql.exec('UPDATE delivery_gate SET next_grok_at_ms = 0 WHERE id = 1');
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

    // Even a receiver with no uploads should retire expired codes, tokens and cursors.
    // Separate queries: Durable Objects allow at most five terms in a compound SELECT.
    const deadlines = [
      this.sql.exec('SELECT created_at_ms + ? AS deadline FROM events ORDER BY sequence LIMIT 1', 7 * dayMs),
      this.sql.exec('SELECT MIN(expires_at_ms) AS deadline FROM subscriptions'),
      this.sql.exec('SELECT MIN(expires_at_ms) AS deadline FROM approval_code'),
      this.sql.exec('SELECT MIN(expires_at_ms) AS deadline FROM oauth_codes'),
      this.sql.exec('SELECT MIN(expires_at_ms) AS deadline FROM assistant_grants WHERE expires_at_ms < ?', Number.MAX_SAFE_INTEGER),
      this.sql.exec('SELECT MIN(refresh_expires_at_ms) AS deadline FROM oauth_tokens WHERE refresh_expires_at_ms > 0')
    ].flatMap(rows => rows[0]?.['deadline'] == null ? [] : [Number(rows[0]['deadline'])]);
    if (deadlines.length) candidates.push(Math.min(nowMs + 30 * dayMs, ...deadlines));

    if (!candidates.length) return null;
    return Math.max(nowMs + 1000, Math.min(...candidates));
  }

  async dailySummary(input: DailySummaryQuery, selection?: Selection) {
    // Restricted summaries use whole UTC dates so changing the time zone or slicing a day
    // into tiny intervals cannot be used to reconstruct individual samples.
    let timeZone = selection ? 'UTC' : input.timezone;
    if (!timeZone) {
      const tzRow = this.sql.exec('SELECT timezone FROM batches ORDER BY received_at_ms DESC LIMIT 1')[0];
      timeZone = tzRow ? String(tzRow['timezone']) : 'UTC';
    }
    const dayFormatter = new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' });
    const toDay = (iso: string) => dayFormatter.format(new Date(iso));

    const permitted = selection?.summaries.flatMap(category => summaryMetrics[category]);
    const now = Date.now();
    const start = selection ? Math.max(Math.floor(Date.parse(input.from) / dayMs) * dayMs,
      (Math.floor(now / dayMs) - selection.summaryDays + 1) * dayMs) : Date.parse(input.from);
    const end = selection ? Math.min((Math.floor(Date.parse(input.to) / dayMs) + 1) * dayMs - 1, now) : Date.parse(input.to);
    const sampleRows = permitted ? this.sql.exec(
      // Sleep that began before the range still counts. Every other type is bounded by the range on both sides.
      `SELECT data FROM (
         SELECT data, timestamp_ms, id FROM samples WHERE deleted = 0 AND type IN (${placeholders(permitted.length)})
           AND timestamp_ms BETWEEN ? AND ? AND ${sampleEnd} <= ?
         UNION
         SELECT data, timestamp_ms, id FROM samples WHERE deleted = 0 AND type = 'Sleep Analysis' AND ?
           AND timestamp_ms <= ? AND ${sampleEnd} > ? AND ${sampleEnd} <= ?
       ) ORDER BY timestamp_ms, id`,
      ...permitted, start, end, end, permitted.some(type => type === 'Sleep Analysis') ? 1 : 0, end, start, now
    ) : this.sql.exec(
      'SELECT data FROM samples WHERE deleted = 0 AND timestamp_ms BETWEEN ? AND ? ORDER BY timestamp_ms, id', start, end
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

    const notes = selection ? [] : await this.getNotes({ from: input.from, to: input.to, tags: [], limit: 200 });

    type DayAccumulator = {
      sleepIntervals: SleepInterval[];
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
      if (selection && item.type === 'Sleep Analysis') {
        // Split intervals at UTC midnight. Never attribute time outside the allowed days to the first day.
        if (!item.endTimestamp || ![1, 2, 3, 4, 5].includes(value)) continue;
        let left = Math.max(start, Date.parse(item.timestamp));
        const right = Math.min(end + 1, Date.parse(item.endTimestamp));
        while (left < right) {
          const next = Math.min(right, (Math.floor(left / dayMs) + 1) * dayMs);
          ensureDay(toDay(new Date(left).toISOString())).sleepIntervals.push({ start: left, end: next, stage: value });
          left = next;
        }
        continue;
      }
      const dayKey = toDay(item.type === 'Sleep Analysis' || item.type === 'Resting Heart Rate'
        ? (item.endTimestamp ?? item.timestamp) : item.timestamp);
      const day = ensureDay(dayKey);
      switch (item.type) {
        case 'Sleep Analysis':
          if ([1, 2, 3, 4, 5].includes(value) && item.endTimestamp) {
            day.sleepIntervals.push({ start: Date.parse(item.timestamp), end: Date.parse(item.endTimestamp), stage: value });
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
          sleep: acc.sleepIntervals.length ? {
            hours: sleep.hours, onsetAt: sleep.onsetAt, wakeAt: sleep.wakeAt,
            coreMinutes: sleep.coreMinutes, deepMinutes: sleep.deepMinutes,
            remMinutes: sleep.remMinutes, awakeMinutes: sleep.awakeMinutes
          } : null,
          heart: {
            medianBpm: selection && acc.hr.length < 3 ? null : median(acc.hr),
            ...(selection ? {} : {
              minBpm: acc.hr.length ? round1(Math.min(...acc.hr)) : null,
              maxBpm: acc.hr.length ? round1(Math.max(...acc.hr)) : null
            }),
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

    if (selection) {
      return {
        timezone: 'UTC',
        days: days.map(day => Object.fromEntries([
          ['date', day.date],
          ...selection.summaries.map(key => [key, key === 'sleep' && day.sleep ? {
            hours: day.sleep.hours,
            coreMinutes: day.sleep.coreMinutes,
            deepMinutes: day.sleep.deepMinutes,
            remMinutes: day.sleep.remMinutes,
            awakeMinutes: day.sleep.awakeMinutes
          } : day[key]])
        ]))
      };
    }
    return {
      timezone: timeZone,
      days,
      sourcesByMetric,
      note: 'Single-source provenance deduplication applied per metric to prevent double-counting overlapping HealthKit sources.'
    };
  }

  currentScores(scores: readonly ('energy' | 'stress')[], now = Date.now()) {
    const row = this.sql.exec(`SELECT estimates FROM batches WHERE estimates IS NOT NULL AND calculated_at_ms <= ?
      ORDER BY calculated_at_ms DESC, received_at_ms DESC LIMIT 1`, now)[0];
    const snapshot = row && estimates.parse(JSON.parse(String(row.estimates)));
    return Object.fromEntries(scores.map(key => {
      const reading = snapshot?.[key];
      const usable = reading && Date.parse(reading.measuredAt) <= now && Date.parse(reading.validUntil) > now;
      return [key, usable ? { value: reading.value, freshness: 'current' } : { value: null, freshness: 'unavailable' }];
    }));
  }

  scoreTrends(input: WellnessTrendsQuery, selection: Selection) {
    const now = Date.now();
    const cutoff = (Math.floor(now / dayMs) - Math.min(input.days, selection.trendDays) + 1) * dayMs;
    const rows = this.sql.exec(`SELECT estimates FROM batches WHERE estimates IS NOT NULL
      AND calculated_at_ms BETWEEN ? AND ? ORDER BY calculated_at_ms, received_at_ms`, cutoff, now);
    const daily = new Map<string, { algorithm: string; values: Record<string, number> }>();
    for (const row of rows) {
      const snapshot = estimates.parse(JSON.parse(String(row.estimates)));
      const date = new Date(snapshot.calculatedAt).toISOString().slice(0, 10);
      const values: Record<string, number> = {};
      for (const name of selection.trends) {
        const value = name === 'energy' || name === 'stress'
          ? (snapshot[name] && Date.parse(snapshot[name].measuredAt) >= cutoff && Date.parse(snapshot[name].measuredAt) <= now
            ? snapshot[name].value : null)
          : name === 'readiness' ? snapshot.readiness?.score
          : name === 'trainingLoadRatio' ? snapshot.trainingLoad?.ratio : snapshot[name];
        if (value != null) values[name] = value;
      }
      if (Object.keys(values).length) daily.set(date, { algorithm: snapshot.algorithm, values });
    }
    const latest = [...daily.values()].at(-1)?.algorithm;
    const comparable = [...daily.values()].filter(day => day.algorithm === latest);
    const averages = Object.fromEntries(selection.trends.map(name => {
      const values = comparable.flatMap(day => day.values[name] ?? []);
      return [name, values.length ? round1(values.reduce((x, y) => x + y, 0) / values.length) : null];
    }));
    return { days: [...daily].map(([date, day]) => ({ date, ...day.values })), averages };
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

  async logNote(input: LogHealthNoteInput, grantId?: string) {
    // Attribution should not reveal another assistant's client name, host or access identifier.
    const author = grantId ? 'assistant-' + createHash('sha256').update(grantId).digest('hex').slice(0, 12) : undefined;
    const id = randomUUID();
    const ts = input.timestamp ?? new Date().toISOString();
    const tsMs = Date.parse(ts);
    const normalizedTags = [...new Set(input.tags.map(t => t.toLowerCase()))].sort();
    this.sql.exec(
      'INSERT INTO context_notes(id, timestamp_ms, timestamp, tags, note, created_at_ms, author) VALUES (?, ?, ?, ?, ?, ?, ?)',
      id,
      tsMs,
      ts,
      JSON.stringify(normalizedTags),
      input.note,
      Date.now(),
      author ?? null
    );
    return contextNoteRow.parse({ id, timestamp: ts, tags: normalizedTags, note: input.note, ...(author && { author }) });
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
      `SELECT id, timestamp, tags, note, author FROM context_notes ${where} ORDER BY timestamp_ms DESC, id DESC`,
      ...params
    );
    const parsed = rows.map(row => contextNoteRow.parse({
      id: String(row['id']),
      timestamp: String(row['timestamp']),
      tags: JSON.parse(String(row['tags'])),
      note: String(row['note']),
      ...(typeof row.author === 'string' ? { author: row.author } : {})
    }));
    const filtered = normalizedTags.length
      ? parsed.filter(item => item.tags.some(tag => normalizedTags.includes(tag)))
      : parsed;
    return filtered.slice(0, input.limit);
  }
}
