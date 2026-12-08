'use strict';

self.addEventListener('install', () => {
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener('push', (event) => {
  let payload = {};
  try {
    payload = event.data?.json() || {};
  } catch {
    payload = { body: event.data?.text() || '' };
  }
  const title = payload.title || 'Clearcut';
  const options = {
    body: payload.body || '',
    tag: payload.tag,
    data: {
      url: payload.url || '/',
      callId: payload.callId,
      systemId: payload.systemId,
      talkgroupId: payload.talkgroupId,
    },
    icon: '/icon-192.png',
    badge: '/icon-192.png',
    timestamp: payload.timestamp || Date.now(),
  };
  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const target = new URL(
    event.notification.data?.url || '/',
    self.location.origin,
  ).href;
  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({
        type: 'window',
        includeUncontrolled: true,
      });
      for (const windowClient of windows) {
        if (new URL(windowClient.url).origin !== self.location.origin) {
          continue;
        }
        await windowClient.focus();
        try {
          await windowClient.navigate(target);
        } catch {
          // Some browsers can't navigate a controlled client; focus is enough.
        }
        return;
      }
      await self.clients.openWindow(target);
    })(),
  );
});
