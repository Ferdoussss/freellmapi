// Guards the fork-specific deployment contract: the image name, the
// persistence wiring, the HTTPS front door and the SSE passthrough. Upstream
// rewrites these files regularly, and a silent regression here ships a stack
// that boots but loses its database or publishes plain HTTP.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const read = (name) => readFileSync(new URL(name, `file://${root}`), 'utf8');

const compose = read('docker-compose.yml');
const caddyCompose = read('docker-compose.caddy.yml');
const caddyfile = read('docker/Caddyfile');
const dockerfile = read('Dockerfile');
const dockerignore = read('.dockerignore');
const dockerWorkflow = read('.github/workflows/docker.yml');

test('compose defaults to the fork image and never to upstream latest', () => {
  assert.match(compose, /image:\s*\$\{FREELMAPI_IMAGE:-ghcr\.io\/ferdoussss\/freellmapi:main\}/);
  assert.doesNotMatch(compose, /tashfeenahmed\/freellmapi/);
});

test('compose keeps the database on a named volume', () => {
  assert.match(compose, /freellmapi-data:\/app\/server\/data/);
  assert.match(compose, /^volumes:\s*$/m);
  assert.doesNotMatch(compose, /down -v/, 'compose must not script volume deletion');
});

test('compose binds loopback by default and survives restarts', () => {
  assert.match(compose, /"\$\{HOST_BIND:-127\.0\.0\.1\}:\$\{PORT:-3001\}:3001"/);
  assert.match(compose, /restart:\s*unless-stopped/);
  assert.match(compose, /no-new-privileges:true/);
  assert.match(compose, /\/api\/ping/);
});

test('HTTPS override keeps the app private and trusts exactly one proxy hop', () => {
  assert.match(caddyCompose, /TRUST_PROXY:\s*"1"/);
  assert.match(caddyCompose, /"80:80"/);
  assert.match(caddyCompose, /"443:443"/);
  assert.match(caddyCompose, /condition:\s*service_healthy/);
  assert.doesNotMatch(caddyCompose, /0\.0\.0\.0:\$\{PORT/, 'Caddy is the only public listener');
});

test('Caddy forwards streams unbuffered and sets HSTS', () => {
  assert.match(caddyfile, /flush_interval\s+-1/);
  assert.match(caddyfile, /Strict-Transport-Security/);
  assert.match(caddyfile, /reverse_proxy freellmapi:3001/);
});

test('Dockerfile health check, provenance and non-root runtime are intact', () => {
  assert.match(dockerfile, /HEALTHCHECK[\s\S]*?\/api\/ping/);
  assert.match(dockerfile, /ARG FREELLMAPI_COMMIT_SHA/);
  assert.match(dockerfile, /ENV FREELLMAPI_COMMIT_SHA=\$\{FREELLMAPI_COMMIT_SHA\}/);
  assert.match(dockerfile, /ENTRYPOINT \["\/usr\/local\/bin\/docker-entrypoint\.sh"\]/);
  assert.match(dockerfile, /setpriv --reuid=node/);
  assert.match(dockerfile, /CMD \["node", "server\/dist\/index\.js"\]/);
});

test('build context never carries local secrets or data', () => {
  for (const ignored of ['.env', '*.db', 'server/data', '.encryption-key']) {
    assert.match(dockerignore, new RegExp(`^${ignored.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
  }
});

test('GHCR name is lowercased for this owner', () => {
  const lowercasing = dockerWorkflow.match(/ghcr\.io\/\$\{GITHUB_REPOSITORY_OWNER,,\}\/freellmapi/g) ?? [];
  assert.ok(lowercasing.length >= 3, 'every job that names the image must lowercase the owner');
  assert.doesNotMatch(dockerWorkflow, /ghcr\.io\/\$\{\{\s*github\.repository_owner\s*\}\}/);
});

test('docker workflow builds both architectures on native runners', () => {
  assert.match(dockerWorkflow, /platform:\s*linux\/amd64/);
  assert.match(dockerWorkflow, /platform:\s*linux\/arm64/);
  assert.match(dockerWorkflow, /runs-on:\s*\$\{\{\s*matrix\.runner\s*\}\}/);
  assert.match(dockerWorkflow, /ubuntu-24\.04-arm/);
});

test('publishing is gated to non-PR events and signed with GITHUB_TOKEN only', () => {
  assert.match(dockerWorkflow, /if:\s*github\.event_name != 'pull_request'/);
  assert.match(dockerWorkflow, /push-by-digest=true/);
  assert.match(dockerWorkflow, /type=sha,prefix=sha-/);
  const secrets = [...dockerWorkflow.matchAll(/secrets\.([A-Za-z0-9_]+)/g)].map((m) => m[1]);
  assert.deepEqual([...new Set(secrets)], ['GITHUB_TOKEN']);
});

test('the published manifest is smoke-tested, not just built', () => {
  assert.match(dockerWorkflow, /^\s{2}smoke:/m);
  assert.match(dockerWorkflow, /needs:\s*\[merge\]/);
  assert.match(dockerWorkflow, /imagetools inspect --raw/);
  assert.match(dockerWorkflow, /docker run -d --name smoke/);
  assert.match(dockerWorkflow, /\/api\/ping/);
});

test('no secret material is baked into deployment files', () => {
  for (const [name, body] of Object.entries({ compose, caddyCompose, dockerfile, dockerWorkflow })) {
    assert.doesNotMatch(body, /(gsk_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16})/, name);
    assert.doesNotMatch(body, /ENCRYPTION_KEY\s*[=:]\s*[0-9a-f]{32,}/i, name);
  }
});
