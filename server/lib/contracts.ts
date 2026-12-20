import { z } from 'zod';

export const metrics = ['Sleep Analysis', 'Heart Rate', 'Resting Heart Rate', 'Heart Rate Variability',
  'HRV (RMSSD)', 'Walking Heart Rate', 'Blood Oxygen', 'Sleeping Wrist Temperature',
  'Respiratory Rate', 'Steps', 'Active Energy', 'Exercise Minutes', 'Workouts', 'Mindful Minutes',
  'Heart Rate Recovery', 'VO2 Max', 'Workout Effort', 'Estimated Workout Effort',
  'Breathing Disturbances', 'Time in Daylight'] as const;
export const metric = z.enum(metrics);
export const timestamp = z.iso.datetime({ offset: true });
export const sample = z.object({
  id: z.uuid(), type: metric, timestamp,
  endTimestamp: timestamp.nullish(), value: z.number().finite().nullish(),
  unit: z.string().max(64).nullish(),
  metadata: z.record(z.string().max(128), z.string().max(1024)).nullish()
});
export const estimateScore = z.object({
  value: z.number().int().min(0).max(100), measuredAt: timestamp, validUntil: timestamp,
  confidence: z.enum(['low', 'medium', 'high'])
}).refine(value => Date.parse(value.validUntil) > Date.parse(value.measuredAt)
  && Date.parse(value.validUntil) - Date.parse(value.measuredAt) <= 90 * 60_000, 'Invalid estimate validity');
export const readinessEstimate = z.object({
  score: z.number().int().min(0).max(100),
  status: z.enum(['normal', 'suppressed', 'elevated']),
  hrv7dRollingMs: z.number().finite().positive().nullish(),
  hrvBaselineMs: z.number().finite().positive().nullish(),
  hrv7dCVPercent: z.number().finite().min(0).max(100).nullish(),
  nightsInWindow: z.number().int().min(0).max(7)
});
export const trainingLoadEstimate = z.object({
  todayTrimp: z.number().finite().min(0),
  acute7d: z.number().finite().min(0),
  chronic28d: z.number().finite().min(0),
  ratio: z.number().finite().min(0).nullish(),
  source: z.enum(['trimp', 'activeEnergy', 'exercise', 'steps'])
});
export const vitalsSummaryEstimate = z.object({
  status: z.enum(['normal', 'mild', 'elevated']),
  outlierCount: z.number().int().min(0).max(10),
  outliers: z.array(z.string().max(64)).max(10)
});
export const autonomicBalanceEstimate = z.object({
  stressMinutes: z.number().int().min(0).max(2400),
  recoveryMinutes: z.number().int().min(0).max(2400),
  activeMinutes: z.number().int().min(0).max(2400),
  observedMinutes: z.number().int().min(0).max(2400)
});
export const estimates = z.object({
  algorithm: z.enum(['pulsewire-wellness-v1', 'pulsewire-wellness-v2', 'pulsewire-wellness-v3', 'pulsewire-wellness-v4']), calculatedAt: timestamp,
  stress: estimateScore.nullish(), energy: estimateScore.nullish(),
  state: z.enum(['ready', 'active', 'calibrating', 'unavailable']),
  baselineDays: z.number().int().min(0).max(60),
  context: z.array(z.string().max(256)).max(12), inputMetrics: z.array(metric).max(metrics.length),
  readiness: readinessEstimate.nullish(),
  sleepRegularity: z.number().finite().min(0).max(100).nullish(),
  sleepingHeartRate: z.number().finite().positive().max(250).nullish(),
  trainingLoad: trainingLoadEstimate.nullish(),
  vitals: vitalsSummaryEstimate.nullish(),
  autonomicBalance: autonomicBalanceEstimate.nullish()
}).superRefine((value, ctx) => {
  for (const score of [value.stress, value.energy]) {
    if (score && Date.parse(score.measuredAt) > Date.parse(value.calculatedAt)) {
      ctx.addIssue({ code: 'custom', message: 'Estimate measurement is after calculation' });
    }
  }
  if (value.state === 'active' && value.stress) ctx.addIssue({ code: 'custom', message: 'Active stress must be unavailable' });
});
export const payload = z.object({
  version: z.literal(1), deviceTimezone: z.string().min(1).max(128), syncTimestamp: timestamp,
  enabledMetrics: z.array(metric).max(metrics.length).optional(),
  estimates: estimates.optional(),
  samples: z.array(sample.extend({ id: z.uuid().optional() })).max(500),
  deletedSamples: z.array(z.object({ id: z.uuid(), type: metric })).max(500).default([])
}).superRefine((body, ctx) => {
  const test = body.samples.some(item => item.metadata?.test === 'true');
  if (test && (body.deletedSamples.length || body.samples.some(item => item.metadata?.test !== 'true'))) {
    ctx.addIssue({ code: 'custom', message: 'Test and real data cannot be mixed' });
  }
  if (!test && body.samples.some(item => !item.id)) {
    ctx.addIssue({ code: 'custom', message: 'Health samples require IDs' });
  }
  for (const item of body.samples) {
    if (item.endTimestamp && Date.parse(item.endTimestamp) < Date.parse(item.timestamp)) {
      ctx.addIssue({ code: 'custom', message: 'Sample ends before it starts' });
    }
  }
  const keys = body.samples.map(item => `${item.type}:${item.id}`);
  if (new Set(keys).size !== keys.length) ctx.addIssue({ code: 'custom', message: 'Duplicate sample ID' });
  const deletions = body.deletedSamples.map(item => `${item.type}:${item.id}`);
  if (new Set(deletions).size !== deletions.length) ctx.addIssue({ code: 'custom', message: 'Duplicate deletion ID' });
});
export type Payload = z.infer<typeof payload>;
export const filters = z.object({ metrics: z.array(metric).max(metrics.length).default([]) });
export const historyQuery = filters.extend({
  from: timestamp, to: timestamp,
  cursor: z.string().max(512).optional(), limit: z.number().int().min(1).max(500).default(100)
}).refine(value => Date.parse(value.to) >= Date.parse(value.from), 'Invalid date range');
export type HistoryQuery = z.infer<typeof historyQuery>;
export const changesQuery = filters.extend({
  cursor: z.string().max(512).optional(), limit: z.number().int().min(1).max(500).default(100),
  // Establish a baseline at the current head without returning historical rows.
  // This is intentionally opt-in so an omitted cursor keeps its existing backfill behavior.
  headOnly: z.boolean().default(false)
}).refine(value => !(value.headOnly && value.cursor), 'headOnly cannot be combined with cursor');
export type ChangesQuery = z.infer<typeof changesQuery>;
export const dailySummaryQuery = z.object({
  from: timestamp,
  to: timestamp,
  timezone: z.string().min(1).max(128).optional()
}).refine(value => Date.parse(value.to) >= Date.parse(value.from)
  && Date.parse(value.to) - Date.parse(value.from) <= 92 * 86_400_000, 'Date range must be between 0 and 92 days');
export type DailySummaryQuery = z.infer<typeof dailySummaryQuery>;
export const wellnessTrendsQuery = z.object({
  days: z.number().int().min(1).max(60).default(14)
});
export type WellnessTrendsQuery = z.infer<typeof wellnessTrendsQuery>;
export const logHealthNoteInput = z.object({
  timestamp: timestamp.optional(),
  tags: z.array(z.string().trim().min(1).max(40).regex(/^[a-z0-9_-]+$/i, 'Tags must be alphanumeric, hyphen, or underscore')).max(12).default([]),
  note: z.string().trim().max(500).default('')
}).refine(value => value.tags.length > 0 || value.note.length > 0, 'Provide at least one tag or a note');
export type LogHealthNoteInput = z.infer<typeof logHealthNoteInput>;
export const healthNotesQuery = z.object({
  from: timestamp.optional(),
  to: timestamp.optional(),
  tags: z.array(z.string().trim().min(1).max(40)).max(12).default([]),
  limit: z.number().int().min(1).max(200).default(50)
}).refine(value => !value.from || !value.to || Date.parse(value.to) >= Date.parse(value.from), 'Invalid date range');
export type HealthNotesQuery = z.infer<typeof healthNotesQuery>;
export const eventName = z.enum(['health.updated', 'wellness.updated']);
export type EventName = z.infer<typeof eventName>;
export const subscriptionIdentity = z.discriminatedUnion('name', [
  z.object({ name: z.literal('health.updated'), arguments: filters.strict().default({ metrics: [] }) }),
  z.object({ name: z.literal('wellness.updated'), arguments: z.strictObject({}).default({}) })
]);
export const subscription = subscriptionIdentity.and(z.object({
  delivery: z.object({ mode: z.literal('webhook'), url: z.url(),
    secret: z.string().regex(/^whsec_[A-Za-z0-9+/]+={0,2}$/).refine(value => {
      const bytes = Buffer.from(value.slice(6), 'base64');
      return bytes.length >= 24 && bytes.length <= 64 && bytes.toString('base64') === value.slice(6);
    }) }),
  cursor: z.null().optional(), ttlMs: z.number().int().positive().nullable().optional()
}));
