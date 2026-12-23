'use strict';

/** An error with an HTTP status and a message written for the user. */
class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

/** Node's fetch reports every network failure as "fetch failed"; include the cause. */
function errorDetails(error) {
  const message = (error && error.message) || String(error);
  const cause = error && error.cause;
  if (!cause) return message;
  const detail =
    cause.code ||
    cause.message ||
    (Array.isArray(cause.errors) && cause.errors[0] && cause.errors[0].code) ||
    String(cause);
  return `${message}: ${detail}`;
}

function sendJson(res, status, body, headers = {}) {
  if (res.headersSent) return;
  const text = JSON.stringify(body);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    ...headers,
  });
  res.end(text);
}

function sendError(res, status, message, headers = {}) {
  sendJson(res, status, { error: message }, headers);
}

/** Reads a request body, refusing anything over [maxBytes]. */
function readBody(req, maxBytes = 64 * 1024) {
  return new Promise((resolve, reject) => {
    const declared = Number(req.headers['content-length']);
    if (Number.isFinite(declared) && declared > maxBytes) {
      reject(new HttpError(413, 'That request is too large.'));
      req.resume();
      return;
    }
    const chunks = [];
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > maxBytes) {
        reject(new HttpError(413, 'That request is too large.'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

/** Reads a JSON body. Requires an application/json content type. */
async function readJson(req, maxBytes = 64 * 1024) {
  const type = (req.headers['content-type'] || '')
    .split(';')[0]
    .trim()
    .toLowerCase();
  if (type !== 'application/json') {
    throw new HttpError(415, 'Send this request as application/json.');
  }
  const text = await readBody(req, maxBytes);
  try {
    return JSON.parse(text);
  } catch {
    throw new HttpError(400, "That request body isn't valid JSON.");
  }
}

function parseCookies(header = '') {
  const cookies = {};
  for (const part of header.split(';')) {
    const index = part.indexOf('=');
    if (index < 0) continue;
    const name = part.slice(0, index).trim();
    if (name && !(name in cookies)) {
      cookies[name] = decodeURIComponent(part.slice(index + 1).trim());
    }
  }
  return cookies;
}

function cookie(req, name) {
  return parseCookies(req.headers.cookie || '')[name];
}

function setCookie(res, value) {
  const existing = res.getHeader('Set-Cookie');
  const cookies = existing
    ? Array.isArray(existing)
      ? existing
      : [String(existing)]
    : [];
  cookies.push(value);
  res.setHeader('Set-Cookie', cookies);
}

/** The sender's address, for per-address limits. */
function clientIp(req, trustProxy) {
  if (trustProxy) {
    const forwarded = req.headers['x-forwarded-for'];
    if (forwarded) return forwarded.split(',').at(-1).trim();
    const real = req.headers['x-real-ip'];
    if (real) return real.trim();
  }
  return req.socket.remoteAddress || 'unknown';
}

/** Whether a state-changing request comes from this site. */
function sameOrigin(req) {
  const origin = req.headers.origin;
  if (!origin) return true;
  let parsed;
  try {
    parsed = new URL(origin);
  } catch {
    return false;
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return false;
  const host = (req.headers['x-forwarded-host'] || req.headers.host || '')
    .split(',')[0]
    .trim()
    .toLowerCase();
  return parsed.host.toLowerCase() === host;
}

module.exports = {
  HttpError,
  errorDetails,
  sendJson,
  sendError,
  readBody,
  readJson,
  parseCookies,
  cookie,
  setCookie,
  clientIp,
  sameOrigin,
};
