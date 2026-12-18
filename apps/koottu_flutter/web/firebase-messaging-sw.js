/* Data-only web push. Keep shared-device lock-screen notifications generic. */
const inboxText = new Map([
  ['en', 'Open Koottu to review your inbox.'],
  ['ml', 'സന്ദേശങ്ങൾ കാണാൻ Koottu തുറക്കുക.'],
  ['hi', 'संदेश देखने के लिए Koottu खोलें।'],
  ['ta', 'செய்திகளைக் காண Koottu செயலியைத் திறக்கவும்.'],
  ['kn', 'ಸಂದೇಶಗಳನ್ನು ನೋಡಲು Koottu ತೆರೆಯಿರಿ.'],
  ['te', 'సందేశాలను చూడటానికి Koottu తెరవండి.'],
]);

function taskId(value) {
  return typeof value === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value)
    ? value : null;
}

self.addEventListener('push', event => {
  let payload;
  try { payload = event.data?.json()?.data; } catch { /* Open the inbox. */ }
  const task = taskId(payload?.task_id);
  event.waitUntil(self.registration.showNotification('Koottu', {
    body: inboxText.get(payload?.locale) || inboxText.get('en'),
    icon: '/icons/Icon-192.png',
    tag: task ? 'koottu-' + task : 'koottu-inbox',
    data: { task_id: task },
  }));
});
self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    // Only an opaque task ID reaches the app fragment. Koottu checks it
    // against the active user and group before opening the matching screen.
    const task = taskId(event.notification.data?.task_id);
    const inbox = new URL('/#/inbox' + (task ? '?task=' + task : ''), self.location.origin).href;
    const windows = await clients.matchAll({ type: 'window', includeUncontrolled: true });
    const open = windows.find(window => {
      const url = new URL(window.url);
      // Never replace an invitation, OTP, draft or order review. Those tabs
      // can contain unsaved input even when they are in the background.
      return url.origin === self.location.origin && url.pathname === '/' && !url.search &&
        /^#\/(?:inbox|member\/(?:home|work)|leader\/(?:home|orders))$/.test(url.hash);
    });
    if (open) {
      try {
        const selected = await open.navigate(inbox);
        if (selected) return await selected.focus();
      } catch { /* The previous tab may have closed. */ }
    }
    return clients.openWindow(inbox);
  })());
});

