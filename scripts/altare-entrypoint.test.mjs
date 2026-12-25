// Startup contract for the Altare image variant. These run the real entrypoint
// against throwaway directories, with poisoned setpriv/su/gosu/sudo binaries on
// PATH: if it ever tried to switch user or group again, the poisoned stub would
// fail the run instead of silently starting.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';

const root = resolve(import.meta.dirname, '..');
const entrypoint = join(root, 'docker-entrypoint.altare.sh');
const dockerfile = join(root, 'Dockerfile.altare');
const HEX_KEY = 'a'.repeat(64);

function sandbox(t) {
  const dir = mkdtempSync(join(tmpdir(), 'altare-entrypoint-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  // Poison the privilege-switching tools. A call can only fail the test.
  const bin = join(dir, 'bin');
  mkdirSync(bin);
  const calls = join(dir, 'calls');
  for (const name of ['setpriv', 'su', 'gosu', 'sudo', 'chown']) {
    writeFileSync(join(bin, name), `#!/bin/sh\necho "${name} $*" >> ${calls}\nexit 97\n`, { mode: 0o755 });
  }
  // Only `id` is faked, and only for the root case, so the non-root path runs
  // the real syscall.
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
  assert.match(result.stderr, /altare-entrypoint: uid=\d+ gid=\d+/);
});

test('creates a missing data directory and starts as the current unprivileged user', (t) => {
  const { dir, run } = sandbox(t);
  const dbPath = join(dir, 'nested', 'data', 'freeapi.db');
  const result = run(
    [process.execPath, '-e', 'process.stdout.write(String(process.getuid()))'],
    { FREEAPI_DB_PATH: dbPath },
  );
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout.trim(), String(process.getuid()));
  assert.ok(existsSync(join(dir, 'nested', 'data')), 'data directory was not created');
  assert.notEqual(process.getuid(), 0, 'this test must run unprivileged');
});

test('refuses to start as root', (t) => {
  const { stubId, run, called } = sandbox(t);
  stubId(0);
  const result = run([process.execPath, '-e', 'console.log("should-not-run")']);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /refusing to start as root/);
  assert.doesNotMatch(result.stdout, /should-not-run/);
  assert.equal(called(), '');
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
  assert.match(result.stderr, /uid 1000/);
  assert.match(result.stderr, /never chowns a mounted volume/);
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

  const forbidden = [/\bsetpriv\b/, /\bgosu\b/, /\bsudo\b/, /\bsu\s/, /\bchown\b/];
  for (const line of commands) {
    for (const pattern of forbidden) {
      assert.ok(!pattern.test(line), `entrypoint must not use ${pattern}: ${line}`);
    }
  }
});

test('Dockerfile.altare runs as node, has no setpriv and persists the DB in /data', () => {
  const source = readFileSync(dockerfile, 'utf8');
  const instructions = source
    .split('\n')
    .filter((line) => !line.trim().startsWith('#'))
    .join('\n');

  assert.match(instructions, /^USER node$/m, 'runtime stage must use USER node');
  assert.doesNotMatch(instructions, /USER root/);
  assert.doesNotMatch(instructions, /setpriv\s+--/, 'image must not invoke setpriv');
  assert.doesNotMatch(instructions, /apt-get|gosu|supervisord/);
  assert.match(instructions, /FREEAPI_DB_PATH=\/data\/freeapi\.db/);
  assert.match(instructions, /HOST=0\.0\.0\.0/);
  assert.match(instructions, /PORT=3001/);
  assert.match(instructions, /EXPOSE 3001/);
  assert.match(instructions, /docker-entrypoint\.altare\.sh/);
  assert.match(instructions, /rm -f \/bin\/setpriv \/bin\/su/, 'image must remove the busybox user-switching applets');
  assert.match(instructions, /CMD \["node", "server\/dist\/index\.js"\]/);
});
