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
export const estimates = z.object({
  algorithm: z.enum(['pulsewire-wellness-v1', 'pulsewire-wellness-v2']), calculatedAt: timestamp,
  stress: estimateScore.nullish(), energy: estimateScore.nullish(),
  state: z.enum(['ready', 'active', 'calibrating', 'unavailable']),
  baselineDays: z.number().int().min(0).max(30),
  context: z.array(z.string().max(256)).max(10), inputMetrics: z.array(metric).max(metrics.length)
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
  cursor: z.string().max(512).optional(), limit: z.number().int().min(1).max(500).default(100)
});
export type ChangesQuery = z.infer<typeof changesQuery>;
export const subscription = z.object({
  name: z.literal('health.updated'), arguments: filters.default({ metrics: [] }),
  delivery: z.object({ mode: z.literal('webhook'), url: z.url(),
    secret: z.string().regex(/^whsec_[A-Za-z0-9+/]+={0,2}$/).refine(value => {
      const bytes = Buffer.from(value.slice(6), 'base64');
      return bytes.length >= 24 && bytes.length <= 64 && bytes.toString('base64') === value.slice(6);
    }) }),
  cursor: z.null().optional(), ttlMs: z.number().int().positive().nullable().optional()
});
