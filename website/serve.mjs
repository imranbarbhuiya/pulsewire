import { readdir } from 'node:fs/promises';
import { join, relative } from 'node:path';

const root = join(import.meta.dir, 'dist');
const entries = await readdir(root, { recursive: true, withFileTypes: true });
const files = new Set(entries.filter(entry => entry.isFile())
  .map(entry => relative(root, join(entry.parentPath, entry.name))));
const rules = await Bun.file(join(root, '_headers')).text();
const headers = new Headers({ 'Cache-Control': 'no-store' });
for (const line of rules.split('/assets/*')[0].split('\n')) {
  const split = line.indexOf(':');
  if (split > 0) headers.set(line.slice(0, split).trim(), line.slice(split + 1).trim());
}

export function serve(request) {
  const responseHeaders = new Headers(headers);
  if (!['GET', 'HEAD'].includes(request.method)) {
    responseHeaders.set('Allow', 'GET, HEAD');
    return new Response(null, { status: 405, headers: responseHeaders });
  }
  const { pathname } = new URL(request.url);
  if (pathname === '/privacy') {
    responseHeaders.set('Location', '/privacy/');
    return new Response(null, { status: 308, headers: responseHeaders });
  }
  const path = pathname.slice(1) + (pathname.endsWith('/') ? 'index.html' : '');
  const found = files.has(path) && !path.startsWith('_');
  const file = Bun.file(join(root, found ? path : '404.html'));
  responseHeaders.set('Content-Type', file.type);
  const range = request.headers.get('Range');
  if (found && path.endsWith('.mp4')) {
    responseHeaders.set('Accept-Ranges', 'bytes');
    if (range && request.method === 'GET') {
      const match = /^bytes=(\d*)-(\d*)$/.exec(range);
      const [, first, last] = match ?? [];
      const start = first ? Number(first) : Math.max(0, file.size - Number(last));
      const end = first && last ? Math.min(Number(last), file.size - 1) : file.size - 1;
      if (!match || start > end) {
        responseHeaders.set('Content-Range', `bytes */${file.size}`);
        return new Response(null, { status: 416, headers: responseHeaders });
      }
      responseHeaders.set('Content-Range', `bytes ${start}-${end}/${file.size}`);
      responseHeaders.set('Content-Length', String(end - start + 1));
      return new Response(file.slice(start, end + 1), { status: 206, headers: responseHeaders });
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
