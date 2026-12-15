'use strict';

const crypto = require('node:crypto');

const {
  HttpError,
  sendJson,
  sendError,
  readJson,
  cookie,
  clientIp,
  sameOrigin,
} = require('./http');

const SYSTEM_ID = /^[A-Za-z0-9._-]{1,100}$/;
const SOURCE_ID = /^[1-9]\d{0,19}$/;
const MAX_ALIASES = 5000;
const MAX_ALIAS_LENGTH = 80;
const SESSION_MS = 12 * 60 * 60 * 1000;
const LOGIN_WINDOW_MS = 15 * 60 * 1000;
const MAX_LOGIN_ATTEMPTS = 5;
const ADMIN_COOKIE = 'cc_admin';

function hashToken(token) {
  return crypto.createHash('sha256').update(token).digest('hex');
}

function passwordMatches(candidate, expected) {
  const left = crypto.createHash('sha256').update(candidate).digest();
  const right = crypto.createHash('sha256').update(expected).digest();
  return crypto.timingSafeEqual(left, right);
}

function checkSystem(value) {
  if (typeof value !== 'string' || !SYSTEM_ID.test(value)) {
    throw new HttpError(400, 'Choose a valid system.');
  }
  return value;
}

function normalizeAliases(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new HttpError(400, 'The alias table must be an object.');
  }
  const entries = Object.entries(raw);
  if (entries.length > MAX_ALIASES) {
    throw new HttpError(400, `Alias tables are limited to ${MAX_ALIASES} entries.`);
  }
  const aliases = {};
  for (const [rawId, rawAlias] of entries) {
    const id = String(rawId).trim();
    if (!SOURCE_ID.test(id)) {
      throw new HttpError(400, `"${rawId}" is not a radio ID.`);
    }
    if (typeof rawAlias !== 'string') {
      throw new HttpError(400, `The alias for ID ${id} must be text.`);
    }
    const alias = rawAlias.trim();
    if (!alias) continue;
    if (alias.length > MAX_ALIAS_LENGTH) {
      throw new HttpError(
        400,
        `The alias for ID ${id} is longer than ${MAX_ALIAS_LENGTH} characters.`,
      );
    }
    if (/[\u0000-\u001f\u007f]/.test(alias)) {
      throw new HttpError(400, `The alias for ID ${id} has control characters.`);
    }
    aliases[id] = alias;
  }
  return aliases;
}

/**
 * Public alias reads and the password-protected alias admin API.
 * The HTML page at /admin is served by server.js.
 */
function createAliases(
  store,
  { password = '', secureCookie = () => false, trustProxy = false } = {},
) {
  const enabled = typeof password === 'string' && password.length > 0;
  const sessions = new Map();
  const attempts = new Map();

  function pruneSessions(now = Date.now()) {
    for (const [key, expiresAt] of sessions) {
      if (expiresAt <= now) sessions.delete(key);
    }
  }

  function authenticated(req) {
    const token = cookie(req, ADMIN_COOKIE);
    if (!token) return false;
    pruneSessions();
    return sessions.has(hashToken(token));
  }

  function loginAllowed(ip, now = Date.now()) {
    const entry = attempts.get(ip);
    if (!entry) return true;
    if (entry.resetAt <= now) {
      attempts.delete(ip);
      return true;
    }
    return entry.count < MAX_LOGIN_ATTEMPTS;
  }

  function recordFailure(ip, now = Date.now()) {
    const entry = attempts.get(ip);
    if (!entry || entry.resetAt <= now) {
      attempts.set(ip, { count: 1, resetAt: now + LOGIN_WINDOW_MS });
      return;
    }
    entry.count += 1;
  }

  function clearFailures(ip) {
    attempts.delete(ip);
  }

  function adminCookie(req, token, maxAgeSeconds = SESSION_MS / 1000) {
    const parts = [
      `${ADMIN_COOKIE}=${token}`,
      'Path=/',
      'HttpOnly',
      'SameSite=Strict',
      `Max-Age=${maxAgeSeconds}`,
    ];
    if (secureCookie(req)) parts.push('Secure');
    return parts.join('; ');
  }

  function tableResponse(systemId) {
    const table = store.aliasTable(systemId);
    return {
      system: systemId,
      updatedAt: table.updatedAt,
      aliases: table.aliases,
    };
  }

  async function handle(req, res, url) {
    if (url.pathname === '/api/aliases') {
      if (req.method !== 'GET') {
        sendError(res, 405, 'Method not allowed.');
        return true;
      }
      const systemId = checkSystem(url.searchParams.get('system') || '');
      sendJson(res, 200, tableResponse(systemId));
      return true;
    }

    if (!url.pathname.startsWith('/api/admin')) return false;
    if (!enabled) return false;

    if (url.pathname === '/api/admin/login') {
      if (req.method !== 'POST') {
        sendError(res, 405, 'Method not allowed.');
        return true;
      }
      if (!sameOrigin(req)) {
        sendError(res, 403, 'Cross-site admin requests are not allowed.');
        return true;
      }
      const ip = clientIp(req, trustProxy);
      if (!loginAllowed(ip)) {
        sendError(res, 429, 'Too many attempts. Try again later.');
        return true;
      }
      const body = await readJson(req, 4096);
      if (
        typeof body?.password !== 'string' ||
        !passwordMatches(body.password, password)
      ) {
        recordFailure(ip);
        sendError(res, 401, 'That password is wrong.');
        return true;
      }
      clearFailures(ip);
      const token = crypto.randomBytes(32).toString('base64url');
      sessions.set(hashToken(token), Date.now() + SESSION_MS);
      sendJson(
        res,
        200,
        { ok: true },
        { 'Set-Cookie': adminCookie(req, token) },
      );
      return true;
    }

    if (!authenticated(req)) {
      sendError(res, 401, 'Sign in to the admin page.');
      return true;
    }

    if (url.pathname === '/api/admin/session') {
      if (req.method !== 'GET') {
        sendError(res, 405, 'Method not allowed.');
        return true;
      }
      sendJson(res, 200, { ok: true });
      return true;
    }

    if (url.pathname === '/api/admin/logout') {
      if (req.method !== 'POST') {
        sendError(res, 405, 'Method not allowed.');
        return true;
      }
      if (!sameOrigin(req)) {
        sendError(res, 403, 'Cross-site admin requests are not allowed.');
        return true;
      }
      const token = cookie(req, ADMIN_COOKIE);
      if (token) sessions.delete(hashToken(token));
      sendJson(
        res,
        200,
        { ok: true },
        { 'Set-Cookie': adminCookie(req, '', 0) },
      );
      return true;
    }

    if (url.pathname === '/api/admin/aliases') {
      if (req.method !== 'GET' && req.method !== 'PUT') {
        sendError(res, 405, 'Method not allowed.');
        return true;
      }
      if (req.method === 'PUT' && !sameOrigin(req)) {
        sendError(res, 403, 'Cross-site admin requests are not allowed.');
        return true;
      }
      const systemId = checkSystem(url.searchParams.get('system') || '');
      if (req.method === 'GET') {
        sendJson(res, 200, tableResponse(systemId));
        return true;
      }
      const body = await readJson(req, 1024 * 1024);
      const aliases = normalizeAliases(body?.aliases);
      store.setAliases(systemId, aliases);
      sendJson(res, 200, tableResponse(systemId));
      return true;
    }

    sendError(res, 404, 'Not found.');
    return true;
  }

  return { enabled, handle };
}

module.exports = { createAliases, checkSystem, normalizeAliases };
