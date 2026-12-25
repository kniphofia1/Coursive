import assert from 'node:assert/strict';
import { once } from 'node:events';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import test from 'node:test';

test('canvas clients send opaque identities as one URL segment', async t => {
  const fixture = JSON.parse(await readFile(new URL('../../daemon/internal/server/testdata/canvas-routes.json', import.meta.url)));
  const seen = [];
  const server = createServer((req, res) => {
    seen.push(req.method + ' ' + req.url);
    req.resume();
    res.writeHead(200, {'Content-Type': 'application/json'}).end('{}');
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  const original = process.env.COURSIVE_URL;
  process.env.COURSIVE_URL = 'http://127.0.0.1:' + server.address().port;
  const client = await import('./daemon.mjs?canvas-route-test');
  if (original === undefined) delete process.env.COURSIVE_URL;
  else process.env.COURSIVE_URL = original;
  await client.readStudyCanvas('lec:week/2');
  await client.saveStudyCanvas('lec:week/2', {});
  await client.api('POST', client.canvasPath('nb:board') + '/context', {});
  await client.readStudyPDFPage('lec:week/2', 'pages.pdf', 2);
  await client.cancelStudyMediaTask('lec:week/2', 'job');
  await client.searchStudySources('lec:week/2', 'exam');
  assert.deepEqual(seen, fixture.clientSamples);
});
