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

test('offline installation retries a dropped fetch once and never activates a partial shell', async () => {
  const script = fs.readFileSync(path.resolve(__dirname, '../web/koottu-offline.js'), 'utf8');
  for (const permanent of [false, true]) {
    const handlers = {};
    let attempts = 0, activated = 0, installation;
    const cache = {async addAll(urls) {
      assert.ok(urls.some(url => url.pathname === '/main.dart.js'));
      if (++attempts === 1 || permanent) throw new TypeError('Failed to fetch');
    }};
    vm.runInNewContext(script, {
      URL, setTimeout: fn => fn(), caches: {open: async () => cache},
      self: {
        location: {href: 'https://test.invalid/koottu-offline.js?v=2'},
        registration: {scope: 'https://test.invalid/'},
        addEventListener(type, handler) { handlers[type] = handler; },
        skipWaiting() { activated++; },
      },
    });
    handlers.install({waitUntil(promise) { installation = promise; }});
    if (permanent) await assert.rejects(installation, /Failed to fetch/);
    else await installation;
    assert.equal(attempts, 2);
    assert.equal(activated, permanent ? 0 : 1);
  }
});

test('notification taps send only task IDs to the signed-in inbox', async () => {
  const origin = 'https://koottu.example';
  const id = 'eb0d725b-11f9-4acc-94f0-a3fa5b266d6c';
  const handlers = {};
  let pending, notification, closed = 0, focused = 0;
  const windows = [];
  const opened = [];
  const worker = {
    URL,
    self: {
      location: {origin},
      addEventListener(type, handler) { handlers[type] = handler; },
      registration: { async showNotification(title, options) { notification = options; } },
    },
    clients: {
      matchAll: async () => windows,
      openWindow: async url => opened.push(url),
    },
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../web/firebase-messaging-sw.js'), 'utf8'), worker);
  async function fire(type, payload) {
    pending = null;
    handlers[type]({...payload, waitUntil(promise) { pending = promise; }});
    assert.ok(pending);
    await pending;
  }
  const tap = data => fire('notificationclick', {notification: {data, close() { closed++; }}});
  await fire('push', {data: {json: () => ({data: {task_id: id, url: 'https://untrusted.invalid/', name: 'Private buyer'}})}});
  assert.equal(notification.tag, 'koottu-' + id);
  assert.deepEqual(Object.keys(notification.data), ['task_id']);
  assert.doesNotMatch(JSON.stringify(notification), /Private buyer|untrusted/);
  await tap(notification.data);
  const target = origin + '/#/inbox?task=' + id;
  assert.deepEqual(opened, [target]);
  const navigated = [];
  windows.push({url: origin + '/#/member/work', async navigate(url) {
    navigated.push(url);
    return {focus() { focused++; }};
  }});
  await tap(notification.data);
  await tap({task_id: id + '&next=/orders/new'});
  await tap(undefined);
  assert.deepEqual(navigated, [target, origin + '/#/inbox', origin + '/#/inbox']);
  assert.equal(focused, 3);
  assert.equal(closed, 4);
  windows[0].navigate = async () => { throw Error('closed tab'); };
  await tap(notification.data);
  assert.deepEqual(opened, [target, target]);
});

