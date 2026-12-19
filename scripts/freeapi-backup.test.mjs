// Backup/restore pipeline tests. They run the real shell scripts against a
// throwaway directory and a local Dropbox API double, so the encryption,
// rotation, upload and restore paths are exercised without any account.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync, spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { mkdtempSync, writeFileSync, readFileSync, readdirSync, mkdirSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';

const here = dirname(fileURLToPath(import.meta.url));
const backupScript = join(here, 'freeapi-backup.sh');
const restoreScript = join(here, 'freeapi-restore.sh');
const passphrase = 'test-passphrase-0123456789';

function sandbox() {
  const root = mkdtempSync(join(tmpdir(), 'freeapi-backup-test-'));
  const env = join(root, '.env');
  const db = join(root, 'freeapi.db');
  const local = join(root, 'backups');
  writeFileSync(env, 'ENCRYPTION_KEY=' + 'a'.repeat(64) + '\nPORT=3001\n', { mode: 0o600 });
  writeFileSync(db, randomBytes(4096));
  return { root, env, db, local };
}

function run(script, args, extraEnv) {
  const env = {
    ...process.env,
    BACKUP_ENV_FILE: '/nonexistent',
    ENV_FILE: extraEnv.env,
    BACKUP_DB_FILE: extraEnv.db,
    BACKUP_PASSPHRASE: passphrase,
    BACKUP_LOCAL_DIR: extraEnv.local,
    BACKUP_MODE: extraEnv.BACKUP_MODE ?? 'local',
    ...(extraEnv.env ?? {}),
  };
  for (const k of Object.keys(env)) if (env[k] === undefined) delete env[k];
  return spawnSync('bash', [script, ...args], { encoding: 'utf8', env });
}

// spawnSync blocks the event loop, which starves the in-process mock server;
// this variant lets the server answer while the script runs.
function runAsync(script, args, extraEnv) {
  const env = {
    ...process.env,
    BACKUP_ENV_FILE: '/nonexistent',
    ENV_FILE: extraEnv.env,
    BACKUP_DB_FILE: extraEnv.db,
    BACKUP_PASSPHRASE: passphrase,
    BACKUP_LOCAL_DIR: extraEnv.local,
    BACKUP_MODE: extraEnv.BACKUP_MODE ?? 'local',
    ...(extraEnv.env ?? {}),
  };
  for (const k of Object.keys(env)) if (env[k] === undefined) delete env[k];
  return new Promise((resolve) => {
    const child = spawn('bash', [script, ...args], { env });
    let stdout = '', stderr = '';
    child.stdout.on('data', (c) => (stdout += c));
    child.stderr.on('data', (c) => (stderr += c));
    child.on('close', (status) => resolve({ status, stdout, stderr }));
  });
}

function decrypt(file, out) {
  const r = spawnSync('openssl', ['enc', '-d', '-aes-256-cbc', '-pbkdf2', '-iter', '300000',
    '-in', file, '-out', out, '-pass', `env:BACKUP_PASSPHRASE`], {
    encoding: 'utf8', env: { ...process.env, BACKUP_PASSPHRASE: passphrase },
  });
  assert.equal(r.status, 0, r.stderr);
}

test('local backup encrypts a consistent archive with database and config', () => {
  const s = sandbox();
  const r = run(backupScript, [], s);
  assert.equal(r.status, 0, r.stderr);
  const files = readdirSync(s.local).filter((f) => f.endsWith('.tar.gz.enc'));
  assert.equal(files.length, 1);
  assert.ok(existsSync(join(s.local, files[0] + '.sha256')));

  const out = join(s.root, 'out');
  mkdirSync(out);
  decrypt(join(s.local, files[0]), join(out, 'payload.tar.gz'));
  const tar = spawnSync('tar', ['tzf', join(out, 'payload.tar.gz')], { encoding: 'utf8' });
  assert.match(tar.stdout, /\.\/data\/freeapi\.db/);
  assert.match(tar.stdout, /\.\/config\/\.env/);
  assert.match(tar.stdout, /\.\/MANIFEST\.txt/);

  const x = spawnSync('tar', ['xzf', join(out, 'payload.tar.gz'), '-C', out], { encoding: 'utf8' });
  assert.equal(x.status, 0, x.stderr);
  assert.deepEqual(readFileSync(join(out, 'data/freeapi.db')), readFileSync(s.db));
  const manifest = readFileSync(join(out, 'MANIFEST.txt'), 'utf8');
  assert.match(manifest, /db_sha256=[0-9a-f]{64}/);
  assert.match(manifest, /app_commit=/);
});

test('rotation keeps only the configured number of daily backups', () => {
  const s = sandbox();
  for (let i = 0; i < 8; i++) {
    const r = run(backupScript, [], { ...s, env: { BACKUP_KEEP_DAILY: '7' } });
    assert.equal(r.status, 0, r.stderr);
    if (i < 7) spawnSync('sleep', ['1.05']);
  }
  const files = readdirSync(s.local).filter((f) => f.endsWith('.tar.gz.enc')).sort();
  assert.equal(files.length, 7, files.join(','));
});

test('a wrong passphrase fails loudly instead of producing a broken upload', () => {
  const s = sandbox();
  const r = run(backupScript, [], { ...s, env: { BACKUP_PASSPHRASE: 'short' } });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /at least 16 characters/);
});

test('Dropbox upload, verification and pruning work against the API contract', async () => {
  const s = sandbox();
  const store = new Map();
  const calls = [];

  const server = createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      calls.push(req.url);
      const json = (o) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(o)); };

      if (req.url === '/oauth2/token') return json({ access_token: 'mock-token', expires_in: 14400 });
      if (req.url === '/2/files/upload') {
        const arg = JSON.parse(req.headers['dropbox-api-arg']);
        store.set(arg.path, body);
        return json({ size: body.length, path_display: arg.path });
      }
      if (req.url === '/2/files/get_metadata') {
        const { path } = JSON.parse(body.toString());
        const file = store.get(path);
        if (!file) { res.writeHead(409); return res.end(JSON.stringify({ error_summary: 'path/not_found/..' })); }
        return json({ size: file.length, path_display: path });
      }
      if (req.url === '/2/files/list_folder') {
        const { path } = JSON.parse(body.toString());
        const entries = [...store.entries()]
          .filter(([p]) => p.startsWith(path + '/') && !p.slice(path.length + 1).includes('/'))
          .map(([p, b]) => ({ '.tag': 'file', name: p.slice(path.length + 1), size: b.length }));
        return json({ entries, has_more: false });
      }
      if (req.url === '/2/files/create_folder_v2') return json({ metadata: {} });
      if (req.url === '/2/files/copy_v2') {
        const { from_path, to_path } = JSON.parse(body.toString());
        store.set(to_path, store.get(from_path));
        return json({ metadata: {} });
      }
      if (req.url === '/2/files/delete_v2') {
        const { path } = JSON.parse(body.toString());
        store.delete(path);
        return json({ metadata: {} });
      }
      res.writeHead(404); res.end('{}');
    });
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  try {
    const r = await runAsync(backupScript, ['--weekly'], {
      ...s,
      BACKUP_MODE: 'dropbox',
      env: {
        DROPBOX_APP_KEY: 'key', DROPBOX_APP_SECRET: 'secret', DROPBOX_REFRESH_TOKEN: 'refresh',
        DROPBOX_API_BASE: base, DROPBOX_CONTENT_BASE: base,
        BACKUP_KEEP_DAILY: '7', BACKUP_KEEP_WEEKLY: '4',
      },
    });
    assert.equal(r.status, 0, r.stderr);
    assert.ok(calls.includes('/2/files/upload'));
    assert.ok(calls.includes('/2/files/get_metadata'));

    const daily = [...store.keys()].filter((p) => p.includes('/daily/') && p.endsWith('.tar.gz.enc'));
    const weekly = [...store.keys()].filter((p) => p.includes('/weekly/') && p.endsWith('.tar.gz.enc'));
    assert.equal(daily.length, 1);
    assert.equal(weekly.length, 1);
    assert.ok(store.has(daily[0] + '.sha256'));
    assert.match(daily[0], /^\/Apps\/FreeLLMAPI-Backups\/daily\/freellmapi-\d{8}-\d{6}\.tar\.gz\.enc$/);

    // The uploaded bytes are the encrypted archive, never a plaintext tar.
    const uploaded = store.get(daily[0]);
    assert.notEqual(uploaded.subarray(0, 2).toString(), '\x1f\x8b');
  } finally {
    server.close();
  }
});

test('restore extracts to a staging directory without touching the source', () => {
  const s = sandbox();
  const b = run(backupScript, [], s);
  assert.equal(b.status, 0, b.stderr);
  const name = readdirSync(s.local).find((f) => f.endsWith('.tar.gz.enc'));
  const target = join(s.root, 'restore-target');

  const r = spawnSync('bash', [restoreScript, '--extract', name, '--target', target], {
    encoding: 'utf8',
    env: { ...process.env, BACKUP_ENV_FILE: '/nonexistent', BACKUP_LOCAL_DIR: s.local, BACKUP_PASSPHRASE: passphrase },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(readFileSync(join(target, 'data/freeapi.db')), readFileSync(s.db));
  assert.match(readFileSync(join(target, 'config/.env'), 'utf8'), /ENCRYPTION_KEY=/);
});

test('restore refuses to promote without --yes', () => {
  const s = sandbox();
  const b = run(backupScript, [], s);
  assert.equal(b.status, 0, b.stderr);
  const name = readdirSync(s.local).find((f) => f.endsWith('.tar.gz.enc'));
  const r = spawnSync('bash', [restoreScript, '--promote', name], {
    encoding: 'utf8',
    env: { ...process.env, BACKUP_ENV_FILE: '/nonexistent', BACKUP_LOCAL_DIR: s.local, BACKUP_PASSPHRASE: passphrase },
  });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /without --yes/);
  rmSync(s.root, { recursive: true, force: true });
});
