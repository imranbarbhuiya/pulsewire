import { createHash } from 'node:crypto';
import { z } from 'zod';
import { payload } from './contracts.js';
import { dispatch, limitedText, matchesSecret, type Config } from './delivery.js';
import { handleManage } from './manage.js';
import { mcpHandler } from './mcp.js';
import { handleOAuth, verifyMcpBearer } from './oauth.js';
import type { Store } from './store.js';

export function createApp(store: Store, config: Config, defer: (task: Promise<unknown>) => void, send: typeof fetch = fetch) {
  const mcp = mcpHandler(store, config, send);
  return async (request: Request): Promise<Response> => {
    let response: Response;
    try {
      const url = new URL(request.url);
      const expectedOrigin = new URL(config.PUBLIC_URL).origin;
      const origin = request.headers.get('origin');

      if (url.origin !== expectedOrigin) {
        response = Response.json({ error: 'Origin rejected' }, { status: 403 });
      } else {
        const oauthResponse = await handleOAuth(request, url, store, config);
        if (oauthResponse) {
          response = oauthResponse;
        } else if (origin && origin !== url.origin) {
          response = Response.json({ error: 'Origin rejected' }, { status: 403 });
        } else if (url.pathname === '/api/health') {
          if (!matchesSecret(request.headers.get('x-pulsewire-token'), config.INGEST_TOKEN)) {
            response = Response.json({ error: 'Unauthorized' }, { status: 401 });
          } else if (request.method !== 'POST') response = new Response(null, { status: 405, headers: { allow: 'POST' } });
          else if (request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/json') {
            response = Response.json({ error: 'Expected JSON' }, { status: 415 });
          } else {
            const id = z.uuid().parse(request.headers.get('idempotency-key'));
            const raw = await limitedText(request, 1_048_576);
            const body = payload.parse(JSON.parse(raw));
            if (body.samples.some(item => item.metadata?.test === 'true')) response = Response.json({ test: true });
            else {
              const result = await store.ingest(id, createHash('sha256').update(raw).digest('hex'), body, Boolean(config.GROK_WEBHOOK_URL), config.MCP_EVENTS_ENABLED === 'true');
              response = Response.json(result, { status: result.conflict ? 409 : 200 });
              if (!result.conflict) defer(dispatch(store, config, send));
            }
          }
        } else if (url.pathname === '/api/manage') {
          response = await handleManage(request, store, config);
        } else if (url.pathname === '/api/mcp') {
          const authInfo = verifyMcpBearer(request.headers.get('authorization'), store, config);
          if (!authInfo) {
            response = Response.json(
              { error: 'Unauthorized' },
              {
                status: 401,
                headers: {
                  'www-authenticate': `Bearer resource_metadata="${expectedOrigin}/.well-known/oauth-protected-resource"`
                }
              }
            );
          } else response = await mcp.fetch(request, { authInfo });
        } else if (url.pathname === '/api/dispatch') {
          if (!matchesSecret(request.headers.get('authorization'), `Bearer ${config.CRON_SECRET}`)) {
            response = Response.json({ error: 'Unauthorized' }, { status: 401 });
          } else if (request.method !== 'GET' && request.method !== 'POST') {
            response = new Response(null, { status: 405 });
          } else {
            const attempted = await dispatch(store, config, send);
            await store.cleanup();
            response = Response.json({ attempted });
          }
        } else response = new Response(null, { status: 404 });
      }
    } catch (error) {
      const status = error instanceof z.ZodError || error instanceof SyntaxError ? 400 : error instanceof RangeError ? 413 : 503;
      response = Response.json({ error: status === 400 ? 'Invalid request' : status === 413 ? 'Body too large' : 'Service unavailable' }, { status });
    }
    response.headers.set('cache-control', 'no-store');
    response.headers.set('x-content-type-options', 'nosniff');
    return response;
  };
}
