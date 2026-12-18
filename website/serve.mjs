import { readdir } from 'node:fs/promises';
import { join } from 'node:path';

const root = join(import.meta.dir, 'dist');
const files = new Set(await readdir(root, { recursive: true }));
const rules = await Bun.file(join(root, '_headers')).text();
const headers = new Headers({ 'Cache-Control': 'no-store' });
for (const line of rules.split('/assets/*')[0].split('\n')) {
  const split = line.indexOf(':');
  if (split > 0) headers.set(line.slice(0, split).trim(), line.slice(split + 1).trim());
}

export function serve(request) {
  if (!['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 405, headers });
  const { pathname } = new URL(request.url);
  if (pathname === '/privacy') return new Response(null, { status: 308, headers: { Location: '/privacy/' } });
  const path = pathname.slice(1) + (pathname.endsWith('/') ? 'index.html' : '');
  const found = files.has(path) && !path.startsWith('_');
  const file = Bun.file(join(root, found ? path : '404.html'));
  const responseHeaders = new Headers(headers);
  responseHeaders.set('Content-Type', file.type);
  const range = request.headers.get('Range');
  if (found && path.endsWith('.mp4')) {
    responseHeaders.set('Accept-Ranges', 'bytes');
    if (range) {
      const match = /^bytes=(\d+)-(\d*)$/.exec(range);
      const start = Number(match?.[1]);
      const end = Math.min(Number(match?.[2] || file.size - 1), file.size - 1);
      if (!match || start > end) {
        responseHeaders.set('Content-Range', `bytes */${file.size}`);
        return new Response(null, { status: 416, headers: responseHeaders });
      }
      responseHeaders.set('Content-Range', `bytes ${start}-${end}/${file.size}`);
      responseHeaders.set('Content-Length', String(end - start + 1));
      return new Response(request.method === 'HEAD' ? null : file.slice(start, end + 1), { status: 206, headers: responseHeaders });
    }
  }
  responseHeaders.set('Content-Length', String(file.size));
  return new Response(request.method === 'HEAD' ? null : file, { status: found ? 200 : 404, headers: responseHeaders });
}

if (import.meta.main) {
  if (!process.env.PORT) throw new Error('Run with portless run --name web.pulsewire bun run dev');
  const server = Bun.serve({ hostname: '127.0.0.1', port: Number(process.env.PORT), fetch: serve });
  console.log(`Serving website/dist on ${server.url}`);
}
