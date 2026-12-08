'use strict';

const http = require('node:http');

const { HttpError, sendJson, sendError, readJson } = require('./http');

const MIN_PASSWORD = 8;
const MAX_PASSWORD = 200;

function checkPassword(password) {
  if (typeof password !== 'string' || password.length < MIN_PASSWORD) {
    throw new HttpError(400, 'Passwords must be at least 8 characters.');
  }
  if (password.length > MAX_PASSWORD) {
    throw new HttpError(400, 'That password is too long.');
  }
  return password;
}

/**
 * A small HTTP server on a local Unix socket. It is not reachable over the
 * network; the admin CLI uses it so changes are safe while the app runs.
 */
function createAdminServer(store, { onUsersChanged } = {}) {
  return http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://admin');

      if (url.pathname === '/users' && req.method === 'GET') {
        sendJson(res, 200, {
          users: store.listUsers(url.searchParams.get('q') || ''),
        });
        return;
      }

      const match = url.pathname.match(/^\/users\/([^/]+)(\/password)?$/);
      if (match) {
        const target = decodeURIComponent(match[1]);
        const passwordPath = Boolean(match[2]);

        if (!passwordPath && req.method === 'DELETE') {
          const removed = store.deleteUser(target);
          if (!removed) {
            sendError(res, 404, 'No such user.');
            return;
          }
          onUsersChanged?.();
          sendJson(res, 200, { ok: true, removed });
          return;
        }

        if (passwordPath && req.method === 'POST') {
          const body = await readJson(req, 16 * 1024);
          const password = checkPassword(body?.password);
          const result = store.setPassword(target, password);
          if (!result) {
            sendError(res, 404, 'No such user.');
            return;
          }
          onUsersChanged?.();
          sendJson(res, 200, { ok: true, ...result });
          return;
        }

        sendError(res, 405, 'Method not allowed.');
        return;
      }

      sendError(res, 404, 'Not found.');
    } catch (error) {
      if (error instanceof HttpError) {
        sendError(res, error.status, error.message);
        return;
      }
      console.error('Admin request:', error);
      if (!res.headersSent) sendError(res, 500, 'The admin request failed.');
    }
  });
}

module.exports = { createAdminServer };
