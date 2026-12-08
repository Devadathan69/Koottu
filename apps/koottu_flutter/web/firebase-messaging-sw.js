/* Data-only web push. Keep shared-device lock-screen notifications generic. */
self.addEventListener('push', event => {
  let task;
  try { task = event.data?.json()?.data?.task_id; } catch { /* Generic inbox notification. */ }
  const tag = typeof task === 'string' && /^[0-9a-f-]{36}$/i.test(task) ? 'koottu-' + task : 'koottu-inbox';
  event.waitUntil(self.registration.showNotification('Koottu', {
    body: 'Open Koottu to review your inbox.',
    icon: 'icons/Icon-192.png',
    tag,
  }));
});
self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const inbox = new URL('/#/inbox', self.location.origin).href;
    const windows = await clients.matchAll({ type: 'window', includeUncontrolled: true });
    const open = windows.find(window => new URL(window.url).origin === self.location.origin);
    if (open) {
      const selected = await open.navigate(inbox);
      if (selected) return selected.focus();
    }
    return clients.openWindow(inbox);
  })());
});

