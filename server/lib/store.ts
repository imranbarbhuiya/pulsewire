import { createHash, randomUUID } from 'node:crypto';
import { z } from 'zod';
import {
  estimates, sample, metric, timestamp,
  type ChangesQuery, type DailySummaryQuery, type HealthNotesQuery,
  type HistoryQuery, type LogHealthNoteInput, type Payload, type WellnessTrendsQuery
} from './contracts.js';

export type Query = (sql: string, values?: unknown[]) => Promise<unknown[]>;
const event = z.object({ eventId: z.uuid(), name: z.literal('health.updated'), timestamp,
  data: z.object({ batchId: z.uuid(), metrics: z.array(z.string()), sampleCount: z.number(), deletionCount: z.number(), estimatesUpdated: z.boolean().optional() }),
  cursor: z.null() });
const delivery = z.object({ event_id: z.uuid(), target: z.string(), attempts: z.number(), lease: z.uuid(),
  url: z.string().nullable(), secret: z.string().nullable(), event });
const contextNoteRow = z.object({
  id: z.uuid(),
  timestamp: z.union([z.string(), z.date()]).transform(v => v instanceof Date ? v.toISOString() : v),
  tags: z.array(z.string()),
  note: z.string()
});
export type Delivery = z.infer<typeof delivery>;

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

  async dailySummary(input: DailySummaryQuery) {
    let timeZone = input.timezone;
    if (!timeZone) {
      const tzRows = await this.query('SELECT timezone FROM batches ORDER BY received_at DESC LIMIT 1');
      timeZone = tzRows.length ? z.object({ timezone: z.string() }).parse(tzRows[0]).timezone : 'UTC';
    }
    const dayFormatter = new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' });
    const toDay = (iso: string) => dayFormatter.format(new Date(iso));

    const sampleRows = await this.query(
      `SELECT data FROM samples WHERE NOT deleted AND timestamp BETWEEN $1::timestamptz AND $2::timestamptz ORDER BY timestamp, id`,
      [input.from, input.to]
    );
    const allSamples = sampleRows.map(row => z.object({ data: sample }).parse(row).data);

    // Single-source provenance deduplication per metric (most distinct days, alphabetical tie-break)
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
    const rows = await this.query(
      `SELECT timezone, estimates FROM batches
       WHERE estimates IS NOT NULL
         AND (estimates->>'calculatedAt')::timestamptz >= now() - $1 * interval '1 day'
       ORDER BY (estimates->>'calculatedAt')::timestamptz ASC, received_at ASC`,
      [input.days]
    );
    const parsed = rows.map(row => z.object({ timezone: z.string(), estimates }).parse(row));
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
    const summary = {
      daysWithSnapshots: daily.length,
      avgStress: avg(daily.map(d => d.stress).filter((v): v is number => v !== null)),
      avgEnergy: avg(daily.map(d => d.energy).filter((v): v is number => v !== null)),
      avgReadiness: avg(daily.map(d => d.readiness).filter((v): v is number => v !== null)),
      avgSleepRegularity: avg(daily.map(d => d.sleepRegularity).filter((v): v is number => v !== null)),
      avgSleepingHeartRate: avg(daily.map(d => d.sleepingHeartRate).filter((v): v is number => v !== null)),
      elevatedVitalsDays: daily.filter(d => d.vitalsStatus === 'elevated').length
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
    const normalizedTags = [...new Set(input.tags.map(t => t.toLowerCase()))].sort();
    const rows = await this.query(
      `INSERT INTO context_notes(id, timestamp, tags, note) VALUES($1, $2::timestamptz, $3::jsonb, $4)
       RETURNING id, timestamp, tags, note`,
      [id, ts, JSON.stringify(normalizedTags), input.note]
    );
    return contextNoteRow.parse(rows[0]);
  }

  async getNotes(input: HealthNotesQuery) {
    const normalizedTags = [...new Set(input.tags.map(t => t.toLowerCase()))];
    const rows = await this.query(
      `SELECT id, timestamp, tags, note FROM context_notes
       WHERE ($1::timestamptz IS NULL OR timestamp >= $1::timestamptz)
         AND ($2::timestamptz IS NULL OR timestamp <= $2::timestamptz)
         AND ($3::text[] IS NULL OR tags ?| $3::text[])
       ORDER BY timestamp DESC, id DESC LIMIT $4`,
      [input.from ?? null, input.to ?? null, normalizedTags.length ? normalizedTags : null, input.limit]
    );
    return rows.map(row => contextNoteRow.parse(row));
  }
}
