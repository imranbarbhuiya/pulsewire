import { z } from 'zod';
import { limitedText, matchesSecret, type Config } from './delivery.js';
import { grantRequest, permissions, validOrigin, allowedOrigins } from './permissions.js';
import type { Store } from './store.js';

const manageAction = z.discriminatedUnion('action', [
  z.strictObject({ action: z.literal('revoke'), clientId: z.string().regex(/^pw_[0-9a-f]{32}$/) }),
  z.strictObject({ action: z.literal('createApproval') }),
  z.strictObject({ action: z.literal('createKey'), name: z.string().trim().min(1).max(80), request: grantRequest }),
  z.strictObject({ action: z.literal('narrow'), id: z.uuid(), version: z.number().int().positive(),
    permissions, limitDays: z.union([z.literal(7), z.literal(30)]).optional() }),
  z.strictObject({ action: z.literal('revokeGrant'), id: z.uuid() }),
  z.strictObject({ action: z.literal('clearSubscriptions') }),
  z.strictObject({ action: z.literal('eraseHistory'), confirm: z.literal('ERASE') })
]);

// Reject browser-originated requests in addition to requiring a dedicated owner credential.
const browserHeaders = ['origin', 'sec-fetch-site', 'sec-fetch-mode', 'sec-fetch-dest'];

/** Owner controls for the iPhone app, authorized only by MANAGEMENT_TOKEN. Callers add no-store. */
export async function handleManage(request: Request, store: Store, config: Config): Promise<Response> {
  if (!config.MANAGEMENT_TOKEN) return new Response(null, { status: 404 });
  if (browserHeaders.some(name => request.headers.has(name))) {
    return Response.json({ error: 'Browser requests are not accepted' }, { status: 403 });
  }
  if (!matchesSecret(request.headers.get('authorization'), `Bearer ${config.MANAGEMENT_TOKEN}`)) {
    return Response.json({ error: 'Unauthorized' }, { status: 401, headers: { 'www-authenticate': 'Bearer' } });
  }
  if (request.method === 'GET') return Response.json({
    ...store.managementSummary(config.MCP_EVENTS_ENABLED === 'true'), eventOrigins: allowedOrigins(config)
  });
  if (request.method !== 'POST') return new Response(null, { status: 405, headers: { allow: 'GET, POST' } });
  if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json') {
    return Response.json({ error: 'Expected JSON' }, { status: 415 });
  }
  const input = manageAction.parse(JSON.parse(await limitedText(request, 4096)));
  switch (input.action) {
    case 'createApproval':
      return Response.json({ ok: true, ...store.access.createApproval() });
    case 'createKey': {
      if (!validOrigin(input.request.permissions, config)) return Response.json({ error: 'Invalid callback origin' }, { status: 400 });
      const created = store.access.createKey(input.name, new URL('/api/mcp', config.PUBLIC_URL).href, input.request);
      return Response.json({ ok: true, ...created });
    }
    case 'revokeGrant':
      store.access.revoke(input.id);
      break;
    case 'narrow':
      if (!validOrigin(input.permissions, config) || !store.access.narrow(input.id, input.version, input.permissions, input.limitDays)) {
        return Response.json({ error: 'Refresh the grant. Adding access requires new approval.' }, { status: 409 });
      }
      break;
    case 'revoke':
      if (!store.revokeOAuthClient(input.clientId)) return Response.json({ error: 'Unknown client' }, { status: 404 });
      break;
    case 'clearSubscriptions':
      store.clearSubscriptions();
      break;
    case 'eraseHistory':
      store.eraseHistory();
      break;
  }
  return Response.json({ ok: true });
}
