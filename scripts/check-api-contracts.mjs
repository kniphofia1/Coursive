// Compare the versioned canvas operation list with the daemon registration.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const read = file => readFile(new URL('../' + file, import.meta.url), 'utf8');
const contract = JSON.parse(await read('daemon/internal/server/testdata/canvas-routes.json'));
const source = await read('daemon/internal/server/canvas_routes.go');
const operations = {shared: [], lectureOnly: []};
for (const match of source.matchAll(/register\("([A-Z]+)", "([^"]+)", s\.\w+, (true|false)\)/g)) {
  operations[match[3] === 'true' ? 'lectureOnly' : 'shared'].push(match[1] + ' ' + match[2]);
}
for (const family of Object.keys(operations)) {
  assert.deepEqual(operations[family].sort(), contract[family].toSorted(), family);
}
console.log('Canvas contract verified for ' + (operations.shared.length + operations.lectureOnly.length) + ' canonical operations.');

const host = await read('daemon/internal/bootstrap/control.go');
const node = await read('agent/src/daemon.mjs');
const flutter = await read('app/lib/core/api.dart');
for (const suffix of ['status', 'preflight', 'start', 'cleanup', 'quiesced']) {
  const route = '/api/upgrade/' + (suffix === 'quiesced' ? '{id}/' : '') + suffix;
  assert.ok(host.includes((suffix === 'status' ? 'GET ' : 'POST ') + route), route);
  for (const client of [node, flutter]) {
    assert.ok(client.includes(suffix === 'quiesced' ? '/quiesced' : route), route);
  }
}
