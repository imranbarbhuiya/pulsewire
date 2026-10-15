import { readFile } from 'node:fs/promises';
import { neon } from '@neondatabase/serverless';

const url = process.env.DATABASE_URL;
if (!url) throw new Error('Set DATABASE_URL to your Neon PostgreSQL connection string');
await neon(url).query(await readFile(new URL('./schema.sql', import.meta.url), 'utf8'));
console.log('Pulsewire schema installed');
