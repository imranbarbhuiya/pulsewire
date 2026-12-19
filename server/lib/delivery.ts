import { createCipheriv, createDecipheriv, createHmac, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';
import { z } from 'zod';
import type { Store } from './store.js';

export const configSchema = z.object({
  INGEST_TOKEN: z.string().min(32), CRON_SECRET: z.string().min(32),
  // Read the old secret only to prevent reusing a previously shared bearer as an owner credential.
  MCP_TOKEN: z.string().optional(),
  MCP_APPROVAL_TOKEN: z.preprocess(value => value === '' ? undefined : value, z.string().min(32).optional()),
  PUBLIC_URL: z.url().refine(value => new URL(value).protocol === 'https:'),
  GROK_WEBHOOK_URL: z.preprocess(value => value === '' ? undefined : value,
    z.url().refine(value => new URL(value).protocol === 'https:').optional()),
  GROK_WEBHOOK_SECRET: z.preprocess(value => value === '' ? undefined : value,
    z.string().regex(/^whsec_[A-Za-z0-9+/]+={0,2}$/).optional()),
  GROK_WEBHOOK_TOKEN: z.preprocess(value => value === '' ? undefined : value, z.string().min(1).optional()),
  GROK_MIN_INTERVAL_SECONDS: z.coerce.number().int().min(60).max(86400).default(900),
  MCP_EVENTS_ENABLED: z.enum(['true', 'false']).default('false'),
  EVENT_CALLBACK_ORIGINS: z.string().default(''),
  EVENT_SECRET_KEY: z.preprocess(value => value === '' ? undefined : value, z.string().regex(/^[0-9a-f]{64}$/i).optional()),
  // Optional: enables /api/manage for the iPhone app. Unset keeps the endpoint off.
  MANAGEMENT_TOKEN: z.preprocess(value => value === '' ? undefined : value, z.string().min(32).optional())
}).refine(value => Boolean(value.GROK_WEBHOOK_URL) === Boolean(value.GROK_WEBHOOK_SECRET || value.GROK_WEBHOOK_TOKEN)
    && !(value.GROK_WEBHOOK_SECRET && value.GROK_WEBHOOK_TOKEN), 'Set a Grok URL and exactly one webhook credential')
  .refine(value => value.INGEST_TOKEN !== value.MCP_TOKEN && value.CRON_SECRET !== value.MCP_TOKEN
    && value.CRON_SECRET !== value.INGEST_TOKEN, 'Use separate tokens')
  .refine(value => !value.MCP_APPROVAL_TOKEN || ![value.INGEST_TOKEN, value.MCP_TOKEN, value.CRON_SECRET,
    value.GROK_WEBHOOK_TOKEN, value.GROK_WEBHOOK_SECRET, value.EVENT_SECRET_KEY]
    .includes(value.MCP_APPROVAL_TOKEN), 'Use a separate approval token')
  .refine(value => !value.MANAGEMENT_TOKEN || ![value.INGEST_TOKEN, value.MCP_TOKEN, value.MCP_APPROVAL_TOKEN, value.CRON_SECRET,
    value.GROK_WEBHOOK_TOKEN, value.GROK_WEBHOOK_SECRET, value.EVENT_SECRET_KEY]
    .includes(value.MANAGEMENT_TOKEN), 'Use a separate management token')
  .refine(value => value.MCP_EVENTS_ENABLED !== 'true' || Boolean(value.EVENT_SECRET_KEY && value.EVENT_CALLBACK_ORIGINS),
    'MCP Events requires an encryption key and callback origins');
export type Config = z.infer<typeof configSchema>;

export function matchesSecret(received: string | null, expected: string) {
  if (!received) return false;
  const actual = Buffer.from(received);
  const wanted = Buffer.from(expected);
  return actual.length === wanted.length && timingSafeEqual(actual, wanted);
}

export function callbackURL(input: string, allowedOrigins: string[]) {
  const url = new URL(input);
  if (url.protocol !== 'https:' || url.username || url.password || url.hash
    || !allowedOrigins.includes(url.origin)) throw new Error('Callback origin is not allowed');
  return url.toString();
}

export function signingHeaders(id: string, body: string, secret: string, now = Date.now()) {
  const key = Buffer.from(secret.replace(/^whsec_/, ''), 'base64');
  if (!secret.startsWith('whsec_') || key.length < 24 || key.length > 64) throw new Error('Invalid webhook signing secret');
  const timestamp = String(Math.floor(now / 1000));
  const signature = createHmac('sha256', key).update(`${id}.${timestamp}.${body}`).digest('base64');
  return { 'content-type': 'application/json', 'webhook-id': id,
    'webhook-timestamp': timestamp, 'webhook-signature': `v1,${signature}` };
}

export function encryptSecret(secret: string, key: string) {
  const nonce = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', Buffer.from(key, 'hex'), nonce);
  const encrypted = Buffer.concat([cipher.update(secret, 'utf8'), cipher.final()]);
  return Buffer.concat([nonce, cipher.getAuthTag(), encrypted]).toString('base64');
}

function decryptSecret(secret: string, key: string) {
  const bytes = Buffer.from(secret, 'base64');
  const cipher = createDecipheriv('aes-256-gcm', Buffer.from(key, 'hex'), bytes.subarray(0, 12));
  cipher.setAuthTag(bytes.subarray(12, 28));
  return Buffer.concat([cipher.update(bytes.subarray(28)), cipher.final()]).toString('utf8');
}

export async function verifyCallback(url: string, secret: string, id: string, send: typeof fetch) {
  const challenge = randomBytes(32).toString('hex');
  const body = JSON.stringify({ type: 'verification', challenge });
  const response = await send(url, { method: 'POST', redirect: 'manual', signal: AbortSignal.timeout(5000),
    headers: { ...signingHeaders(`msg_verification_${randomUUID()}`, body, secret), 'X-MCP-Subscription-Id': id }, body });
  if (!response.ok) throw new Error('Callback verification failed');
  const text = await limitedText(response, 4096);
  const result = z.object({ challenge: z.string() }).parse(JSON.parse(text));
  if (!matchesSecret(result.challenge, challenge)) throw new Error('Callback verification failed');
}

export async function limitedText(message: Request | Response, max: number) {
  if (Number(message.headers.get('content-length')) > max) throw new RangeError('Body too large');
  const reader = message.body?.getReader();
  if (!reader) return '';
  const chunks: Uint8Array[] = [];
  let length = 0;
  try {
    while (true) {
      const part = await reader.read();
      if (part.done) break;
      length += part.value.byteLength;
      if (length > max) throw new RangeError('Body too large');
      chunks.push(part.value);
    }
  } finally { await reader.cancel(); }
  return Buffer.concat(chunks).toString('utf8');
}

export async function dispatch(store: Store, config: Config, send: typeof fetch = fetch) {
  const items = await store.claim(config.GROK_MIN_INTERVAL_SECONDS, config.MCP_EVENTS_ENABLED === 'true');
  let attempted = 0;
  for (const item of items) {
    if (!store.canDeliver(item)) continue;
    attempted++;
    let status = 0;
    let host = '';
    let failure = '';
    const started = Date.now();
    try {
      const url = item.target === 'grok' ? config.GROK_WEBHOOK_URL : item.url;
      const secret = item.target === 'grok' ? config.GROK_WEBHOOK_SECRET
        : item.secret && config.EVENT_SECRET_KEY ? decryptSecret(item.secret, config.EVENT_SECRET_KEY) : undefined;
      const bearer = item.target === 'grok' ? config.GROK_WEBHOOK_TOKEN : undefined;
      if (!url || !(secret || bearer)) throw new Error('Delivery is not configured');
      host = URL.canParse(url) ? new URL(url).host : 'invalid-url';
      if (item.target !== 'grok') callbackURL(url, config.EVENT_CALLBACK_ORIGINS.split(',').map(value => value.trim()));
      else if (new URL(url).protocol !== 'https:') throw new Error('Grok webhook must use HTTPS');
      const body = JSON.stringify(item.event);
      const headers: Record<string, string> = bearer ? { 'content-type': 'application/json', authorization: `Bearer ${bearer}` }
        : secret ? signingHeaders(item.event.eventId, body, secret) : {};
      if (item.target !== 'grok') headers['X-MCP-Subscription-Id'] = item.target;
      const response = await send(url, { method: 'POST', redirect: 'manual', headers, body, signal: AbortSignal.timeout(15_000) });
      status = response.status;
      await response.body?.cancel();
    } catch (error) {
      // Fetch errors may include the callback path, which can be a bearer capability.
      failure = error instanceof Error ? error.name : 'DeliveryError';
    }
    const log = { target: item.target === 'grok' ? 'grok' : 'subscription', host, attempt: item.attempts, ms: Date.now() - started, status };
    if (status >= 200 && status < 300) console.log('delivery ok', log);
    else console.warn('delivery failed', failure ? { ...log, error: failure } : log);
    await store.finish(item, status);
  }
  return attempted;
}
