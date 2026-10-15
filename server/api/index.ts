import { waitUntil } from '@vercel/functions';
import { neon } from '@neondatabase/serverless';
import { createApp } from '../lib/app.js';
import { configSchema } from '../lib/delivery.js';
import { Store } from '../lib/store.js';

export default {
  async fetch(request: Request) {
    const result = configSchema.safeParse(process.env);
    if (!result.success) return Response.json({ error: 'Server configuration incomplete' }, { status: 503, headers: { 'cache-control': 'no-store' } });
    const config = result.data;
    const sql = neon(config.DATABASE_URL);
    const store = new Store((query, params) => sql.query(query, params));
    const app = createApp(store, config, task => waitUntil(task.catch(() => undefined)));
    return app(request);
  }
};
