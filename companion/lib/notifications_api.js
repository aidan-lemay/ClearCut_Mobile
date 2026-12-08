'use strict';

const { sendJson, sendError, readJson, sameOrigin } = require('./http');
const { RuleError, normalizeRules } = require('./rules');
const { normalizeSubscription } = require('./push');

const SUBSCRIPTION_ID = /^[A-Za-z0-9_-]{1,100}$/;

function createNotificationsApi({ store, notifier, push, sessionUser }) {
  function settings(user) {
    const state = store.notificationState(user.id);
    return {
      vapidPublicKey: push.publicKey,
      rules: state.rules,
      subscriptions: store.publicSubscriptionsFor(user.id),
      activeSubscriptionId: state.activeSubscriptionId,
    };
  }

  async function handle(req, res, url) {
    if (!url.pathname.startsWith('/api/notifications')) return false;

    const user = sessionUser(req);
    if (!user) {
      sendError(res, 401, 'Sign in to manage notifications.');
      return true;
    }
    if (req.method !== 'GET' && !sameOrigin(req)) {
      sendError(res, 403, 'Requests must come from this site.');
      return true;
    }

    if (url.pathname === '/api/notifications' && req.method === 'GET') {
      sendJson(res, 200, settings(user));
      return true;
    }

    if (url.pathname === '/api/notifications/rules' && req.method === 'PUT') {
      const body = await readJson(req, 512 * 1024);
      let rules;
      try {
        rules = normalizeRules(body?.rules);
      } catch (error) {
        if (error instanceof RuleError) {
          sendError(res, 400, error.message);
          return true;
        }
        throw error;
      }
      store.setRules(user.id, rules);
      notifier.refresh();
      sendJson(res, 200, { ok: true, ...settings(user) });
      return true;
    }

    if (
      url.pathname === '/api/notifications/subscribe' &&
      req.method === 'POST'
    ) {
      const body = await readJson(req, 512 * 1024);
      const subscription = normalizeSubscription(body?.subscription);
      if (!subscription) {
        sendError(res, 400, "That browser's push subscription isn't supported.");
        return true;
      }
      const label =
        typeof body?.label === 'string' && body.label.trim()
          ? body.label.trim().slice(0, 60)
          : 'Browser';
      const stored = store.addSubscription(user.id, subscription, label);
      if (!stored) {
        sendError(
          res,
          400,
          'This account already has the maximum number of notification devices.',
        );
        return true;
      }
      notifier.refresh();
      sendJson(res, 200, { ok: true, subscription: stored, ...settings(user) });
      return true;
    }

    if (
      url.pathname === '/api/notifications/activate' &&
      req.method === 'POST'
    ) {
      const body = await readJson(req, 64 * 1024);
      if (typeof body?.id !== 'string' || !SUBSCRIPTION_ID.test(body.id)) {
        sendError(res, 400, 'Choose a notification device.');
        return true;
      }
      const subscription = store.setActiveSubscription(user.id, body.id);
      if (!subscription) {
        sendError(res, 404, 'That notification device is no longer saved.');
        return true;
      }
      notifier.refresh();
      sendJson(res, 200, { ok: true, subscription, ...settings(user) });
      return true;
    }

    const remove = url.pathname.match(
      /^\/api\/notifications\/subscriptions\/([^/]+)$/,
    );
    if (remove && req.method === 'DELETE') {
      const id = decodeURIComponent(remove[1]);
      if (!SUBSCRIPTION_ID.test(id)) {
        sendError(res, 400, 'That notification device is invalid.');
        return true;
      }
      if (!store.removeSubscription(user.id, id)) {
        sendError(res, 404, 'That notification device is no longer saved.');
        return true;
      }
      notifier.refresh();
      sendJson(res, 200, { ok: true, ...settings(user) });
      return true;
    }

    if (url.pathname === '/api/notifications/test' && req.method === 'POST') {
      const result = await notifier.sendTest(user.id);
      if (result.error) {
        sendError(res, 502, result.error);
        return true;
      }
      sendJson(res, 200, { ok: true, ...settings(user) });
      return true;
    }

    sendError(res, 404, 'Not found.');
    return true;
  }

  return { handle };
}

module.exports = { createNotificationsApi };
