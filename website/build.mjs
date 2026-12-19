import { cp, mkdir, rm } from 'node:fs/promises';
import { join } from 'node:path';

// These are the public sample screens and silent clip in the project README.
// Pin bytes as well as asset IDs. Browsers only contact the site serving the page.
const media = {
  'today.png':    ['97efee6c-f8a3-4077-827d-72e036586057', 'bb3b6d537311a87497ac65e7428107b9d9969181e5a23f67658b78dae3f50491'],
  'sleep.png':    ['18531059-266f-4d3d-93eb-fa1ac0d52eb6', '4c559530ef31cb920a3e7a7724b89a583185084775c9206735b0ac89a4d93505'],
  'fitness.png':  ['50a21dc8-555c-4613-a05c-281a34038b87', '83c5b5052f51f2c4230aabe0c7495bcd28315b668a3579e82a3bf04bd3e03f53'],
  'insights.png': ['1ed4af86-ee1d-4653-b53a-fa265059edda', '4a60ece6e85389dfcbada985ba7e6616b9120e3ca6cc5fe932c998cd894cb466'],
  'tour.mp4':     ['985450e9-a301-4bd9-ae9c-a5326e762859', 'a30791b5abe2ee3480b69bf616af2f36ce026a61c33f4d954d051a909aae6d63']
};

async function verifiedMedia(name, [id, digest]) {
  const file = Bun.file(join(import.meta.dir, '.cache', name));
  const valid = bytes => new Bun.CryptoHasher('sha256').update(bytes).digest('hex') === digest;
  if (await file.exists() && valid(await file.bytes())) return file;
  const response = await fetch(`https://github.com/user-attachments/assets/${id}`, {
    signal: AbortSignal.timeout(30000)
  });
  if (!response.ok) throw new Error(`Cannot download ${name} (HTTP ${response.status})`);
  const bytes = await response.bytes();
  if (!valid(bytes)) throw new Error(`Unexpected content for ${name}. Verify the published sample before updating its checksum.`);
  await Bun.write(file, bytes);
  return file;
}

export function policyHTML(markdown) {
  // PRIVACY.md is also bundled by the iPhone app. Keep both views on the same headings and paragraphs.
  return markdown.trim().split(/\r?\n\s*\r?\n/).map(block => {
    const [, hashes, text] = /^(?:(#{1,2}) )?([\s\S]+)$/.exec(block);
    const tag = hashes ? `h${hashes.length}` : 'p';
    const html = Bun.escapeHTML(text).replace(/imranbarbhuiya\.fsd@gmail\.com/g, '<a href="mailto:$&">$&</a>');
    return `<${tag}>${html}</${tag}>`;
  }).join('\n');
}

export async function build() {
  const root = import.meta.dir;
  const out = join(root, 'dist');
  await mkdir(join(root, '.cache'), { recursive: true });
  const files = await Promise.all(Object.entries(media).map(async ([name, entry]) => [name, await verifiedMedia(name, entry)]));
  const policy = await Bun.file(join(root, '..', 'PRIVACY.md')).text();
  const template = await Bun.file(join(root, 'privacy.html')).text();
  await rm(out, { recursive: true, force: true });
  await cp(join(root, 'public'), out, { recursive: true });
  await Promise.all(files.map(([name, file]) => Bun.write(join(out, 'assets', name), file)));
  await Bun.write(join(out, 'privacy', 'index.html'), template.replace('<!-- policy -->', () => policyHTML(policy)));
}

if (import.meta.main) {
  await build();
  console.log('Built getpulsewire.com in website/dist');
}
