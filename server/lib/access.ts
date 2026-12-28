import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { dayMs, expiration, isSubset, permissions, type Grant, type GrantRequest, type Permissions } from './permissions.js';
import type { SqlDriver } from './store.js';

const hash = (value: string) => createHash('sha256').update(value).digest('hex');
const opaque = () => randomBytes(32).toString('base64url');
const instant = (value: unknown) => value == null || Number(value) === Number.MAX_SAFE_INTEGER ? null : Number(value);

// A damaged or future-format grant must not block other connections or phone uploads.
function decodePermissions(value: unknown) {
  try {
    const result = permissions.safeParse(JSON.parse(String(value)));
    return result.success ? result.data : null;
  } catch { return null; }
}

export class AccessStore {
  constructor(private readonly sql: SqlDriver) {}

  init(existing: ReadonlySet<string>) {
    this.sql.transaction(() => {
      const ensure = (name: string, statement: string) => {
        if (!existing.has(name)) this.sql.exec(statement);
      };
      ensure('assistant_grants', `CREATE TABLE assistant_grants (
        id TEXT PRIMARY KEY, client_id TEXT NOT NULL, kind TEXT NOT NULL, resource TEXT NOT NULL,
        redirect_host TEXT, permissions TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 1,
        created_at_ms INTEGER NOT NULL, expires_at_ms INTEGER NOT NULL,
        one_use INTEGER NOT NULL, last_used_at_ms INTEGER
      )`);
      ensure('grants_client', 'CREATE INDEX grants_client ON assistant_grants(client_id)');
      ensure('assistant_cursors', `CREATE TABLE assistant_cursors (
        id TEXT PRIMARY KEY, grant_id TEXT NOT NULL, version INTEGER NOT NULL,
        filter TEXT NOT NULL, position TEXT NOT NULL, issued_at_ms INTEGER NOT NULL
      )`);
      ensure('cursors_owner', 'CREATE INDEX cursors_owner ON assistant_cursors(grant_id, issued_at_ms)');
      ensure('spent_refresh', `CREATE TABLE spent_refresh (
        hash TEXT PRIMARY KEY, grant_id TEXT NOT NULL, client_id TEXT NOT NULL, expires_at_ms INTEGER NOT NULL
      )`);
      ensure('spent_refresh_owner', 'CREATE INDEX spent_refresh_owner ON spent_refresh(grant_id)');
      ensure('approval_code', `CREATE TABLE approval_code (
        slot INTEGER PRIMARY KEY CHECK (slot = 1), hash TEXT NOT NULL, expires_at_ms INTEGER NOT NULL
      )`);
      let unscoped = false;
      for (const table of ['oauth_codes', 'oauth_tokens', 'subscriptions']) {
        if (!this.sql.exec('PRAGMA table_info(' + table + ')').some(c => c.name === 'grant_id')) {
          this.sql.exec('ALTER TABLE ' + table + ' ADD COLUMN grant_id TEXT');
          unscoped = true;
        }
        ensure(table + '_grant', 'CREATE INDEX ' + table + '_grant ON ' + table + '(grant_id)');
      }
      if (!unscoped) return;
      // Older credentials and callbacks predate consent. Never infer a grant from their existence.
      this.sql.exec('DELETE FROM oauth_tokens WHERE grant_id IS NULL');
      this.sql.exec('DELETE FROM oauth_codes WHERE grant_id IS NULL');
      this.sql.exec('DELETE FROM subscriptions WHERE grant_id IS NULL');
      this.sql.exec("DELETE FROM deliveries WHERE target <> 'grok' AND NOT EXISTS (SELECT 1 FROM subscriptions WHERE id = target)");
    });
  }

  private create(clientId: string, kind: Grant['kind'], resource: string, redirectHost: string | null, request: GrantRequest) {
    const now = Date.now();
    const id = randomUUID();
    const expiresAt = expiration(request.duration, now);
    this.sql.exec(`INSERT INTO assistant_grants
      (id, client_id, kind, resource, redirect_host, permissions, created_at_ms, expires_at_ms, one_use)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`, id, clientId, kind, resource, redirectHost,
      JSON.stringify(request.permissions), now, expiresAt, Number(request.duration === 'once'));
    return { id, expiresAt };
  }

  createKey(name: string, resource: string, request: GrantRequest) {
    return this.sql.transaction(() => {
      const clientId = 'pw_' + randomUUID().replaceAll('-', '');
      this.sql.exec("INSERT INTO oauth_clients VALUES (?, ?, '[]', ?)", clientId, name, Date.now());
      const { id, expiresAt } = this.create(clientId, 'key', resource, null, request);
      const key = 'pwk_' + opaque();
      // The receiver never stores the cleartext key. Direct credentials have no refresh capability.
      this.saveTokens(id, clientId, key, null, expiresAt, 0);
      return { id, key, expiresAt: instant(expiresAt) };
    });
  }

  createApproval() {
    const code = 'pwa_' + opaque();
    const expiresAt = Date.now() + 5 * 60_000;
    this.sql.exec('INSERT OR REPLACE INTO approval_code VALUES (1, ?, ?)', hash(code), expiresAt);
    return { code, expiresAt };
  }

  approve(clientId: string, redirect: string, challenge: string, resource: string, request: GrantRequest,
    oneTimeCode: string | null) {
    return this.sql.transaction(() => {
      if (oneTimeCode !== null && !this.sql.exec(`DELETE FROM approval_code
        WHERE hash = ? AND expires_at_ms > ? RETURNING slot`, hash(oneTimeCode), Date.now()).length) return null;
      const grant = this.create(clientId, 'oauth', resource, new URL(redirect).host, request);
      const code = opaque();
      this.sql.exec(`INSERT INTO oauth_codes
        (code_hash, client_id, redirect_uri, code_challenge, resource, expires_at_ms, grant_id)
        VALUES (?, ?, ?, ?, ?, ?, ?)`, hash(code), clientId, redirect, challenge, resource,
        Date.now() + 5 * 60_000, grant.id);
      return code;
    });
  }

  private saveTokens(id: string, clientId: string, token: string, refresh: string | null, expiresAt: number, refreshExpires: number) {
    this.sql.exec(`INSERT INTO oauth_tokens
      (access_hash, refresh_hash, client_id, scope, access_expires_at_ms, refresh_expires_at_ms, created_at_ms, grant_id)
      VALUES (?, ?, ?, 'mcp', ?, ?, ?, ?)`, hash(token), hash(refresh ?? opaque()), clientId, expiresAt,
      refreshExpires, Date.now(), id);
  }

  private issue(grant: Grant) {
    const now = Date.now();
    const seconds = Math.min(3600, Math.floor((grant.expiresAt - now) / 1000));
    if (seconds < 1) return null;
    const token = 'pwat_' + opaque();
    const refresh = grant.once ? null : 'pwrt_' + opaque();
    this.saveTokens(grant.id, grant.clientId, token, refresh, now + seconds * 1000,
      refresh ? Math.min(grant.expiresAt, now + 365 * dayMs) : 0);
    return { access_token: token, token_type: 'Bearer', expires_in: seconds, scope: 'mcp',
      ...(refresh ? { refresh_token: refresh } : {}) };
  }

  exchange(clientId: string, code: string, redirect: string, challenge: string, resource: string) {
    return this.sql.transaction(() => {
      const row = this.sql.exec(`DELETE FROM oauth_codes WHERE code_hash = ? AND client_id = ? AND redirect_uri = ?
        AND code_challenge = ? AND resource = ? AND expires_at_ms > ? RETURNING grant_id`,
      hash(code), clientId, redirect, challenge, resource, Date.now())[0];
      const grant = row && this.find(String(row.grant_id));
      return grant?.kind === 'oauth' && grant.clientId === clientId && grant.resource === resource ? this.issue(grant) : null;
    });
  }

  rotate(clientId: string, refresh: string, resource: string) {
    return this.sql.transaction(() => {
      const digest = hash(refresh);
      const now = Date.now();
      const row = this.sql.exec(`DELETE FROM oauth_tokens WHERE refresh_hash = ? AND client_id = ?
        AND refresh_expires_at_ms > ? RETURNING grant_id, refresh_expires_at_ms`, digest, clientId, now)[0];
      if (!row) {
        // Seeing a spent token again means we cannot tell which holder is legitimate.
        const reused = this.sql.exec(`SELECT grant_id FROM spent_refresh
          WHERE hash = ? AND client_id = ? AND expires_at_ms > ?`, digest, clientId, now)[0];
        if (reused) this.remove(String(reused.grant_id));
        return null;
      }
      const grant = this.find(String(row.grant_id));
      if (!grant || grant.kind !== 'oauth' || grant.once || grant.clientId !== clientId || grant.resource !== resource) return null;
      this.sql.exec('INSERT INTO spent_refresh VALUES (?, ?, ?, ?)', digest, grant.id, clientId,
        Math.min(grant.expiresAt, Number(row.refresh_expires_at_ms)));
      return this.issue(grant);
    });
  }

  find(id: string): Grant | null {
    const row = this.sql.exec('SELECT * FROM assistant_grants WHERE id = ? AND expires_at_ms > ?', id, Date.now())[0];
    if (!row || (row.kind !== 'oauth' && row.kind !== 'key')) return null;
    const decoded = decodePermissions(row.permissions);
    if (!decoded) return null;
    return { id, kind: row.kind, resource: String(row.resource), clientId: String(row.client_id),
      permissions: decoded, version: Number(row.version),
      createdAt: Number(row.created_at_ms), expiresAt: Number(row.expires_at_ms), once: Boolean(row.one_use) };
  }

  resolve(token: string, resource: string) {
    const row = this.sql.exec('SELECT client_id, grant_id FROM oauth_tokens WHERE access_hash = ? AND access_expires_at_ms > ?',
      hash(token), Date.now())[0];
    const grant = row && this.find(String(row.grant_id));
    return grant && grant.clientId === row!.client_id && grant.resource === resource ? grant : null;
  }

  // A handler may resume after revocation, replacement, expiry or a racing one-time read.
  active(grant: Grant, token: string, markUsed = false) {
    const current = this.resolve(token, grant.resource);
    if (!current || current.id !== grant.id || current.version !== grant.version) return false;
    if (markUsed) this.sql.exec('UPDATE assistant_grants SET last_used_at_ms = ? WHERE id = ?', Date.now(), grant.id);
    return true;
  }

  consume(grant: Grant) {
    return this.sql.transaction(() => {
      const result = this.sql.exec(`SELECT id FROM assistant_grants WHERE id = ? AND version = ? AND one_use = 1
        AND expires_at_ms > ?`, grant.id, grant.version, Date.now());
      if (result.length !== 1) return false;
      this.remove(grant.id);
      return true;
    });
  }

  list(now: number) {
    return this.sql.exec(`SELECT g.*, c.client_name,
      (SELECT COUNT(*) FROM subscriptions s WHERE s.grant_id = g.id AND s.expires_at_ms > ?) AS subscriptions
      FROM assistant_grants g JOIN oauth_clients c ON c.client_id = g.client_id
      WHERE g.expires_at_ms > ? AND EXISTS
       (SELECT 1 FROM oauth_tokens t WHERE t.grant_id = g.id AND (t.access_expires_at_ms > ? OR t.refresh_expires_at_ms > ?))
      ORDER BY g.created_at_ms DESC, g.id`, now, now, now, now).flatMap(row => {
      const decoded = decodePermissions(row.permissions);
      if (!decoded) return [];
      return [{
        id: String(row.id), version: Number(row.version), clientId: String(row.client_id), name: String(row.client_name),
        kind: String(row.kind), redirectHost: row.redirect_host ?? null,
        permissions: decoded, once: Boolean(row.one_use),
        createdAt: Number(row.created_at_ms), expiresAt: instant(row.expires_at_ms), lastUsedAt: instant(row.last_used_at_ms),
        subscriptions: Number(row.subscriptions)
      }];
    });
  }

  private resetViews(id: string) {
    this.sql.exec('DELETE FROM assistant_cursors WHERE grant_id = ?', id);
    this.sql.exec('DELETE FROM deliveries WHERE target IN (SELECT id FROM subscriptions WHERE grant_id = ?)', id);
    this.sql.exec('DELETE FROM subscriptions WHERE grant_id = ?', id);
  }

  narrow(id: string, version: number, next: Permissions, limitDays?: 7 | 30) {
    return this.sql.transaction(() => {
      const grant = this.find(id);
      if (!grant || grant.version !== version || !isSubset(next, grant.permissions)) return false;
      const expiresAt = limitDays ? Date.now() + limitDays * dayMs : grant.expiresAt;
      if (expiresAt > grant.expiresAt) return false;
      this.sql.exec('UPDATE assistant_grants SET permissions = ?, expires_at_ms = ?, version = version + 1 WHERE id = ?',
        JSON.stringify(next), expiresAt, id);
      this.resetViews(id);
      return true;
    });
  }

  private remove(id: string) {
    this.resetViews(id);
    this.sql.exec('DELETE FROM oauth_codes WHERE grant_id = ?', id);
    this.sql.exec('DELETE FROM oauth_tokens WHERE grant_id = ?', id);
    this.sql.exec('DELETE FROM spent_refresh WHERE grant_id = ?', id);
    this.sql.exec("DELETE FROM oauth_clients WHERE redirect_uris = '[]' AND client_id IN (SELECT client_id FROM assistant_grants WHERE id = ? AND kind = 'key')", id);
    this.sql.exec('DELETE FROM assistant_grants WHERE id = ?', id);
  }

  revoke(id: string) {
    this.sql.transaction(() => this.remove(id));
  }

  removeClient(clientId: string) {
    for (const row of this.sql.exec('SELECT id FROM assistant_grants WHERE client_id = ?', clientId)) {
      this.remove(String(row.id));
    }
  }

  // Cursors must not expose upload sequence numbers or work for a different assistant, selection or grant version.
  wrapCursor(grant: Grant, filter: string, position: string) {
    const id = opaque();
    this.sql.exec('INSERT INTO assistant_cursors VALUES (?, ?, ?, ?, ?, ?)',
      id, grant.id, grant.version, filter, position, Date.now());
    this.sql.exec(`DELETE FROM assistant_cursors WHERE id IN (SELECT id FROM assistant_cursors WHERE grant_id = ?
      ORDER BY issued_at_ms DESC, rowid DESC LIMIT -1 OFFSET 512)`, grant.id);
    return id;
  }

  unwrapCursor(grant: Grant, filter: string, id: string) {
    const row = this.sql.exec('SELECT position FROM assistant_cursors WHERE id = ? AND grant_id = ? AND version = ? AND filter = ?',
      id, grant.id, grant.version, filter)[0];
    if (!row) throw new SyntaxError('Invalid cursor');
    return String(row.position);
  }

  cleanup(now: number) {
    this.sql.exec('DELETE FROM approval_code WHERE expires_at_ms <= ?', now);
    this.sql.exec('DELETE FROM spent_refresh WHERE expires_at_ms <= ?', now);
    this.sql.exec('DELETE FROM oauth_codes WHERE expires_at_ms <= ?', now);
    this.sql.exec('DELETE FROM oauth_tokens WHERE refresh_expires_at_ms <= ? AND access_expires_at_ms <= ?', now, now);
    const old = this.sql.exec(`SELECT id FROM assistant_grants WHERE expires_at_ms <= ? OR
      (NOT EXISTS (SELECT 1 FROM oauth_tokens WHERE grant_id = assistant_grants.id) AND
       NOT EXISTS (SELECT 1 FROM oauth_codes WHERE grant_id = assistant_grants.id))`, now);
    for (const row of old) this.remove(String(row.id));
    this.sql.exec("DELETE FROM oauth_clients WHERE redirect_uris = '[]' AND NOT EXISTS (SELECT 1 FROM assistant_grants WHERE client_id = oauth_clients.client_id)");
    // Dynamic clients that never completed an approval are disposable. Keeping
    // them forever lets unauthenticated registration grow the Durable Object.
    this.sql.exec(`DELETE FROM oauth_clients
      WHERE created_at_ms <= ?
        AND NOT EXISTS (SELECT 1 FROM assistant_grants WHERE client_id = oauth_clients.client_id)
        AND NOT EXISTS (SELECT 1 FROM oauth_codes WHERE client_id = oauth_clients.client_id)
        AND NOT EXISTS (SELECT 1 FROM oauth_tokens WHERE client_id = oauth_clients.client_id)`,
      now - dayMs);
  }
}
