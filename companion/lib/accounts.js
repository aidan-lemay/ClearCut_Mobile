'use strict';

const {
  HttpError,
  sendJson,
  sendError,
  readJson,
  cookie,
  setCookie,
  clientIp,
  sameOrigin,
} = require('./http');
const { FavoritesError, normalizeFavorites } = require('./favorites');
const { publicUser } = require('./store');

const USERNAME = /^[A-Za-z0-9_.-]{3,32}$/;
const COOKIE_NAME = 'clearcut_session';
const RATE_WINDOW_MS = 15 * 60 * 1000;
const RATE_LIMIT = 10;

function checkUsername(username) {
  if (typeof username !== 'string') {
    throw new HttpError(400, 'Enter a username.');
  }
  const trimmed = username.trim();
  if (!USERNAME.test(trimmed)) {
    throw new HttpError(
      400,
      'Usernames are 3-32 characters: letters, numbers, dots, dashes and underscores.',
    );
  }
  return trimmed;
}

function checkPassword(password) {
  if (typeof password !== 'string' || password.length < 8) {
    throw new HttpError(400, 'Passwords must be at least 8 characters.');
  }
  if (password.length > 200) {
    throw new HttpError(400, 'That password is too long.');
  }
  return password;
}

/**
 * Account routes and per-account favorites.
 *
 * [config] has `allowRegistration`, `sessionMs`, and `secureCookie(req)`.
 */
function createAccounts(store, config) {
  const attempts = new Map();

  function clientKey(req, name = '') {
    return `${clientIp(req, config.trustProxy)}|${name.toLowerCase()}`;
  }

  function allowAttempt(key) {
    const now = Date.now();
    const recent = (attempts.get(key) || []).filter(
      (time) => now - time < RATE_WINDOW_MS,
    );
    if (recent.length >= RATE_LIMIT) {
      attempts.set(key, recent);
      return false;
    }
    recent.push(now);
    attempts.set(key, recent);
    if (attempts.size > 5000) {
      for (const [other, times] of attempts) {
        if (!times.some((time) => now - time < RATE_WINDOW_MS)) {
          attempts.delete(other);
        }
      }
    }
    return true;
  }

  function sessionUser(req) {
    return store.userForToken(cookie(req, COOKIE_NAME));
  }

  function startSession(req, res, user) {
    const token = store.createSession(user.id, config.sessionMs);
    const secure = config.secureCookie(req);
    setCookie(
      res,
      `${COOKIE_NAME}=${token}; Path=/; HttpOnly; SameSite=Lax; ` +
        `Max-Age=${Math.floor(config.sessionMs / 1000)}` +
        (secure ? '; Secure' : ''),
    );
  }

  function requireUser(req, res) {
    const user = sessionUser(req);
    if (!user) {
      sendError(res, 401, 'Sign in to use account favorites.');
      return null;
    }
    return user;
  }

  async function handle(req, res, url) {
    const path = url.pathname;
    if (!path.startsWith('/api/auth/') && path !== '/api/favorites') {
      return false;
    }
    if (
      (path === '/api/favorites' && req.method !== 'GET' && req.method !== 'PUT') ||
      (path.startsWith('/api/auth/') && req.method !== 'GET' && req.method !== 'POST')
    ) {
      sendError(res, 405, 'Method not allowed.');
      return true;
    }
    if (req.method !== 'GET' && !sameOrigin(req)) {
      sendError(res, 403, 'Requests must come from this site.');
      return true;
    }

    if (path === '/api/auth/me' && req.method === 'GET') {
      const user = sessionUser(req);
      sendJson(res, 200, { user: user ? publicUser(user) : null });
      return true;
    }

    if (path === '/api/auth/register' && req.method === 'POST') {
      if (!config.allowRegistration) {
        sendError(res, 403, 'Creating accounts is turned off.');
        return true;
      }
      const body = await readJson(req);
      const username = checkUsername(body?.username);
      const password = checkPassword(body?.password);
      if (!allowAttempt(clientKey(req, username))) {
        sendError(res, 429, 'Too many attempts. Try again in a few minutes.');
        return true;
      }
      const user = store.createUser(username, password);
      if (!user) {
        sendError(res, 409, 'That username is taken.');
        return true;
      }
      startSession(req, res, user);
      sendJson(res, 200, { user: publicUser(user) });
      return true;
    }

    if (path === '/api/auth/login' && req.method === 'POST') {
      const body = await readJson(req);
      const username = checkUsername(body?.username);
      const password = checkPassword(body?.password);
      const key = clientKey(req, username);
      if (!allowAttempt(key)) {
        sendError(res, 429, 'Too many attempts. Try again in a few minutes.');
        return true;
      }
      const user = store.authenticate(username, password);
      if (!user) {
        sendError(res, 401, 'Wrong username or password.');
        return true;
      }
      attempts.delete(key);
      startSession(req, res, user);
      sendJson(res, 200, { user: publicUser(user) });
      return true;
    }

    if (path === '/api/auth/logout' && req.method === 'POST') {
      store.destroySession(cookie(req, COOKIE_NAME));
      setCookie(
        res,
        `${COOKIE_NAME}=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0` +
          (config.secureCookie(req) ? '; Secure' : ''),
      );
      sendJson(res, 200, { ok: true });
      return true;
    }

    if (path === '/api/favorites' && req.method === 'GET') {
      const user = requireUser(req, res);
      if (!user) return true;
      sendJson(res, 200, { favorites: store.favoritesFor(user.id) });
      return true;
    }

    if (path === '/api/favorites' && req.method === 'PUT') {
      const user = requireUser(req, res);
      if (!user) return true;
      const body = await readJson(req, 512 * 1024);
      let favorites;
      try {
        favorites = normalizeFavorites(body?.favorites);
      } catch (error) {
        if (error instanceof FavoritesError) {
          sendError(res, 400, error.message);
          return true;
        }
        throw error;
      }
      store.setFavorites(user.id, favorites);
      sendJson(res, 200, { ok: true, favorites });
      return true;
    }

    sendError(res, 404, 'Not found.');
    return true;
  }

  return { handle, sessionUser };
}

module.exports = { createAccounts };
