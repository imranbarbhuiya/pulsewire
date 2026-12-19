import { z } from 'zod';
import { metric, metrics, type EventName } from './contracts.js';
import type { Config } from './delivery.js';

export const dayMs = 86_400_000;
export const durations = ['once', 'week', 'month', 'ongoing'] as const;
export const currentScores = ['energy', 'stress'] as const;
export const trendScores = [...currentScores, 'readiness', 'sleepRegularity', 'sleepingHeartRate', 'trainingLoadRatio'] as const;
export const summaryMetrics = {
  sleep: ['Sleep Analysis'],
  heart: ['Heart Rate', 'Resting Heart Rate', 'HRV (RMSSD)', 'Heart Rate Variability', 'Heart Rate Recovery'],
  vitals: ['Sleeping Wrist Temperature', 'Respiratory Rate', 'Blood Oxygen', 'Breathing Disturbances'],
  activity: ['Steps', 'Active Energy', 'Exercise Minutes', 'Workouts', 'Time in Daylight', 'VO2 Max', 'Workout Effort', 'Estimated Workout Effort']
} satisfies Record<string, (typeof metrics[number])[]>;
export const summaryNames = Object.keys(summaryMetrics) as (keyof typeof summaryMetrics)[];

function selection<T extends z.ZodString | z.ZodEnum>(value: T, max: number) {
  return z.array(value).max(max).refine(list => new Set(list).size === list.length, 'Duplicate selection').default([]);
}
const days = z.union([z.literal(7), z.literal(30)]);
const optionalDays = z.union([z.literal(0), days]);
const custom = z.strictObject({
  mode: z.literal('custom'),
  current: selection(z.enum(currentScores), currentScores.length),
  trends: selection(z.enum(trendScores), trendScores.length),
  trendDays: days.default(7),
  summaries: selection(z.enum(summaryNames), summaryNames.length),
  summaryDays: days.default(7),
  readings: selection(metric, metrics.length),
  readingDays: optionalDays.default(0),
  noteDays: optionalDays.default(0),
  writeNotes: z.boolean().default(false),
  eventMetrics: selection(metric, metrics.length),
  wellnessEvents: z.boolean().default(false),
  eventOrigin: z.string().max(300).nullable().default(null)
}).refine(p => p.current.length + p.trends.length + p.summaries.length + p.readings.length +
  p.noteDays + p.eventMetrics.length > 0 || p.writeNotes || p.wellnessEvents, 'Choose at least one permission')
  .refine(p => Boolean(p.eventMetrics.length || p.wellnessEvents) === Boolean(p.eventOrigin),
    'Choose an event type and its approved callback origin');

export const permissions = z.discriminatedUnion('mode', [
  z.strictObject({ mode: z.literal('full') }), custom
]);
export const grantRequest = z.strictObject({
  permissions, duration: z.enum(durations)
}).refine(({ permissions: p, duration }) => duration !== 'once' ||
  (p.mode === 'custom' && p.current.length > 0 && !p.trends.length && !p.summaries.length &&
    !p.readings.length && !p.noteDays && !p.writeNotes && !p.eventMetrics.length && !p.wellnessEvents),
'Once is only for current scores');

export type Permissions = z.infer<typeof permissions>;
export type Selection = z.infer<typeof custom>;
export type GrantRequest = z.infer<typeof grantRequest>;
export type Grant = {
  id: string; clientId: string; kind: 'oauth' | 'key'; resource: string; version: number;
  permissions: Permissions; createdAt: number; expiresAt: number; once: boolean;
};

export function expiration(duration: GrantRequest['duration'], now: number) {
  switch (duration) {
    case 'once': return now + 10 * 60_000;
    case 'week': return now + 7 * dayMs;
    case 'month': return now + 30 * dayMs;
    case 'ongoing': return Number.MAX_SAFE_INTEGER;
  }
}

export function allowedOrigins(config: Config) {
  if (config.MCP_EVENTS_ENABLED !== 'true') return [];
  return [...new Set(config.EVENT_CALLBACK_ORIGINS.split(',').map(s => s.trim()).filter(s => {
    try { return new URL(s).protocol === 'https:' && new URL(s).origin === s; } catch { return false; }
  }))];
}

export function allowedEvents(p: Permissions, config: Config): EventName[] {
  const origins = allowedOrigins(config);
  if (!origins.length) return [];
  if (p.mode === 'full') return ['health.updated', 'wellness.updated'];
  if (!p.eventOrigin || !origins.includes(p.eventOrigin)) return [];
  const result: EventName[] = [];
  if (p.eventMetrics.length) result.push('health.updated');
  if (p.wellnessEvents) result.push('wellness.updated');
  return result;
}

export function validOrigin(p: Permissions, config: Config) {
  return p.mode === 'full' || p.eventOrigin === null || allowedOrigins(config).includes(p.eventOrigin);
}

// The owner's editor can remove capabilities. Obtaining new ones requires a fresh approval.
export function isSubset(next: Permissions, previous: Permissions): boolean {
  if (previous.mode === 'full') return true;
  if (next.mode === 'full') return false;
  return next.current.every(k => previous.current.includes(k)) &&
    next.trends.every(k => previous.trends.includes(k)) && (!next.trends.length || next.trendDays <= previous.trendDays) &&
    next.summaries.every(k => previous.summaries.includes(k)) && (!next.summaries.length || next.summaryDays <= previous.summaryDays) &&
    next.readings.every(k => previous.readings.includes(k)) &&
    // Latest-only can reach readings of any age. It is incomparable with a bounded history.
    (!next.readings.length || next.readingDays === previous.readingDays ||
      (next.readingDays > 0 && next.readingDays < previous.readingDays)) &&
    next.noteDays <= previous.noteDays && (!next.writeNotes || previous.writeNotes) &&
    next.eventMetrics.every(k => previous.eventMetrics.includes(k)) &&
    (!next.wellnessEvents || previous.wellnessEvents) && (!next.eventOrigin || next.eventOrigin === previous.eventOrigin);
}

export function selectedMetrics<T extends string>(requested: readonly T[], permitted: readonly T[]) {
  const types = requested.length ? [...new Set(requested)] : [...permitted];
  // An empty filter means all metrics in the storage API. Never pass an empty restricted filter.
  if (!types.length || types.some(type => !permitted.includes(type))) return null;
  return types.sort();
}
