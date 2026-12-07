'use strict';

const http = require('node:http');
const path = require('node:path');

const { Store } = require('./lib/store');
const { createAccounts } = require('./lib/accounts');
const { createClearcutProxy } = require('./lib/clearcut');
const { serveStatic } = require('./lib/static');
const { HttpError, sendError } = require('./lib/http');

const VERSION = require('./package.json').version;

const PORT = Number(process.env.PORT || 8081);
const HOST = process.env.HOST || '0.0.0.0';
const DATA_DIR = path.resolve(
  process.env.DATA_DIR || path.join(__dirname, 'data'),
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
const accounts = createAccounts(store, {
  allowRegistration: ALLOW_REGISTRATION,
  sessionMs: SESSION_MS,
  trustProxy: TRUST_PROXY,
  secureCookie,
});
const clearcut = createClearcutProxy({ correctionsUrl: CORRECTIONS_URL });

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

    if (await accounts.handle(req, res, url)) return;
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
  if (!ALLOW_REGISTRATION) console.log('Account creation is turned off.');
});

function shutdown() {
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 5000).unref();
}

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
