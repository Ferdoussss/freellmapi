// Startup contract for the experimental root image variant. These run the real
// entrypoint against throwaway directories with poisoned setpriv/su/gosu/sudo
// and chown binaries on PATH: if it ever tried to switch user, switch group or
// repair ownership, the poisoned stub would fail the run instead of silently
// starting.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';

const root = resolve(import.meta.dirname, '..');
const entrypoint = join(root, 'docker-entrypoint.altare-root.sh');
const dockerfile = join(root, 'Dockerfile.altare-root');
const HEX_KEY = 'b'.repeat(64);

function sandbox(t) {
  const dir = mkdtempSync(join(tmpdir(), 'altare-root-entrypoint-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  const bin = join(dir, 'bin');
  mkdirSync(bin);
  const calls = join(dir, 'calls');
  for (const name of ['setpriv', 'su', 'gosu', 'sudo', 'chown']) {
    writeFileSync(join(bin, name), `#!/bin/sh\necho "${name} $*" >> ${calls}\nexit 97\n`, { mode: 0o755 });
  }
  // Only `id` is faked, and only for the simulated-root case, so every other
  // run exercises the real syscalls.
  const stubId = (uid) => writeFileSync(
    join(bin, 'id'),
    `#!/bin/sh\ncase "$1" in -u) echo ${uid};; -g) echo 0;; *) exec /usr/bin/id "$@";; esac\n`,
    { mode: 0o755 },
  );

  const run = (args = [], env = {}) => spawnSync('/bin/sh', [entrypoint, ...args], {
    encoding: 'utf8',
    env: {
      PATH: `${bin}:/usr/local/bin:/usr/bin:/bin`,
      HOME: dir,
      NODE_ENV: 'production',
      ENCRYPTION_KEY: HEX_KEY,
      FREEAPI_DB_PATH: join(dir, 'data', 'freeapi.db'),
      ...env,
    },
  });
  const called = () => (existsSync(calls) ? readFileSync(calls, 'utf8') : '');
  return { dir, stubId, run, called };
}

test('starts the command without setpriv, su, gosu, sudo or chown', (t) => {
  const { run, called } = sandbox(t);
  const result = run([process.execPath, '-e', 'console.log("server-started")']);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), 'server-started');
  assert.equal(called(), '', 'entrypoint invoked a privilege-switching or chown tool');
  assert.match(result.stderr, /altare-root-entrypoint: uid=\d+ gid=\d+/);
  assert.match(result.stderr, /caps=/, 'entrypoint must report effective capabilities');
});

test('starts as uid 0 when the platform runs it as root, and warns about it', (t) => {
  const { stubId, run, called } = sandbox(t);
  stubId(0);
  const result = run([process.execPath, '-e', 'console.log("server-started")']);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), 'server-started');
  assert.match(result.stderr, /altare-root-entrypoint: uid=0 gid=0/);
  assert.match(result.stderr, /WARNING: the server runs as root \(uid 0\) by design/);
  assert.match(result.stderr, /including the encryption key and the provider credentials/);
  assert.equal(called(), '', 'entrypoint must not switch user or chown when started as root');
});

test('notices a non-root run instead of silently pretending it is root', (t) => {
  const { run } = sandbox(t);
  const result = run([process.execPath, '-e', 'console.log("ok")']);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stderr, /notice: running as uid=\d+ gid=\d+, not root/);
});

test('creates a missing data directory before starting', (t) => {
  const { dir, run } = sandbox(t);
  const dbPath = join(dir, 'nested', 'data', 'freeapi.db');
  const result = run(
    [process.execPath, '-e', 'console.log("ok")'],
    { FREEAPI_DB_PATH: dbPath },
  );
  assert.equal(result.status, 0, result.stderr);
  assert.ok(existsSync(join(dir, 'nested', 'data')), 'data directory was not created');
});

test('fails with an actionable message when /data is not writable, and never repairs ownership', (t) => {
  if (process.getuid() === 0) {
    t.skip('root ignores directory modes');
    return;
  }
  const { dir, run, called } = sandbox(t);
  const dataDir = join(dir, 'readonly-data');
  mkdirSync(dataDir);
  chmodSync(dataDir, 0o555);
  t.after(() => { if (existsSync(dataDir)) chmodSync(dataDir, 0o755); });

  const result = run([process.execPath, '-e', 'console.log("should-not-run")'], {
    FREEAPI_DB_PATH: join(dataDir, 'freeapi.db'),
  });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /not writable by uid=/);
  assert.match(result.stderr, /CapEff: /);
  assert.match(result.stderr, /CAP_DAC_OVERRIDE/);
  assert.match(result.stderr, /never chowns a mounted volume/);
  assert.match(result.stderr, /non-root :altare image/);
  assert.match(result.stderr, /Do not delete the database/);
  assert.doesNotMatch(result.stdout, /should-not-run/);
  assert.equal(called(), '', 'entrypoint tried to run chown');
});

test('fails when the database file itself is not writable instead of deleting it', (t) => {
  if (process.getuid() === 0) {
    t.skip('root ignores file modes');
    return;
  }
  const { dir, run } = sandbox(t);
  const dataDir = join(dir, 'data');
  mkdirSync(dataDir);
  const dbPath = join(dataDir, 'freeapi.db');
  writeFileSync(dbPath, 'existing-database', { mode: 0o400 });
  t.after(() => { if (existsSync(dbPath)) chmodSync(dbPath, 0o600); });

  const result = run([process.execPath, '-e', 'console.log("should-not-run")'], {
    FREEAPI_DB_PATH: dbPath,
  });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /exists but is not writable/);
  assert.equal(readFileSync(dbPath, 'utf8'), 'existing-database');
});

test('checks a configured backup directory and keeps it inside the volume', (t) => {
  const { dir, run } = sandbox(t);
  const goodDir = join(dir, 'data', 'backups');
  const ok = run([process.execPath, '-e', 'console.log("ok")'], {
    FREEAPI_DB_BACKUP_PATH: join(goodDir, 'freeapi.db'),
  });
  assert.equal(ok.status, 0, ok.stderr);
  assert.ok(existsSync(goodDir), 'backup directory was not created');

  if (process.getuid() === 0) return;
  const readOnly = join(dir, 'readonly-backups');
  mkdirSync(readOnly);
  chmodSync(readOnly, 0o555);
  t.after(() => { if (existsSync(readOnly)) chmodSync(readOnly, 0o755); });
  const bad = run([process.execPath, '-e', 'console.log("should-not-run")'], {
    FREEAPI_DB_BACKUP_PATH: join(readOnly, 'freeapi.db'),
  });
  assert.notEqual(bad.status, 0);
  assert.match(bad.stderr, /backup directory .* is not writable/);
});

test('production startup requires a persistent 64-hex ENCRYPTION_KEY', (t) => {
  const { dir, run } = sandbox(t);
  const dbPath = join(dir, 'data', 'freeapi.db');
  const args = [process.execPath, '-e', 'console.log("should-not-run")'];

  const missing = run(args, { FREEAPI_DB_PATH: dbPath, ENCRYPTION_KEY: '' });
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /ENCRYPTION_KEY is not set/);
  assert.match(missing.stderr, /same value across every restart/);

  const short = run(args, { FREEAPI_DB_PATH: dbPath, ENCRYPTION_KEY: 'abc123' });
  assert.notEqual(short.status, 0);
  assert.match(short.stderr, /must be 64 hexadecimal characters/);

  const nonHex = run(args, { FREEAPI_DB_PATH: dbPath, ENCRYPTION_KEY: 'z'.repeat(64) });
  assert.notEqual(nonHex.status, 0);
  assert.match(nonHex.stderr, /non-hexadecimal/);

  const valid = run(args, { FREEAPI_DB_PATH: dbPath, ENCRYPTION_KEY: HEX_KEY });
  assert.equal(valid.status, 0, valid.stderr);
});

test('non-production startup does not require ENCRYPTION_KEY (the key file lives in /data)', (t) => {
  const { dir, run } = sandbox(t);
  const result = run([process.execPath, '-e', 'console.log("ok")'], {
    NODE_ENV: 'development',
    ENCRYPTION_KEY: '',
    FREEAPI_DB_PATH: join(dir, 'data', 'freeapi.db'),
  });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), 'ok');
});

test('entrypoint source contains no runtime privilege switching or chown', () => {
  const commands = readFileSync(entrypoint, 'utf8')
    .split('\n')
    .map((line) => line.trim())
    .filter((line) => line.length > 0 && !line.startsWith('#'));

  const forbidden = [/\bsetpriv\b/, /\bgosu\b/, /\bsudo\b/, /\bsu\s/];
  for (const line of commands) {
    for (const pattern of forbidden) {
      assert.ok(!pattern.test(line), `entrypoint must not use ${pattern}: ${line}`);
    }
    // The capability table names chown for diagnostics; what must not exist is a
    // chown invocation.
    assert.ok(!/^\s*chown\b/.test(line), `entrypoint must not run chown: ${line}`);
    assert.ok(!/[;&|]\s*chown\b/.test(line), `entrypoint must not run chown: ${line}`);
  }
});

test('Dockerfile.altare-root runs as root, ships no privilege tools and persists the DB in /data', () => {
  const source = readFileSync(dockerfile, 'utf8');
  const instructions = source
    .split('\n')
    .filter((line) => !line.trim().startsWith('#'))
    .join('\n');

  assert.match(instructions, /^USER root$/m, 'runtime stage must declare USER root');
  assert.doesNotMatch(instructions, /^USER node$/m, 'the root variant must not switch to node');
  assert.doesNotMatch(instructions, /--chown/, 'the root variant must not rewrite ownership on copy');
  for (const line of instructions.split('\n')) {
    assert.ok(!/^\s*chown\b/.test(line), `root variant must not run chown: ${line}`);
    assert.ok(!/[;&|]\s*chown\b/.test(line), `root variant must not run chown: ${line}`);
  }
  assert.doesNotMatch(instructions, /setpriv\s+--/, 'image must not invoke setpriv');
  assert.doesNotMatch(instructions, /\bapt-get\b|supervisord/);
  for (const line of instructions.split('\n')) {
    assert.ok(!/^\s*gosu\b/.test(line), `root variant must not run gosu: ${line}`);
  }
  assert.match(instructions, /rm -f \/bin\/setpriv \/bin\/su \/bin\/chown/, 'image must remove the user-switching and chown applets');
  assert.match(instructions, /FREEAPI_DB_PATH=\/data\/freeapi\.db/);
  assert.match(instructions, /HOST=0\.0\.0\.0/);
  assert.match(instructions, /PORT=3001/);
  assert.match(instructions, /EXPOSE 3001/);
  assert.match(instructions, /docker-entrypoint\.altare-root\.sh/);
  assert.match(instructions, /CMD \["node", "server\/dist\/index\.js"\]/);
  assert.match(instructions, /process\.getuid\(\) !== 0/, 'build must prove the runtime user is root');
  assert.match(instructions, /command -v "\$tool"/, 'build must prove the privilege tools are absent');
});
