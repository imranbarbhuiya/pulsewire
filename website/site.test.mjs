import { beforeAll, expect, test } from 'bun:test';
import { join } from 'node:path';
import { build, policyHTML } from './build.mjs';
import { amplitude, end, jump, sample, stops } from './public/day.js';

const output = path => Bun.file(join(import.meta.dir, 'dist', path));
const origin = 'https://getpulsewire.com';
let serve;
const request = (path, init) => serve(new Request(origin + path, init));

beforeAll(async () => {
  await build();
  ({ serve } = await import('./serve.mjs'));
}, 45_000);

test('policy rendering preserves headings and contact links and escapes markup', () => {
  const html = policyHTML('# Policy\n\n## Contact\n\nimranbarbhuiya.fsd@gmail.com\n\n<script>alert(1)</script> & more');
  expect(html).toContain('<h1>Policy</h1>');
  expect(html).toContain('<h2>Contact</h2>');
  expect(html).toContain('mailto:imranbarbhuiya.fsd@gmail.com');
  expect(html).toContain('&lt;script&gt;alert(1)&lt;/script&gt; &amp; more');
  expect(html).not.toContain('<script');
});

test('the published policy includes the full app policy and website disclosure', async () => {
  const privacy = request('/privacy');
  expect(privacy.status).toBe(308);
  expect(privacy.headers.get('Location')).toBe('/privacy/');
  const page = request('/privacy/');
  expect(page.status).toBe(200);
  const html = await page.text();
  const policy = await Bun.file(join(import.meta.dir, '..', 'PRIVACY.md')).text();
  expect(html).toContain(policyHTML(policy));
  expect(html).toContain('<h2>This website</h2>');
});

test('all local pages, fragments, controls and media resolve from the built site', async () => {
  for (const path of ['/', '/privacy/', '/404.html']) {
    const html = await request(path).text();
    if (path !== '/404.html') expect(html).toContain('<link rel="canonical" href="' + origin + path + '">');
    const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
    expect(new Set(ids).size).toBe(ids.length);
    for (const [, id] of html.matchAll(/(?:aria-controls|aria-labelledby|aria-describedby|data-open)="([^"]+)"/g)) {
      expect(ids).toContain(id);
    }
    for (const [, attribute, value] of html.matchAll(/\b(src|href|poster)="([^"]+)"/g)) {
      const url = new URL(value, origin + path);
      if (attribute === 'href' && url.origin !== origin) continue;
      expect(url.origin).toBe(origin);
      const target = request(url.pathname);
      expect(target.status, value).toBe(200);
      if (url.hash) expect(await target.text()).toContain('id="' + url.hash.slice(1) + '"');
    }
  }
  for (const file of [
    ...stops.flatMap(index => [sample(index).phase + '.webp', sample(index).phase + '-sm.webp']),
    'today.png', 'sleep.png', 'fitness.png', 'insights.png', 'tour.mp4', 'pulsewire.jpg',
  ]) {
    expect(output('assets/' + file).size, file).toBeGreaterThan(10_000);
  }
});

test('privacy Easter eggs expose accessible status and reduced-motion hooks', async () => {
  const html = await request('/').text();
  expect(html).toContain('id="quiet-egg" role="status" aria-live="polite"');
  expect(html).toContain('id="egg-toast" role="status" aria-live="polite"');
  expect(html).toContain('id="privacy-lock" type="button" aria-label="Privacy status"');
  const script = await Bun.file(join(import.meta.dir, 'public', 'site.js')).text();
  const styles = await Bun.file(join(import.meta.dir, 'public', 'site.css')).text();
  expect(script).toContain('const keyboardActivation = event.detail === 0;');
  expect(script).toContain("showEgg('vault', 'Local vault sealed. Nothing left this iPhone.')");
  expect(styles).toContain('@media (prefers-reduced-motion: reduce)');
});

test('sample day visits each phase, wraps at midnight and has valid values at every step', () => {
  expect(stops.map(index => sample(index).phase)).toEqual(['sleep', 'wake', 'run', 'rest']);
  expect(sample(0)).toEqual(sample(end));
  expect(sample(64)).toMatchObject({ time: '4:00 PM', bpm: 148, value: '10.3', name: 'Strain' });
  expect(jump(0, -1)).toBe(stops.at(-1));
  expect(jump(end, 1)).toBe(stops[1]);
  for (const [i, stop] of stops.entries()) {
    expect(jump(stop, 1)).toBe(stops[(i + 1) % stops.length]);
    expect(jump(stop, -1)).toBe(stops.at(i - 1));
  }
  for (let i = 0; i <= end; i++) {
    const point = sample(i);
    expect(point.bpm).toBeGreaterThan(0);
    expect(point.filled).toBeWithin(0, 101);
    expect(amplitude(i / end)).toBeWithin(0, 38);
  }
});

test('the server keeps its policy headers and rejects unknown files and unsupported methods', () => {
  const home = request('/');
  expect(home.headers.get('Content-Security-Policy')).toContain("script-src 'self'");
  expect(home.headers.get('Referrer-Policy')).toBe('no-referrer');
  for (const path of ['/missing', '/assets', '/_headers', '/assets/../build.mjs']) {
    const missing = request(path);
    expect(missing.status).toBe(404);
    expect(missing.headers.get('X-Content-Type-Options')).toBe('nosniff');
  }
  expect(request('/', { method: 'POST' }).status).toBe(405);
});

test('the video supports HEAD, seeking from either end, and unsatisfiable ranges', async () => {
  const path = '/assets/tour.mp4';
  const video = output('assets/tour.mp4');
  const head = request(path, { method: 'HEAD' });
  expect(head.status).toBe(200);
  expect(head.headers.get('Accept-Ranges')).toBe('bytes');
  expect(head.headers.get('Content-Length')).toBe(String(video.size));
  expect(head.body).toBeNull();
  for (const [range, start] of [['0-31', 0], ['-32', video.size - 32], [video.size - 32 + '-', video.size - 32]]) {
    const response = request(path, { headers: { Range: 'bytes=' + range } });
    expect(response.status).toBe(206);
    expect(response.headers.get('Content-Range')).toBe('bytes ' + start + '-' + (start + 31) + '/' + video.size);
    expect(await response.bytes()).toEqual(await video.slice(start, start + 32).bytes());
  }
  for (const range of ['-0', '8-4', video.size + '-', 'bad']) {
    const response = request(path, { headers: { Range: 'bytes=' + range } });
    expect(response.status).toBe(416);
    expect(response.headers.get('Content-Range')).toBe('bytes */' + video.size);
  }
});
