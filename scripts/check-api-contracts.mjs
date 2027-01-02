// Compare the versioned canvas operation list with the daemon registration, and
// the capability registry with everything the product can do.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

import { audit } from './check-capabilities.mjs';

const read = file => readFile(new URL('../' + file, import.meta.url), 'utf8');
const contract = JSON.parse(await read('daemon/internal/server/testdata/canvas-routes.json'));
const source = await read('daemon/internal/server/canvas_routes.go');
const operations = [...source.matchAll(/register\("([A-Z]+)", "([^"]+)", s\.\w+\)/g)].map(match => match[1] + ' ' + match[2]);
assert.deepEqual(operations.sort(), contract.operations.toSorted());
console.log('Canvas contract verified for ' + operations.length + ' canonical operations.');

const host = await read('daemon/internal/bootstrap/control.go');
const flutter = await read('app/lib/core/api.dart');
const { registry, errors } = await audit();
const replace = registry.capabilities.find(c => c.id === 'library.replace');
assert.equal(replace?.effect, 'human', 'library.replace');
for (const suffix of ['status', 'preflight', 'start', 'cleanup', 'quiesced']) {
  const route = '/api/upgrade/' + (suffix === 'quiesced' ? '{id}/' : '') + suffix;
  const operation = (suffix === 'status' ? 'GET ' : 'POST ') + route;
  assert.ok(host.includes(operation), operation);
  assert.ok(flutter.includes(suffix === 'quiesced' ? '/quiesced' : route), route);
  if (suffix === 'quiesced') assert.ok(registry.internal.routes[operation], operation);
  else if (suffix !== 'status') assert.ok(replace.routes.includes(operation), operation);
}

assert.deepEqual(errors, [], 'classify these in agent/src/tool-registry/capabilities.json');
console.log('Capabilities verified: ' + registry.capabilities.length + ' definitions cover every tool, changing route and canvas action.');
