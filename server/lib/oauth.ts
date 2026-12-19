import { createHash } from 'node:crypto';
import type { AuthInfo } from '@modelcontextprotocol/server';
import { z } from 'zod';
import { eventName } from './contracts.js';
import { limitedText, matchesSecret, type Config } from './delivery.js';
import type { Store } from './store.js';

import { authorizePage, permissionForm } from './authorize.js';
import { validOrigin } from './permissions.js';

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

function htmlResponse(html: string, status = 200) {
  return new Response(html, {
    status,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      // OAuth callbacks may redirect again into an app. The form posts to the receiver itself.
      'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
      // A no-referrer form POST can carry an opaque Origin. Keep the owner POST same-origin.
      'referrer-policy': 'same-origin',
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

export function verifyMcpBearer(authHeader: string | null, store: Store, config: Config): AuthInfo | null {
  if (!authHeader?.startsWith('Bearer ')) return null;
  const presented = authHeader.slice(7).trim();
  if (!presented) return null;
  const grant = store.access.resolve(presented, new URL('/api/mcp', config.PUBLIC_URL).href);
  return grant ? { token: presented, clientId: grant.clientId, scopes: ['mcp'] } : null;
}

export async function handleOAuth(request: Request, url: URL, store: Store, config: Config): Promise<Response | null> {
  const origin = new URL(config.PUBLIC_URL).origin;
  const path = url.pathname;

  // Protected Resource Metadata (RFC 9728)
  if (path === '/.well-known/oauth-protected-resource' || path === '/.well-known/oauth-protected-resource/api/mcp') {
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(request) });
    if (request.method !== 'GET') return new Response(null, { status: 405, headers: { allow: 'GET' } });
    return Response.json({
      pulsewire_permissions: 1,
      pulsewire_oauth_ready: Boolean(config.MCP_APPROVAL_TOKEN || config.MANAGEMENT_TOKEN),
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

  // The MCP transport scope cannot authorize data. Only a selection in the owner's POST can.
  if (path === '/oauth/authorize') {
    if (request.method !== 'GET' && request.method !== 'POST') {
      return new Response(null, { status: 405, headers: { allow: 'GET, POST' } });
    }
    const post = request.method === 'POST';
    const reqOrigin = request.headers.get('origin');
    if (post && ((reqOrigin && reqOrigin !== origin) || request.headers.get('sec-fetch-site') === 'cross-site')) {
      return Response.json({ error: 'Origin rejected' }, { status: 403 });
    }
    if (post && request.headers.get('content-type')?.split(';')[0]?.trim() !== 'application/x-www-form-urlencoded') {
      return new Response(null, { status: 415 });
    }
    const form = post ? new URLSearchParams(await limitedText(request, 16_384)) : url.searchParams;
    const clientId = form.get('client_id') ?? '';
    const redirectUri = form.get('redirect_uri') ?? '';
    const codeChallenge = form.get('code_challenge') ?? '';
    const state = form.get('state') ?? '';
    const scope = form.get('scope') ?? 'mcp';
    const resource = form.get('resource') ?? `${origin}/api/mcp`;
    const client = store.getOAuthClient(clientId);
    if (!client || !client.redirectUris.includes(redirectUri) || !isAllowedRedirectUri(redirectUri)) {
      return Response.json({ error: 'invalid_client' }, { status: 400 });
    }
    if ((!post && form.get('response_type') !== 'code') || form.get('code_challenge_method') !== 'S256' ||
        !/^[A-Za-z0-9_-]{43}$/.test(codeChallenge) || state.length > 4096) {
      return Response.json({ error: 'invalid_request' }, { status: 400 });
    }
    if (scope !== 'mcp') return Response.json({ error: 'invalid_scope' }, { status: 400 });
    if (resource !== `${origin}/api/mcp` || form.getAll('resource').length > 1) {
      return Response.json({ error: 'invalid_target' }, { status: 400 });
    }
    const dest = new URL(redirectUri);
    if (state) dest.searchParams.set('state', state);
    if (post && form.get('decision') === 'deny') {
      dest.searchParams.set('error', 'access_denied');
      return new Response(null, { status: 302, headers: { location: dest.href } });
    }
    const render = (error?: string, status = 200) => htmlResponse(authorizePage({
      clientName: client.clientName, clientId, redirectUri, codeChallenge, state, resource, error,
      events: config.MCP_EVENTS_ENABLED === 'true', ready: Boolean(config.MCP_APPROVAL_TOKEN || config.MANAGEMENT_TOKEN)
    }), status);
    if (!config.MCP_APPROVAL_TOKEN && !config.MANAGEMENT_TOKEN) return render('Set MANAGEMENT_TOKEN or a new MCP_APPROVAL_TOKEN on this receiver. Existing shared keys no longer work.', 503);
    if (!post) return render();
    const credential = form.get('token')?.trim() ?? '';
    const approved = Boolean(config.MCP_APPROVAL_TOKEN && matchesSecret(credential, config.MCP_APPROVAL_TOKEN));
    const reject = () => render('Check your approval code or token. Verify the receiver address before trying again.', 401);
    if (!approved && (!config.MANAGEMENT_TOKEN || !/^pwa_[a-zA-Z0-9_-]{43}$/.test(credential))) return reject();
    if (form.get('mode') === 'full' && form.get('confirmFull') !== 'yes') {
      return render('Confirm full access or choose selected data.', 400);
    }
    const selection = permissionForm(form);
    if (!selection || !validOrigin(selection.permissions, config)) {
      return render('Review your selection. Once works only for current scores. Events require an allowed HTTPS callback origin.', 400);
    }
    const code = store.access.approve(clientId, redirectUri, codeChallenge, resource, selection,
      approved ? null : credential);
    if (!code) return reject();
    dest.searchParams.set('code', code);
    return new Response(null, { status: 302, headers: { location: dest.href } });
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

    const resource = params.get('resource') ?? `${origin}/api/mcp`;
    const headers = corsHeaders(request);
    if (resource !== `${origin}/api/mcp` || params.getAll('resource').length > 1) {
      return Response.json({ error: 'invalid_target' }, { status: 400, headers });
    }
    if (params.has('scope') && params.get('scope') !== 'mcp') {
      return Response.json({ error: 'invalid_scope' }, { status: 400, headers });
    }
    if (grantType === 'authorization_code') {
      const code = params.get('code') ?? '';
      const redirectUri = params.get('redirect_uri') ?? '';
      const codeVerifier = params.get('code_verifier') ?? '';
      if (!code || !redirectUri || !/^[A-Za-z0-9._~-]{43,128}$/.test(codeVerifier) || !clientId) {
        return Response.json({ error: 'invalid_request' }, { status: 400, headers });
      }
      const computed = createHash('sha256').update(codeVerifier).digest('base64url');
      const result = store.access.exchange(clientId, code, redirectUri, computed, resource);
      return result ? Response.json(result, { headers }) : Response.json({ error: 'invalid_grant' }, { status: 400, headers });
    }
    if (grantType === 'refresh_token') {
      const refresh = params.get('refresh_token');
      if (!refresh || !clientId) return Response.json({ error: 'invalid_request' }, { status: 400, headers });
      const result = store.access.rotate(clientId, refresh, resource);
      return result ? Response.json(result, { headers }) : Response.json({ error: 'invalid_grant' }, { status: 400, headers });
    }

    return Response.json({ error: 'unsupported_grant_type' }, { status: 400, headers: corsHeaders(request) });
  }

  return null;
}
