import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';

test('canvas image fetch stops reading an oversized stream before buffering it all',async()=>{
 const server=createServer((_req,res)=>{res.writeHead(200,{'Content-Type':'image/png'});res.write(Buffer.alloc(64));});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));
 const prior=process.env.COURSIVE_URL;process.env.COURSIVE_URL=`http://127.0.0.1:${server.address().port}`;
 try{
  const {fetchBytes}=await import('./daemon.mjs?bounded-stream-test');
  await assert.rejects(fetchBytes('/image',{maxBytes:32,signal:AbortSignal.timeout(1000)}),/图像超过/);
 }finally{if(prior===undefined)delete process.env.COURSIVE_URL;else process.env.COURSIVE_URL=prior;server.closeAllConnections();await new Promise(r=>server.close(r));}
});

test('host-only routes carry the host key, which child processes do not inherit',async()=>{
 const seen=[];
 const server=createServer((req,res)=>{seen.push([req.method,req.url,req.headers['x-coursive-host-key']??null]);res.writeHead(200,{'Content-Type':'application/json'});res.end('{}');});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));
 const prior=process.env.COURSIVE_URL;process.env.COURSIVE_URL=`http://127.0.0.1:${server.address().port}`;
 process.env.COURSIVE_HOST_KEY='host-fixture';
 try{
  const {api,commitSessionKind,commitTaskIndex,conversationStore,hostApi}=await import('./daemon.mjs?host-key-test');
  assert.equal(process.env.COURSIVE_HOST_KEY,undefined);
  await api('GET','/api/courses');
  await hostApi('POST','/api/plugins/index/tutor/stage',{version:'0.1.0'});
  await commitSessionKind('s',{kind:'chat'});
  await commitTaskIndex(null,'{}');
  const id='device:A/turn?#';
  const path='/api/agent/conversations/device%3AA%2Fturn%3F%23';
  await conversationStore.list();
  await conversationStore.read(id);
  await conversationStore.write(id,{log:'test'});
  await conversationStore.remove(id,'a+b');
  assert.deepEqual(seen,[
   ['GET','/api/courses',null],
   ['POST','/api/plugins/index/tutor/stage','host-fixture'],
   ['PUT','/api/agent/session-metadata/s','host-fixture'],
   ['PUT','/api/agent/task-index','host-fixture'],
   ['GET','/api/agent/conversations','host-fixture'],
   ['GET',path,'host-fixture'],
   ['PUT',path,'host-fixture'],
   ['DELETE',path+'?revision=a%2Bb','host-fixture'],
  ]);
 }finally{delete process.env.COURSIVE_HOST_KEY;if(prior===undefined)delete process.env.COURSIVE_URL;else process.env.COURSIVE_URL=prior;server.closeAllConnections();await new Promise(r=>server.close(r));}
});

test('daemon HTTP failures retain their status across JSON, binary and upload adapters', async t => {
  let status = 409;
  let body = '{"error":"revision conflict"}';
  const server = createServer((req, res) => {
    req.resume();
    res.writeHead(status);
    res.end(body);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const prior = process.env.COURSIVE_URL;
  process.env.COURSIVE_URL = `http://127.0.0.1:${server.address().port}`;
  let client;
  try {
    client = await import('./daemon.mjs?status-contract');
  } finally {
    if (prior === undefined) delete process.env.COURSIVE_URL;
    else process.env.COURSIVE_URL = prior;
  }
  const bytes = Buffer.from('fixture');
  const calls = [
    () => client.get('/health'),
    () => client.fetchBytes('/image'),
    () => client.importLocalVideo('pack', 'clip', bytes),
    () => client.importStudyAsset('lecture', 'asset', bytes),
  ];
  for (const call of calls) {
    await assert.rejects(call(), {status, message: 'revision conflict'});
  }
  status = 502;
  for (const raw of ['<html>proxy detail</html>', 'null', '{"error":{}}', 'x'.repeat(128 * 1024)]) {
    body = raw;
    for (const call of calls) {
      await assert.rejects(call(), err => err.status === 502 && /HTTP 502$/.test(err.message));
    }
  }
});

test('canvas list and unified search clients use canonical ids and the shared query names',async()=>{
 const seen=[];
 const server=createServer((req,res)=>{let body='';req.on('data',c=>body+=c);req.on('end',()=>{seen.push([req.method,req.url,body||null]);res.writeHead(200,{'Content-Type':'application/json'});res.end('{}');});});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));
 const prior=process.env.COURSIVE_URL;process.env.COURSIVE_URL=`http://127.0.0.1:${server.address().port}`;
 try{
  const c=await import('./daemon.mjs?canvas-list-test');
  for (const viewport of [[1,2], [0,0,NaN,2], [0,1,2,3]]) await c.canvasManifest('nb:x',viewport,2048);
  await c.listCanvases({packId:'os',limit:5});
  await c.createCanvas('复习',['os']);
  await c.patchCanvas('lec:a/b',{pinned:true});
  await c.deleteCanvas('nb:x',{onlyEmpty:true});
  await c.unifiedSearch('页表',{canvasId:'lec:a'});
  await c.changeSpace('course:os','moveMaterial',{path:'intro.pdf'});
  await c.unifiedSearch('intro',{folders:true});
  await c.forkCard('nb:x','lec:a','card');
  await c.canvasMemory('nb:x');
  await c.patchCardMemory('nb:x','c/1',{summary:'页表'});
  await c.exportCanvasBundle('nb:x');
  await c.exportCanvasBundle('nb:x', {mode:'private',revision:42,base:'rev'});
  await assert.rejects(c.exportCanvasBundle('nb:x', {mode:'unknown'}), /Unknown bundle mode/);
  await c.exportCanvasBundle('nb:x',{media:true});
  await c.importCanvasBundle(Buffer.from('zip'));
  assert.deepEqual(seen,[
   ['GET','/api/canvases/nb%3Ax/manifest?max_bytes=2048',null],
   ['GET','/api/canvases/nb%3Ax/manifest?max_bytes=2048',null],
   ['GET','/api/canvases/nb%3Ax/manifest?x=0&y=1&w=2&h=3&max_bytes=2048',null],
   ['GET','/api/canvases?pack_id=os&limit=5',null],
   ['POST','/api/canvases','{"title":"复习","pack_ids":["os"]}'],
   ['PATCH','/api/canvases/lec%3Aa%2Fb','{"pinned":true}'],
   ['DELETE','/api/canvases/nb%3Ax?only_empty=1',null],
   ['GET','/api/unified-search?q=%E9%A1%B5%E8%A1%A8&canvas_id=lec%3Aa',null],
   ['POST','/api/spaces/course%3Aos','{"action":"moveMaterial","path":"intro.pdf","confirm":false}'],
   ['GET','/api/unified-search?q=intro&folders=1',null],
   ['POST','/api/canvases/nb%3Ax/fork-card','{"source_canvas_id":"lec:a","source_card_id":"card"}'],
   ['GET','/api/canvases/nb%3Ax/memory',null],
   ['PATCH','/api/canvases/nb%3Ax/memory/cards/c%2F1','{"summary":"页表"}'],
   ['GET','/api/canvases/nb%3Ax/bundle?mode=share',null],
   ['GET','/api/canvases/nb%3Ax/bundle?mode=private&revision=42&base=rev',null],
   ['GET','/api/canvases/nb%3Ax/bundle?mode=archive',null],
   ['POST','/api/canvases/import-bundle','zip'],
  ]);
 }finally{if(prior===undefined)delete process.env.COURSIVE_URL;else process.env.COURSIVE_URL=prior;server.closeAllConnections();await new Promise(r=>server.close(r));}
});

test('parallel scheduled and interactive requests use separate credentials', async t => {
  const server = createServer((req, res) => res.end(JSON.stringify(req.headers.authorization)));
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const env = ['COURSIVE_URL', 'COURSIVE_TOKEN', 'COURSIVE_SCHEDULED_TOKEN'];
  const previous = env.map(key => process.env[key]);
  try {
    process.env.COURSIVE_URL = 'http://127.0.0.1:' + server.address().port;
    process.env.COURSIVE_TOKEN = 'interactive-fixture';
    process.env.COURSIVE_SCHEDULED_TOKEN = 'scheduled-fixture';
    const client = await import('./daemon.mjs?scoped-access-test');
    assert.equal(process.env.COURSIVE_SCHEDULED_TOKEN, undefined);
    const results = await Promise.all([
      client.withScheduledAccess(async () => {
        await new Promise(resolve => setImmediate(resolve));
        return client.get('/api/notes');
      }),
      client.get('/api/notes'),
    ]);
    assert.deepEqual(results, ['Bearer scheduled-fixture', 'Bearer interactive-fixture']);
    const missing = await import('./daemon.mjs?missing-scheduled-test');
    await assert.rejects(missing.withScheduledAccess(() => missing.get('/api/notes')), /credential unavailable/);
  } finally {
    env.forEach((key, i) => {
      if (previous[i] === undefined) delete process.env[key];
      else process.env[key] = previous[i];
    });
  }
});

test('document conversion progress excludes the upload challenge and source pages', async t => {
 const calls = [];
 const server = createServer((req,res) => {
  calls.push([req.method, req.url]);
  res.writeHead(200, {'Content-Type':'application/json'});
  res.end(JSON.stringify({state:'running', review:{challenge:'example'}, result:{pages:[{markdown:'private'}]}}));
 });
 await new Promise(resolve => server.listen(0,'127.0.0.1',resolve));
 t.after(() => new Promise(resolve => server.close(resolve)));
 const prior = process.env.COURSIVE_URL;
 process.env.COURSIVE_URL = `http://127.0.0.1:${server.address().port}`;
 try {
  const {documentParseProgress} = await import('./daemon.mjs?document-progress');
  assert.deepEqual(await documentParseProgress('nb:book','task'),{state:'running',awaitingReview:true});
  assert.deepEqual(calls,[['GET','/api/canvases/nb%3Abook/media/task']]);
 } finally {
  if(prior===undefined) delete process.env.COURSIVE_URL;
  else process.env.COURSIVE_URL=prior;
 }
});
