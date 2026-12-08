'use strict';

const webpush = require('web-push');

const PUSH_HOSTS = new Set([
  'fcm.googleapis.com',
  'push.services.mozilla.com',
  'updates.push.services.mozilla.com',
]);
const PUSH_SUFFIXES = [
  '.push.services.mozilla.com',
  '.push.apple.com',
  '.notify.windows.com',
  '.wns.windows.com',
];

function isAllowedEndpoint(value) {
  let endpoint;
  try {
    endpoint = new URL(value);
  } catch {
    return false;
  }
  if (
    endpoint.protocol !== 'https:' ||
    (endpoint.port && endpoint.port !== '443') ||
    endpoint.username ||
    endpoint.password ||
    value.length > 2048
  ) {
    return false;
  }
  return (
    PUSH_HOSTS.has(endpoint.hostname) ||
    PUSH_SUFFIXES.some((suffix) => endpoint.hostname.endsWith(suffix))
  );
}

function normalizeSubscription(value) {
  if (!value || typeof value !== 'object') {
    return null;
  }
  const endpoint = value.endpoint;
  if (typeof endpoint !== 'string' || !isAllowedEndpoint(endpoint)) {
    return null;
  }
  const keys = value.keys;
  if (
    !keys ||
    typeof keys !== 'object' ||
    typeof keys.p256dh !== 'string' ||
    typeof keys.auth !== 'string' ||
    keys.p256dh.length > 200 ||
    keys.auth.length > 200
  ) {
    return null;
  }
  return {
    endpoint,
    keys: { p256dh: keys.p256dh, auth: keys.auth },
  };
}

function vapidSubject() {
  const subject = process.env.VAPID_SUBJECT || 'mailto:admin@localhost';
  return /^(mailto:|https:\/\/)/i.test(subject)
    ? subject
    : 'mailto:admin@localhost';
}

function createPush(store) {
  let vapid = store.getVapid();
  if (!vapid) {
    vapid = webpush.generateVAPIDKeys();
    store.setVapid(vapid);
  }
  const subject = vapidSubject();
  const details = {
    subject,
    publicKey: vapid.publicKey,
    privateKey: vapid.privateKey,
  };

  async function send(subscription, payload) {
    try {
      const result = await webpush.sendNotification(
        subscription,
        JSON.stringify(payload),
        {
          TTL: 3600,
          urgency: 'high',
          vapidDetails: details,
        },
      );
      return { ok: true, statusCode: result.statusCode };
    } catch (error) {
      return {
        ok: false,
        statusCode: error.statusCode || 0,
        gone: error.statusCode === 404 || error.statusCode === 410,
        message: error.body || error.message || 'Push failed.',
      };
    }
  }

  return {
    publicKey: vapid.publicKey,
    subject,
    send,
  };
}

module.exports = {
  createPush,
  normalizeSubscription,
  isAllowedEndpoint,
};
