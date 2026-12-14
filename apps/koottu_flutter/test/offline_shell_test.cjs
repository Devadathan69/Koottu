const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

test('the offline shell caches only public files and survives disconnection', async () => {
  const release = path.resolve(__dirname, '../build/web');
  const origin = 'https://koottu.example/';
  const cached = new Map();
  const handlers = {};
  let unavailable = false;
  const cache = {
    async addAll(urls) {
      for (const url of urls) {
        const filename = path.join(release, new URL(url).pathname.slice(1) || 'index.html');
        assert.ok(fs.existsSync(filename), 'Missing release asset '+filename);
        cached.set(String(url), new Response(fs.readFileSync(filename)));
      }
    },
    async match(key) { return cached.get(key)?.clone(); },
    async put(key, response) { cached.set(String(key), response); },
  };
  const scope = {
    URL, Request, Response,
    self: {location:{href:origin+'koottu-offline.js?v=qa'},registration:{scope:origin},
      addEventListener(type, apply){ handlers[type]=apply; }, skipWaiting(){}},
    caches:{open:async()=>cache},
    fetch:async (request, options)=>{
      if(request.url.endsWith('main.dart.js')) assert.equal(options.cache, 'no-cache');
      if(unavailable) throw new Error('offline');
      return new Response('fresh shell');
    },
  };
  vm.runInNewContext(fs.readFileSync(path.join(release,'koottu-offline.js'),'utf8'),scope);
  let result;
  handlers.install({waitUntil(promise){result=promise;}});
  await result;
  assert.ok(cached.size>15);
  function serve(resource, headers={}) {
    let response;
    handlers.fetch({request:new Request(origin+resource,{headers}),respondWith(promise){response=promise;}});
    return response;
  }
  assert.equal(serve('v1/orders'),undefined);
  assert.equal(serve('v1/review/private-token'),undefined);
  assert.equal(serve('assets/private',{Authorization:'Bearer test'}),undefined);
  assert.equal(await (await serve('index.html')).text(),'fresh shell');
  assert.equal(await (await serve('main.dart.js')).text(),'fresh shell');
  unavailable=true;
  assert.equal(await (await serve('index.html')).text(),'fresh shell');
  assert.equal(await (await serve('main.dart.js')).text(),'fresh shell');
  for (const filename of ['welcome_v2.png','assisted_v2.png','bag_v2.png','landscape_v2.png','mark.webp']) {
    assert.ok((await (await serve('assets/assets/'+filename)).arrayBuffer()).byteLength > 0);
  }
  assert.ok((await (await serve('sqlite3.wasm')).arrayBuffer()).byteLength > 700000);
});

