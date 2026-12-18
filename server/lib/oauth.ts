import { createHash, randomBytes } from 'node:crypto';
import type { AuthInfo } from '@modelcontextprotocol/server';
import { z } from 'zod';
import { eventName } from './contracts.js';
import { limitedText, matchesSecret, type Config } from './delivery.js';
import type { Store } from './store.js';

const ACCESS_TTL_SECONDS = 30 * 86_400; // 30 days
const REFRESH_TTL_MS = 365 * 86_400_000; // 1 year

function sha256Hex(value: string) {
  return createHash('sha256').update(value).digest('hex');
}

function escapeHtml(value: string) {
  return value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}

function isAllowedRedirectUri(raw: string): boolean {
  try {
    const parsed = new URL(raw);
    if (parsed.hash || parsed.username || parsed.password) return false;
    if (parsed.protocol === 'https:') return Boolean(parsed.hostname);
    if (parsed.protocol === 'http:') {
      return parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1' || parsed.hostname === '[::1]';
    }
    return false;
  } catch {
    return false;
  }
}

const registerSchema = z.object({
  client_name: z.string().trim().min(1).max(120).default('MCP Client'),
  redirect_uris: z.array(z.string().refine(isAllowedRedirectUri, 'Invalid redirect_uri')).min(1).max(10)
});

function authorizePage(params: {
  clientName: string;
  clientId: string;
  redirectUri: string;
  codeChallenge: string;
  state: string;
  scope: string;
  resource: string;
  error?: string;
}) {
  const host = (() => {
    try { return new URL(params.redirectUri).host; }
    catch { return params.redirectUri; }
  })();
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Connect to Pulsewire</title>
<style>
  :root { color-scheme: dark light; }
  * { box-sizing: border-box; }
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; padding: 20px; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: #0b0d14; color: #f4f5f8; }
  main { width: 100%; max-width: 420px; background: #141826; border: 1px solid rgba(255,255,255,0.12); border-radius: 16px; padding: 28px; }
  h1 { margin: 0 0 8px; font-size: 22px; }
  p { margin: 0 0 18px; color: #b7bfd4; line-height: 1.5; font-size: 14px; }
  .meta { background: rgba(255,255,255,0.04); border: 1px solid rgba(255,255,255,0.08); border-radius: 10px; padding: 12px 14px; margin-bottom: 18px; font-size: 13px; color: #d6dceb; }
  .meta strong { display: block; color: #fff; margin-bottom: 2px; }
  label { display: block; font-size: 13px; font-weight: 600; margin-bottom: 6px; }
  input[type=password] { width: 100%; padding: 11px 12px; border-radius: 10px; border: 1px solid rgba(255,255,255,0.18); background: #0c101b; color: #fff; font-size: 15px; margin-bottom: 16px; }
  button { width: 100%; padding: 12px; border: 0; border-radius: 10px; background: #ff6b4a; color: #0b0d14; font-weight: 700; font-size: 15px; cursor: pointer; }
  button:hover { filter: brightness(1.06); }
  .err { background: rgba(255,86,86,0.14); border: 1px solid rgba(255,86,86,0.35); color: #ffb4b4; border-radius: 10px; padding: 10px 12px; font-size: 13px; margin-bottom: 16px; }
</style>
</head>
<body>
<main>
  <h1>Connect to Pulsewire</h1>
  <p>Enter your Pulsewire <code>MCP_TOKEN</code> to allow this assistant to read uploaded health history and scores, read and write server notes, and subscribe to enabled events. Check the redirect host before approving.</p>
  <div class="meta">
    <strong>${escapeHtml(params.clientName)}</strong>
    Redirect: ${escapeHtml(host)}
  </div>
  ${params.error ? `<div class="err">${escapeHtml(params.error)}</div>` : ''}
  <form method="POST" action="/oauth/authorize">
    <input type="text" name="username" value="pulsewire" autocomplete="username" hidden>
    <input type="hidden" name="client_id" value="${escapeHtml(params.clientId)}">
    <input type="hidden" name="redirect_uri" value="${escapeHtml(params.redirectUri)}">
    <input type="hidden" name="code_challenge" value="${escapeHtml(params.codeChallenge)}">
    <input type="hidden" name="code_challenge_method" value="S256">
    <input type="hidden" name="state" value="${escapeHtml(params.state)}">
    <input type="hidden" name="scope" value="${escapeHtml(params.scope)}">
    <input type="hidden" name="resource" value="${escapeHtml(params.resource)}">
    <label for="token">MCP Token</label>
    <input id="token" name="token" type="password" autocomplete="current-password" required autofocus placeholder="Paste your MCP_TOKEN">
    <button type="submit">Approve &amp; Connect</button>
  </form>
</main>
</body>
</html>`;
}

function htmlResponse(html: string, status = 200) {
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      // Omit form-action so Chrome allows multi-hop OAuth redirects (e.g. www.cursor.com -> cursor.com -> app scheme).
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
      'x-frame-options': 'DENY'
    }
  });
}

function corsHeaders(request: Request): Record<string, string> {
  const origin = request.headers.get('origin');
  if (!origin) return {};
  return {
    'access-control-allow-origin': origin,
    'access-control-allow-methods': 'GET, POST, OPTIONS',
    'access-control-allow-headers': 'content-type, authorization, mcp-protocol-version',
    'vary': 'Origin'
  };
}

/** Identifies the static MCP_TOKEN holder, which owns unowned (legacy) subscriptions. */
export const STATIC_MCP_CLIENT = 'pulsewire:mcp-token';

export function verifyMcpBearer(authHeader: string | null, store: Store, config: Config): AuthInfo | null {
  if (!authHeader || !authHeader.startsWith('Bearer ')) return null;
  const presented = authHeader.slice(7).trim();
  if (!presented) return null;
  if (matchesSecret(presented, config.MCP_TOKEN)) return { token: presented, clientId: STATIC_MCP_CLIENT, scopes: ['mcp'] };
  const clientId = store.oauthAccessClient(sha256Hex(presented));
  return clientId ? { token: presented, clientId, scopes: ['mcp'] } : null;
}

export async function handleOAuth(request: Request, url: URL, store: Store, config: Config): Promise<Response | null> {
  const origin = new URL(config.PUBLIC_URL).origin;
  const path = url.pathname;

  // Protected Resource Metadata (RFC 9728)
  if (path === '/.well-known/oauth-protected-resource' || path === '/.well-known/oauth-protected-resource/api/mcp') {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(request) });
    if (request.method !== 'GET') return new Response(null, { status: 405, headers: { allow: 'GET' } });
    return Response.json({
      pulsewire_events: config.MCP_EVENTS_ENABLED === 'true' ? eventName.options : [],
      resource: `${origin}/api/mcp`,
      authorization_servers: [origin],
      bearer_methods_supported: ['header'],
      scopes_supported: ['mcp']
    }, { headers: corsHeaders(request) });
  }

  // Authorization Server Metadata (RFC 8414)
  if (path === '/.well-known/oauth-authorization-server' || path === '/.well-known/openid-configuration') {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(request) });
    if (request.method !== 'GET') return new Response(null, { status: 405, headers: { allow: 'GET' } });
    return Response.json({
      issuer: origin,
      authorization_endpoint: `${origin}/oauth/authorize`,
      token_endpoint: `${origin}/oauth/token`,
      registration_endpoint: `${origin}/oauth/register`,
      response_types_supported: ['code'],
      grant_types_supported: ['authorization_code', 'refresh_token'],
      token_endpoint_auth_methods_supported: ['none'],
      code_challenge_methods_supported: ['S256'],
      scopes_supported: ['mcp']
    }, { headers: corsHeaders(request) });
  }

  // Dynamic Client Registration (RFC 7591)
  if (path === '/oauth/register') {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(request) });
    if (request.method !== 'POST') return new Response(null, { status: 405, headers: { allow: 'POST' } });
    const raw = await limitedText(request, 16_384);
    const parsed = registerSchema.safeParse(JSON.parse(raw));
    if (!parsed.success) {
      return Response.json({ error: 'invalid_client_metadata', error_description: 'Provide valid HTTPS or localhost redirect_uris' }, { status: 400, headers: corsHeaders(request) });
    }
    const created = store.registerOAuthClient(parsed.data.client_name, parsed.data.redirect_uris);
    return Response.json({
      client_id: created.clientId,
      client_name: created.clientName,
      redirect_uris: created.redirectUris,
      grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code'],
      token_endpoint_auth_method: 'none'
    }, { status: 201, headers: corsHeaders(request) });
  }

  // Authorization Endpoint (GET form + POST approval)
  if (path === '/oauth/authorize') {
    if (request.method === 'GET') {
      const clientId = url.searchParams.get('client_id') ?? '';
      const redirectUri = url.searchParams.get('redirect_uri') ?? '';
      const responseType = url.searchParams.get('response_type') ?? '';
      const codeChallenge = url.searchParams.get('code_challenge') ?? '';
      const method = url.searchParams.get('code_challenge_method') ?? '';
      const state = url.searchParams.get('state') ?? '';
      const scope = url.searchParams.get('scope') ?? 'mcp';
      const resource = url.searchParams.get('resource') ?? `${origin}/api/mcp`;

      const client = store.getOAuthClient(clientId);
      if (!client || !client.redirectUris.includes(redirectUri)) {
        return Response.json({ error: 'invalid_client', error_description: 'Unknown client_id or redirect_uri' }, { status: 400 });
      }
      if (responseType !== 'code' || method !== 'S256' || codeChallenge.length < 32 || codeChallenge.length > 128) {
        return Response.json({ error: 'invalid_request', error_description: 'PKCE S256 authorization code flow required' }, { status: 400 });
      }
      return htmlResponse(authorizePage({ clientName: client.clientName, clientId, redirectUri, codeChallenge, state, scope, resource }));
    }

    if (request.method === 'POST') {
      const reqOrigin = request.headers.get('origin');
      if (reqOrigin && reqOrigin !== origin) {
        return Response.json({ error: 'Origin rejected' }, { status: 403 });
      }
      const raw = await limitedText(request, 16_384);
      const form = new URLSearchParams(raw);
      const clientId = form.get('client_id') ?? '';
      const redirectUri = form.get('redirect_uri') ?? '';
      const codeChallenge = form.get('code_challenge') ?? '';
      const method = form.get('code_challenge_method') ?? '';
      const state = form.get('state') ?? '';
      const scope = form.get('scope') ?? 'mcp';
      const resource = form.get('resource') ?? `${origin}/api/mcp`;
      const token = (form.get('token') ?? '').trim();

      const client = store.getOAuthClient(clientId);
      if (!client || !client.redirectUris.includes(redirectUri) || method !== 'S256' || codeChallenge.length < 32) {
        return Response.json({ error: 'invalid_request' }, { status: 400 });
      }
      if (!matchesSecret(token, config.MCP_TOKEN)) {
        return htmlResponse(authorizePage({
          clientName: client.clientName, clientId, redirectUri, codeChallenge, state, scope, resource,
          error: 'Invalid MCP_TOKEN. Check your Pulsewire server secret and try again.'
        }), 401);
      }
      const code = randomBytes(32).toString('base64url');
      store.createOAuthCode(sha256Hex(code), clientId, redirectUri, codeChallenge, resource || null);
      const dest = new URL(redirectUri);
      dest.searchParams.set('code', code);
      if (state) dest.searchParams.set('state', state);
      return new Response(null, { status: 302, headers: { location: dest.toString() } });
    }

    return new Response(null, { status: 405, headers: { allow: 'GET, POST' } });
  }

  // Token Endpoint (authorization_code + refresh_token)
  if (path === '/oauth/token') {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(request) });
    if (request.method !== 'POST') return new Response(null, { status: 405, headers: { allow: 'POST' } });
    const raw = await limitedText(request, 16_384);
    const contentType = request.headers.get('content-type')?.split(';')[0]?.trim();
    const params = contentType === 'application/json'
      ? new URLSearchParams(Object.entries(z.record(z.string(), z.string()).parse(JSON.parse(raw))))
      : new URLSearchParams(raw);

    let clientId = params.get('client_id') ?? '';
    const basicAuth = request.headers.get('authorization');
    if (!clientId && basicAuth?.startsWith('Basic ')) {
      const decoded = Buffer.from(basicAuth.slice(6), 'base64').toString('utf8');
      clientId = decoded.split(':')[0] ?? '';
    }
    const grantType = params.get('grant_type');

    if (grantType === 'authorization_code') {
      const code = params.get('code') ?? '';
      const redirectUri = params.get('redirect_uri') ?? '';
      const codeVerifier = params.get('code_verifier') ?? '';
      if (!code || !redirectUri || !codeVerifier || !clientId) {
        return Response.json({ error: 'invalid_request' }, { status: 400, headers: corsHeaders(request) });
      }
      const record = store.consumeOAuthCode(sha256Hex(code));
      if (!record || record.clientId !== clientId || record.redirectUri !== redirectUri) {
        return Response.json({ error: 'invalid_grant' }, { status: 400, headers: corsHeaders(request) });
      }
      const computedChallenge = createHash('sha256').update(codeVerifier).digest('base64url');
      if (!matchesSecret(computedChallenge, record.codeChallenge)) {
        return Response.json({ error: 'invalid_grant', error_description: 'PKCE verification failed' }, { status: 400, headers: corsHeaders(request) });
      }
      const accessToken = `pwat_${randomBytes(32).toString('base64url')}`;
      const refreshToken = `pwrt_${randomBytes(32).toString('base64url')}`;
      store.storeOAuthTokens(sha256Hex(accessToken), sha256Hex(refreshToken), clientId, 'mcp', ACCESS_TTL_SECONDS * 1000, REFRESH_TTL_MS);
      return Response.json({
        access_token: accessToken,
        token_type: 'Bearer',
        expires_in: ACCESS_TTL_SECONDS,
        refresh_token: refreshToken,
        scope: 'mcp'
      }, { headers: corsHeaders(request) });
    }

    if (grantType === 'refresh_token') {
      const refreshToken = params.get('refresh_token') ?? '';
      if (!refreshToken || !clientId) {
        return Response.json({ error: 'invalid_request' }, { status: 400, headers: corsHeaders(request) });
      }
      const nextAccess = `pwat_${randomBytes(32).toString('base64url')}`;
      const nextRefresh = `pwrt_${randomBytes(32).toString('base64url')}`;
      const rotated = store.rotateOAuthRefreshToken(
        sha256Hex(refreshToken), clientId, sha256Hex(nextAccess), sha256Hex(nextRefresh),
        ACCESS_TTL_SECONDS * 1000, REFRESH_TTL_MS
      );
      if (!rotated) {
        return Response.json({ error: 'invalid_grant' }, { status: 400, headers: corsHeaders(request) });
      }
      return Response.json({
        access_token: nextAccess,
        token_type: 'Bearer',
        expires_in: ACCESS_TTL_SECONDS,
        refresh_token: nextRefresh,
        scope: rotated.scope
      }, { headers: corsHeaders(request) });
    }

    return Response.json({ error: 'unsupported_grant_type' }, { status: 400, headers: corsHeaders(request) });
  }

  return null;
}
