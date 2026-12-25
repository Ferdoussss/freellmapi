/**
 * End-to-end checks for the `altare` image variant's runtime contract, run
 * against the real server process and the real Altare entrypoint.
 *
 * Both restricted-runtime variants are covered: `docker-entrypoint.altare.sh`
 * (uid 1000) and the experimental `docker-entrypoint.altare-root.sh` (uid 0).
 * The container-specific parts (image user, volume ownership, capabilities) are
 * covered by scripts/altare-docker-smoke.sh and
 * scripts/altare-root-docker-smoke.sh; here the process is started exactly the
 * way the image starts it — `sh <entrypoint> node server/...` — as the current
 * user, with its database inside a directory standing in for the mounted /data
 * volume. That is the same code path a restricted runtime takes, minus Docker.
 *
 * Covered: startup without setpriv, startup as an unprivileged user, a writable
 * data directory, SQLite creation and WAL, restart persistence, ENCRYPTION_KEY
 * preservation (both the env key and the local key file), GET /api/ping,
 * /v1/models authentication, chat completions and streaming, and backup and
 * restore with the dumps written inside the data directory.
 */
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { createServer, type Server } from 'node:http';
import { createRequire } from 'node:module';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const require = createRequire(import.meta.url);
const Database = require('better-sqlite3') as new (file: string, opts?: { readonly?: boolean }) => {
  prepare(sql: string): { get(...args: unknown[]): unknown; all(...args: unknown[]): unknown[] };
  pragma(sql: string): unknown;
  close(): void;
};

const root = path.resolve(import.meta.dirname, '../../../..');

/** Same server contract, different startup contract. */
const VARIANTS = [
  {
    name: 'altare (uid 1000)',
    entrypoint: path.join(root, 'docker-entrypoint.altare.sh'),
    logPrefix: 'altare-entrypoint:',
  },
  {
    name: 'altare-root (experimental, uid 0)',
    entrypoint: path.join(root, 'docker-entrypoint.altare-root.sh'),
    logPrefix: 'altare-root-entrypoint:',
  },
];

const ENCRYPTION_KEY = 'f'.repeat(64);
const ADMIN = { email: 'altare@example.com', password: 'altare-e2e-password' };
const MODEL = 'altare-test-model';

interface RunningServer {
  child: ChildProcessWithoutNullStreams;
  port: number;
  stderr(): string;
  stdout(): string;
}

const tempDirs: string[] = [];
const running: ChildProcessWithoutNullStreams[] = [];
let upstream: Server;
let upstreamPort = 0;

function tempDir(prefix: string): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

async function freePort(): Promise<number> {
  const server = createServer();
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as { port: number }).port;
  await new Promise<void>((resolve) => server.close(() => resolve()));
  return port;
}

/** OpenAI-compatible upstream double. It answers health probes and serves both
 *  a plain completion and an SSE stream, so the proxy's real routing code runs. */
function startUpstream(): Promise<number> {
  upstream = createServer((req, res) => {
    let body = '';
    req.on('data', (chunk) => { body += chunk; });
    req.on('end', () => {
      const url = req.url ?? '';
      if (req.method === 'GET' && url.includes('/models')) {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ data: [{ id: MODEL, object: 'model', owned_by: 'altare-test' }] }));
        return;
      }
      if (req.method === 'POST' && url.includes('/chat/completions')) {
        const parsed = JSON.parse(body || '{}') as { stream?: boolean; model?: string };
        if (parsed.stream) {
          res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache' });
          const chunk = (delta: unknown, finish: string | null) => `data: ${JSON.stringify({
            id: 'chatcmpl-altare-stream',
            object: 'chat.completion.chunk',
            created: 1_700_000_000,
            model: MODEL,
            choices: [{ index: 0, delta, finish_reason: finish }],
          })}\n\n`;
          res.write(chunk({ role: 'assistant', content: 'altare-' }, null));
          res.write(chunk({ content: 'stream' }, null));
          res.write(chunk({}, 'stop'));
          res.write('data: [DONE]\n\n');
          res.end();
          return;
        }
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({
          id: 'chatcmpl-altare',
          object: 'chat.completion',
          created: 1_700_000_000,
          model: MODEL,
          choices: [{ index: 0, message: { role: 'assistant', content: 'altare-pong' }, finish_reason: 'stop' }],
          usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 },
        }));
        return;
      }
      res.writeHead(404, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: { message: `unexpected ${req.method} ${url}` } }));
    });
  });
  return new Promise((resolve) => {
    upstream.listen(0, '127.0.0.1', () => resolve((upstream.address() as { port: number }).port));
  });
}

function declarativeConfig(): string {
  return JSON.stringify({
    admin: ADMIN,
    customProviders: [{
      label: 'altare-mock',
      baseUrl: `http://127.0.0.1:${upstreamPort}/v1`,
      apiKey: 'sk-altare-test',
      models: [MODEL],
    }],
  });
}

async function startServer(opts: {
  dataDir: string;
  entrypoint: string;
  env?: Record<string, string>;
}): Promise<RunningServer> {
  const port = await freePort();
  const child = spawn(
    '/bin/sh',
    [opts.entrypoint, process.execPath, '--import', 'tsx', 'server/src/index.ts'],
    {
      cwd: root,
      env: {
        ...process.env,
        NODE_ENV: 'production',
        PORT: String(port),
        HOST: '0.0.0.0',
        FREEAPI_DB_PATH: path.join(opts.dataDir, 'freeapi.db'),
        ENCRYPTION_KEY,
        FREEAPI_CONFIG_JSON: declarativeConfig(),
        CATALOG_SYNC_DISABLED: '1',
        COOLDOWN_PROBE_DISABLED: '1',
        HEALTH_CHECK_INTERVAL_MS: '3600000',
        ...opts.env,
      },
    },
  );
  running.push(child);

  let stderr = '';
  let stdout = '';
  child.stderr.on('data', (chunk) => { stderr += chunk.toString(); });
  child.stdout.on('data', (chunk) => { stdout += chunk.toString(); });

  const deadline = Date.now() + 60_000;
  for (;;) {
    if (child.exitCode !== null) {
      throw new Error(`server exited with ${child.exitCode} before /api/ping\nstdout:\n${stdout}\nstderr:\n${stderr}`);
    }
    try {
      const res = await fetch(`http://127.0.0.1:${port}/api/ping`);
      if (res.ok) break;
    } catch {
      // not listening yet
    }
    if (Date.now() > deadline) {
      throw new Error(`server did not answer /api/ping in time\nstdout:\n${stdout}\nstderr:\n${stderr}`);
    }
    await new Promise((resolve) => setTimeout(resolve, 200));
  }

  return { child, port, stderr: () => stderr, stdout: () => stdout };
}

async function stopServer(server: RunningServer): Promise<void> {
  if (server.child.exitCode !== null) return;
  const exited = new Promise<void>((resolve) => server.child.once('exit', () => resolve()));
  server.child.kill('SIGTERM');
  const timeout = new Promise<void>((resolve) => setTimeout(resolve, 10_000));
  await Promise.race([exited, timeout]);
  if (server.child.exitCode === null) server.child.kill('SIGKILL');
  await exited;
}

function url(server: RunningServer, pathname: string): string {
  return `http://127.0.0.1:${server.port}${pathname}`;
}

function readSetting(dbPath: string, key: string): string {
  const db = new Database(dbPath, { readonly: true });
  try {
    const row = db.prepare('SELECT value FROM settings WHERE key = ?').get(key) as { value: string } | undefined;
    if (!row) throw new Error(`setting ${key} not found`);
    return row.value;
  } finally {
    db.close();
  }
}

function countRequests(dbPath: string): number {
  const db = new Database(dbPath, { readonly: true });
  try {
    return (db.prepare('SELECT COUNT(*) AS n FROM requests').get() as { n: number }).n;
  } finally {
    db.close();
  }
}

/** The request row is written after the response is flushed, so a single read
 *  right after `await chat()` can miss it on a loaded runner. Poll briefly. */
async function waitForRequestCount(dbPath: string, expected: number, timeoutMs = 10_000): Promise<number> {
  const deadline = Date.now() + timeoutMs;
  let count = countRequests(dbPath);
  while (count !== expected && Date.now() < deadline) {
    await new Promise((resolve) => setTimeout(resolve, 25));
    count = countRequests(dbPath);
  }
  return count;
}

async function chat(server: RunningServer, key: string, body: Record<string, unknown> = {}) {
  const res = await fetch(url(server, '/v1/chat/completions'), {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${key}` },
    body: JSON.stringify({ model: MODEL, messages: [{ role: 'user', content: 'ping' }], ...body }),
  });
  return { res, text: await res.text() };
}

async function dashboardToken(server: RunningServer): Promise<string> {
  const res = await fetch(url(server, '/api/auth/login'), {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(ADMIN),
  });
  expect(res.status).toBe(200);
  const body = await res.json() as { token?: string };
  expect(typeof body.token).toBe('string');
  return body.token as string;
}

beforeAll(async () => {
  upstreamPort = await startUpstream();
}, 60_000);

afterAll(async () => {
  for (const child of running) {
    if (child.exitCode === null) child.kill('SIGKILL');
  }
  await new Promise<void>((resolve) => upstream.close(() => resolve()));
  for (const dir of tempDirs) fs.rmSync(dir, { recursive: true, force: true });
});

describe.each(VARIANTS)('$name runtime', ({ entrypoint, logPrefix }) => {
  it('starts without setpriv and keeps SQLite, auth, chat, streaming, backups and restarts working in the data directory', async () => {
    expect(process.getuid?.()).not.toBe(0);
    const dataDir = tempDir('altare-e2e-');
    const dbPath = path.join(dataDir, 'freeapi.db');

    const server = await startServer({ dataDir, entrypoint });
    try {
      // Startup: the entrypoint ran as this user, without a setuid helper.
      expect(server.stderr()).toContain(`${logPrefix} uid=${process.getuid!()}`);
      expect(server.stderr()).not.toMatch(/setpriv|setresgid/);

      // SQLite was created inside the stand-in for /data and is in WAL mode.
      expect(fs.existsSync(dbPath)).toBe(true);
      const db = new Database(dbPath, { readonly: true });
      const journal = db.pragma('journal_mode') as { journal_mode?: string }[];
      expect(journal[0]?.journal_mode).toBe('wal');
      db.close();

      // Health endpoint and proxy authentication.
      const ping = await fetch(url(server, '/api/ping'));
      expect(ping.status).toBe(200);

      const unauthenticated = await fetch(url(server, '/v1/models'));
      expect(unauthenticated.status).toBe(401);
      const unauthorizedChat = await fetch(url(server, '/v1/chat/completions'), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ model: MODEL, messages: [{ role: 'user', content: 'nope' }] }),
      });
      expect(unauthorizedChat.status).toBe(401);

      const apiKey = readSetting(dbPath, 'unified_api_key');
      const models = await fetch(url(server, '/v1/models'), {
        headers: { Authorization: `Bearer ${apiKey}` },
      });
      expect(models.status).toBe(200);
      const modelList = await models.json() as { data?: { id: string }[] };
      expect(modelList.data?.some((entry) => entry.id === MODEL)).toBe(true);

      // Chat completion through the real router to the upstream double.
      const completion = await chat(server, apiKey);
      expect(completion.res.status).toBe(200);
      expect(completion.text).toContain('altare-pong');

      // Streaming.
      const streamed = await chat(server, apiKey, { stream: true });
      expect(streamed.res.status).toBe(200);
      expect(streamed.res.headers.get('content-type')).toContain('text/event-stream');
      expect(streamed.text).toContain('data:');
      expect(streamed.text).toContain('[DONE]');
      expect(streamed.text).toContain('altare-');
      expect(streamed.text).toContain('stream');

      // Backups are written inside the data directory (the mounted /data).
      const token = await dashboardToken(server);
      const created = await fetch(url(server, '/api/backups'), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: JSON.stringify({}),
      });
      expect(created.status).toBe(201);
      const createdBody = await created.json() as { backup: { id: number; filename: string } };
      const backupDir = path.join(dataDir, 'backups');
      expect(fs.existsSync(path.join(backupDir, createdBody.backup.filename))).toBe(true);

      const requestsAtBackup = countRequests(dbPath);
      expect(requestsAtBackup).toBeGreaterThan(0);
      expect((await chat(server, apiKey)).res.status).toBe(200);
      expect((await chat(server, apiKey)).res.status).toBe(200);
      // Wait for both rows before restoring, otherwise a late insert can land in
      // the restored database and change the count the restore is checked against.
      expect(await waitForRequestCount(dbPath, requestsAtBackup + 2)).toBe(requestsAtBackup + 2);

      // Restore rolls the data back to the dump, still inside /data.
      const restored = await fetch(url(server, `/api/backups/${createdBody.backup.id}/restore`), {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}` },
      });
      expect(restored.status).toBe(200);
      expect(countRequests(dbPath)).toBe(requestsAtBackup);

      // The key came from ENCRYPTION_KEY; no local fallback key file was made.
      expect(fs.existsSync(path.join(dataDir, '.encryption-key'))).toBe(false);

      await stopServer(server);

      // Restart: same installation, same key, same data.
      const restarted = await startServer({ dataDir, entrypoint });
      try {
        expect(readSetting(dbPath, 'unified_api_key')).toBe(apiKey);
        expect(countRequests(dbPath)).toBe(requestsAtBackup);
        const afterRestart = await chat(restarted, apiKey);
        expect(afterRestart.res.status).toBe(200);
        expect(afterRestart.text).toContain('altare-pong');
        expect(fs.existsSync(path.join(dataDir, '.encryption-key'))).toBe(false);
      } finally {
        await stopServer(restarted);
      }
    } finally {
      await stopServer(server);
    }
  }, 180_000);

  it('reuses a locally generated encryption key file in the data directory across restarts', async () => {
    const dataDir = tempDir('altare-devkey-');
    const dbPath = path.join(dataDir, 'freeapi.db');
    const keyFile = path.join(dataDir, '.encryption-key');

    // Production boot first: the schema must exist before a dev boot, which
    // verifies migrations instead of running them.
    const seed = await startServer({ dataDir, entrypoint });
    await stopServer(seed);

    const firstDev = await startServer({
      dataDir,
      entrypoint,
      env: { NODE_ENV: 'development', ENCRYPTION_KEY: '' },
    });
    await stopServer(firstDev);
    expect(fs.existsSync(keyFile)).toBe(true);
    const generated = fs.readFileSync(keyFile, 'utf8').trim();
    expect(generated).toMatch(/^[0-9a-f]{64}$/);

    const secondDev = await startServer({
      dataDir,
      entrypoint,
      env: { NODE_ENV: 'development', ENCRYPTION_KEY: '' },
    });
    await stopServer(secondDev);
    expect(fs.readFileSync(keyFile, 'utf8').trim()).toBe(generated);

    // And the production key still decrypts a key written under it: a fresh
    // encrypted value round-trips only with the same key material.
    const db = new Database(dbPath, { readonly: true });
    const row = db.prepare("SELECT value FROM settings WHERE key = 'encryption_key'").get() as { value?: string } | undefined;
    db.close();
    expect(row?.value).toBeUndefined();

    const production = await startServer({ dataDir, entrypoint });
    try {
      const apiKey = readSetting(dbPath, 'unified_api_key');
      const completion = await chat(production, apiKey);
      expect(completion.res.status).toBe(200);
    } finally {
      await stopServer(production);
    }
  }, 180_000);
});
