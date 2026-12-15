/* Data-only web push. Keep shared-device lock-screen notifications generic. */
function taskId(value) {
  return typeof value === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(value)
    ? value : null;
}

self.addEventListener('push', event => {
  let task = null;
  try { task = taskId(event.data?.json()?.data?.task_id); } catch { /* Open the inbox. */ }
  event.waitUntil(self.registration.showNotification('Koottu', {
    body: 'Open Koottu to review your inbox.',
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

