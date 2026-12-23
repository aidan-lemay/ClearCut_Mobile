'use strict';

const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');

const { Store } = require('./lib/store');
const { createAdminServer } = require('./lib/admin');
const { createAccounts } = require('./lib/accounts');
const { createAliases } = require('./lib/aliases');
const { createClearcutProxy } = require('./lib/clearcut');
const { createNotificationsApi } = require('./lib/notifications_api');
const { createNotifier } = require('./lib/notifier');
const { createPush } = require('./lib/push');
const { serveStatic } = require('./lib/static');
const { HttpError, sendError } = require('./lib/http');

const VERSION = require('./package.json').version;

const PORT = Number(process.env.PORT || 8081);
const HOST = process.env.HOST || '0.0.0.0';
const DATA_DIR = path.resolve(
  process.env.DATA_DIR || path.join(__dirname, 'data'),
);
const ADMIN_SOCKET =
  process.env.ADMIN_SOCKET === 'off'
    ? ''
    : path.resolve(
        process.env.ADMIN_SOCKET || path.join(DATA_DIR, 'admin.sock'),
      );
const PUBLIC_DIR = path.join(__dirname, 'public');
const SESSION_DAYS = Math.max(1, Number(process.env.SESSION_DAYS || 30));
const SESSION_MS = SESSION_DAYS * 24 * 60 * 60 * 1000;
const TRUST_PROXY = process.env.TRUST_PROXY === '1';
const ALLOW_REGISTRATION = process.env.ALLOW_REGISTRATION !== '0';
const CORRECTIONS_URL =
  process.env.CORRECTIONS_URL === ''
    ? ''
    : process.env.CORRECTIONS_URL ||
      'https://relay.k5doc.tech/v1/corrections';
const COOKIE_SECURE = (process.env.COOKIE_SECURE || 'auto').toLowerCase();
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || '';

function secureCookie(req) {
  if (COOKIE_SECURE === '1' || COOKIE_SECURE === 'true') return true;
  if (COOKIE_SECURE === '0' || COOKIE_SECURE === 'false') return false;
  if (req.socket.encrypted) return true;
  const proto = (req.headers['x-forwarded-proto'] || '')
    .split(',')[0]
    .trim()
    .toLowerCase();
  return proto === 'https';
}

const store = new Store(DATA_DIR);
const aliases = createAliases(store, {
  password: ADMIN_PASSWORD,
  secureCookie,
  trustProxy: TRUST_PROXY,
});
const accounts = createAccounts(store, {
  allowRegistration: ALLOW_REGISTRATION,
  sessionMs: SESSION_MS,
  trustProxy: TRUST_PROXY,
  secureCookie,
});
const clearcut = createClearcutProxy({ correctionsUrl: CORRECTIONS_URL });
const push = createPush(store);
const notifier = createNotifier({ store, push });
const notifications = createNotificationsApi({
  store,
  notifier,
  push,
  sessionUser: accounts.sessionUser,
});

let adminServer = null;

function startAdmin() {
  if (!ADMIN_SOCKET) return;
  try {
    fs.unlinkSync(ADMIN_SOCKET);
  } catch (error) {
    if (error.code !== 'ENOENT') {
      console.error(`Admin socket ${ADMIN_SOCKET}:`, error.message);
      return;
    }
  }
  adminServer = createAdminServer(store, {
    onUsersChanged: () => notifier.refresh(),
  });
  adminServer.on('error', (error) => {
    console.error(`Admin socket ${ADMIN_SOCKET}:`, error.message);
    adminServer = null;
  });
  adminServer.listen(ADMIN_SOCKET, () => {
    try {
      fs.chmodSync(ADMIN_SOCKET, 0o600);
    } catch {
      // The data directory is already owner-only.
    }
    console.log(`Admin: ${ADMIN_SOCKET}`);
  });
}

function closeAdmin() {
  if (adminServer) {
    adminServer.close();
    adminServer = null;
  }
  if (!ADMIN_SOCKET) return;
  try {
    fs.unlinkSync(ADMIN_SOCKET);
  } catch {
    // Already gone.
  }
}

function securityHeaders(res) {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader(
    'Content-Security-Policy',
    "default-src 'self'; img-src 'self' data:; media-src 'self'; " +
      "style-src 'self'; script-src 'self'; connect-src 'self'; " +
      "base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
  );
}

const server = http.createServer(async (req, res) => {
  securityHeaders(res);

  try {
    const url = new URL(
      req.url || '/',
      `http://${req.headers.host || 'localhost'}`,
    );
    if (url.pathname === '/healthz') {
      res.writeHead(200, {
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-store',
      });
      res.end(JSON.stringify({ ok: true, version: VERSION }));
      return;
    }

    if (url.pathname === '/admin' || url.pathname === '/admin/') {
      if (!aliases.enabled) {
        sendError(res, 404, 'Not found.');
        return;
      }
      serveStatic(req, res, new URL('/admin.html', url), PUBLIC_DIR);
      return;
    }

    if (await aliases.handle(req, res, url)) return;
    if (await accounts.handle(req, res, url)) return;
    if (await notifications.handle(req, res, url)) return;
    if (await clearcut.handle(req, res, url)) return;

    if (url.pathname.startsWith('/api/')) {
      sendError(res, 404, 'Not found.');
      return;
    }

    serveStatic(req, res, url, PUBLIC_DIR);
  } catch (error) {
    if (error instanceof HttpError) {
      sendError(res, error.status, error.message);
      return;
    }
    console.error(`${req.method} ${req.url}:`, error);
    if (!res.headersSent) {
      sendError(res, 500, 'The server hit an error.');
    } else {
      res.destroy();
    }
  }
});

startAdmin();
notifier.start();

server.listen(PORT, HOST, () => {
  console.log(
    `Clearcut companion ${VERSION} listening on http://${HOST}:${PORT}`,
  );
  console.log(`Data: ${DATA_DIR}`);
  console.log(
    CORRECTIONS_URL
      ? `Corrections: ${CORRECTIONS_URL}`
      : 'Corrections: off',
  );
  console.log(
    aliases.enabled
      ? 'Alias admin: /admin'
      : 'Alias admin: off (ADMIN_PASSWORD is unset)',
  );
  if (!ALLOW_REGISTRATION) console.log('Account creation is turned off.');
});

function shutdown() {
  closeAdmin();
  notifier.stop();
  store.flush();
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 5000).unref();
}

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
