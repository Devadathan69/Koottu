const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

test('push selects a generic localized reminder and ignores private text', async () => {
  const handlers = {};
  let notification;
  vm.runInNewContext(
    fs.readFileSync(path.join(__dirname, '../web/firebase-messaging-sw.js'), 'utf8'),
    {self: {
      addEventListener(type, fn) { handlers[type] = fn; },
      registration: { async showNotification(title, options) { notification = options; } },
    }},
  );
  for (const [locale, match] of [
    ['ta', /செய்தி/], ['kn', /ಸಂದೇಶ/], ['te', /సందేశ/], ['hi', /संदेश/], ['ml', /സന്ദേശ/],
    ['en', /Open Koottu/], ['unknown', /Open Koottu/], ['__proto__', /Open Koottu/],
    [undefined, /Open Koottu/],
  ]) {
    let pending;
    handlers.push({
      data: {json: () => ({data: {locale, body: 'Private buyer', task_id: 'untrusted'}})},
      waitUntil(promise) { pending = promise; },
    });
    await pending;
    assert.match(notification.body, match);
    assert.doesNotMatch(JSON.stringify(notification), /Private buyer|untrusted/);
    assert.deepEqual(Object.keys(notification.data), ['task_id']);
  }
});

test('a task tap preserves other work and only reuses a suitable Koottu window', async () => {
  const origin = 'https://koottu.example';
  const handlers = {};
  const navigated = [];
  const opened = [];
  const tab = route => ({
    url: origin + route,
    async navigate(url) {
      navigated.push([route, url]);
      return {focus() {}};
    },
  });
  const tabs = [
    tab('/#/orders/new'), tab('/#/orders/123/accounts'), tab('/#/invite/abc'),
    tab('/#/review/abc'), tab('/#/sign-in/member'), tab('/?code=abc#/leader/home'),
  ];
  vm.runInNewContext(
    fs.readFileSync(path.join(__dirname, '../web/firebase-messaging-sw.js'), 'utf8'),
    {
      URL,
      self: {location: {origin}, addEventListener(type, fn) { handlers[type] = fn; }},
      clients: {matchAll: async () => tabs, openWindow: async url => opened.push(url)},
    },
  );
  const id = 'eb0d725b-11f9-4acc-94f0-a3fa5b266d6c';
  const target = origin + '/#/inbox?task=' + id;
  function tap() {
    let job;
    handlers.notificationclick({
      notification: {data: {task_id: id}, close() {}},
      waitUntil(promise) { job = promise; },
    });
    return job;
  }
  await tap();
  assert.deepEqual(opened, [target]);
  assert.deepEqual(navigated, []);
  tabs.push(tab('/#/leader/home'));
  await tap();
  assert.deepEqual(navigated, [['/#/leader/home', target]]);
  assert.deepEqual(opened, [target]);
});
