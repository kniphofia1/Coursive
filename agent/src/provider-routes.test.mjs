import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';

// A blank compatible endpoint used to post to /providers/, which matched no
// route and came back as a bare "not found". The id must reach validation.
async function startHost(t) {
  const dir = await mkdtemp(join(tmpdir(), 'coursive-provider-'));
  const token = 'provider-route-test';
  await writeFile(join(dir, 'models-dev.json'), JSON.stringify({ fixture: { id: 'fixture', models: {} } }));
  const child = spawn(process.execPath, [new URL('./host.mjs', import.meta.url).pathname], {
    env: {
      ...process.env, HOME: dir, USERPROFILE: dir, AGENT_DATA_DIR: dir, LIBRARY_ROOT: dir,
      AGENT_DISABLE_AGY_CLI: '1', COURSIVE_TOKEN: token,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const exited = new Promise(resolve => child.once('close', resolve));
  t.after(async () => {
    child.kill();
    await exited;
    await rm(dir, { recursive: true, force: true });
  });
  const port = await new Promise((resolve, reject) => {
    let out = '';
    child.stdout.on('data', (chunk) => {
      out += chunk;
      const ready = /AGENT_READY (\d+)/.exec(out);
      if (ready) resolve(Number(ready[1]));
    });
    child.once('exit', (code) => reject(new Error(`host exited with ${code}`)));
  });
  const call = (method, path, body) =>
    fetch(`http://127.0.0.1:${port}${path}`, {
      method,
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  return { call, dir };
}

test('an empty provider id reports the rule instead of not found', async (t) => {
  const { call } = await startHost(t);
  const res = await call('PUT', '/providers/', {});
  assert.equal(res.status, 400);
  assert.match((await res.json()).error, /ID/);
});

test('a provider id with a slash is refused by the same rule', async (t) => {
  const { call } = await startHost(t);
  const res = await call('PUT', '/providers/bad%2Fid', { base_url: 'https://example.test/v1', api: 'openai-completions', api_key: 'k', models: [{ id: 'm' }] });
  assert.equal(res.status, 400);
  assert.match((await res.json()).error, /ID/);
});

test('a named provider still saves', async (t) => {
  const { call, dir } = await startHost(t);
  const res = await call('PUT', '/providers/demo', {
    base_url: 'https://example.test/v1',
    api: 'openai-completions',
    api_key: 'k',
    models: [{ id: 'demo-model' }],
  });
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.ok(body.providers.some((p) => p.id === 'demo' && p.custom === true));
  const saved = JSON.parse(await readFile(join(dir, 'models.json'), 'utf8'));
  assert.equal(saved.providers.demo.baseUrl, 'https://example.test/v1');
});
