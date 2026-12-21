'use strict';

const { Readable } = require('node:stream');
const {
  HttpError,
  errorDetails,
  sendJson,
  sendError,
  readJson,
} = require('./http');

const CLEARCUT_BASE = 'https://clearcutradio.app';
const AUDIO_BASE = 'https://audio.clearcutradio.app/';

const SYSTEM_ID = /^[A-Za-z0-9._-]{1,100}$/;
const TALKGROUPS = /^\d{1,12}(,\d{1,12}){0,99}$/;
const TIMESTAMP = /^\d{1,10}$/;
const CALL_ID = /^[A-Za-z0-9._:-]{1,128}$/;
const AUDIO_FILE = /^audio\/[A-Za-z0-9._/-]{1,500}$/;

function requireSystem(value) {
  if (typeof value !== 'string' || !SYSTEM_ID.test(value)) {
    throw new HttpError(400, 'Enter a valid system ID.');
  }
  return value;
}

function requireTalkgroups(value) {
  if (typeof value !== 'string' || !TALKGROUPS.test(value)) {
    throw new HttpError(400, 'Choose at least one talkgroup.');
  }
  return value;
}

function optionalTimestamp(value) {
  if (value === null || value === '') return null;
  if (typeof value !== 'string' || !TIMESTAMP.test(value)) {
    throw new HttpError(400, 'That time range is invalid.');
  }
  return value;
}

function audioUrl(file) {
  if (
    typeof file !== 'string' ||
    !AUDIO_FILE.test(file) ||
    file.split('/').includes('..')
  ) {
    throw new HttpError(400, 'Enter a valid audio file.');
  }
  return AUDIO_BASE + file.slice('audio/'.length);
}

function copyHeaders(upstream, names) {
  const headers = {};
  for (const name of names) {
    const value = upstream.headers.get(name);
    if (value) headers[name] = value;
  }
  return headers;
}

function pipeBody(req, res, upstream) {
  if (req.method === 'HEAD' || !upstream.body) {
    res.end();
    return;
  }
  const source = Readable.fromWeb(upstream.body);
  source.on('error', () => {
    if (!res.writableEnded) res.destroy();
  });
  res.on('close', () => source.destroy());
  source.pipe(res);
}

async function fetchUpstream(url, options, timeoutMs) {
  const signal = options?.signal || AbortSignal.timeout(timeoutMs);
  return fetch(url, { ...options, signal });
}

async function proxyJson(res, url, timeoutMs = 20000) {
  let upstream;
  try {
    upstream = await fetchUpstream(url, {
      headers: { Accept: 'application/json' },
    }, timeoutMs);
  } catch (error) {
    console.error(`Clearcut ${url.pathname}: ${errorDetails(error)}`);
    sendError(res, 502, "Couldn't reach Clearcut.");
    return;
  }
  const text = await upstream.text();
  if (!upstream.ok) {
    sendError(res, upstream.status, `Clearcut returned ${upstream.status}.`);
    return;
  }
  res.writeHead(upstream.status, {
    'Content-Type': upstream.headers.get('content-type') || 'application/json',
    'Cache-Control': 'no-store',
  });
  res.end(text);
}

/**
 * Same-origin access to Clearcut. The Clearcut API sends no CORS headers, so
 * browsers can't call it directly; this forwards only the endpoints the app
 * needs, with strict checks on every parameter.
 */
function createClearcutProxy({ correctionsUrl }) {
  async function handle(req, res, url) {
    const path = url.pathname;
    if (!path.startsWith('/api/clearcut/') && path !== '/api/corrections') {
      return false;
    }

    if (path === '/api/corrections') {
      if (req.method !== 'POST') {
        sendError(res, 405, 'Method not allowed.');
        return true;
      }
      if (!correctionsUrl) {
        sendError(res, 503, 'Transcript corrections are turned off.');
        return true;
      }
      const body = await readJson(req, 16 * 1024);
      let upstream;
      try {
        upstream = await fetchUpstream(
          correctionsUrl,
          {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(body),
          },
          20000,
        );
      } catch {
        sendError(res, 502, "Couldn't reach the corrections server.");
        return true;
      }
      const text = await upstream.text();
      const headers = { 'Cache-Control': 'no-store' };
      const retryAfter = upstream.headers.get('retry-after');
      if (retryAfter) headers['Retry-After'] = retryAfter;
      res.writeHead(upstream.status, {
        'Content-Type':
          upstream.headers.get('content-type') || 'application/json',
        ...headers,
      });
      res.end(text);
      return true;
    }

    const onlyGet = [
      '/api/clearcut/systems',
      '/api/clearcut/talkgroups',
      '/api/clearcut/calls',
      '/api/clearcut/stream',
      '/api/clearcut/audio',
    ];
    if (onlyGet.includes(path) && req.method !== 'GET' && req.method !== 'HEAD') {
      sendError(res, 405, 'Method not allowed.');
      return true;
    }
    if (path === '/api/clearcut/transcribe' && req.method !== 'POST') {
      sendError(res, 405, 'Method not allowed.');
      return true;
    }

    try {
      if (path === '/api/clearcut/systems') {
        await proxyJson(res, new URL('/api/v1/systems', CLEARCUT_BASE));
        return true;
      }

      if (path === '/api/clearcut/talkgroups') {
        const system = requireSystem(url.searchParams.get('system'));
        await proxyJson(
          res,
          new URL(`/api/v1/talkgroups?system=${encodeURIComponent(system)}`, CLEARCUT_BASE),
        );
        return true;
      }

      if (path === '/api/clearcut/calls') {
        const system = requireSystem(url.searchParams.get('system'));
        const talkgroup = requireTalkgroups(url.searchParams.get('talkgroup'));
        const before = optionalTimestamp(url.searchParams.get('before_ts'));
        const after = optionalTimestamp(url.searchParams.get('after_ts'));
        const upstream = new URL('/api/v1/calls', CLEARCUT_BASE);
        upstream.searchParams.set('system', system);
        upstream.searchParams.set('talkgroup', talkgroup);
        if (before) upstream.searchParams.set('before_ts', before);
        if (after) upstream.searchParams.set('after_ts', after);
        await proxyJson(res, upstream);
        return true;
      }

      if (path === '/api/clearcut/stream') {
        const system = requireSystem(url.searchParams.get('system'));
        const talkgroup = requireTalkgroups(url.searchParams.get('talkgroup'));
        const upstream = new URL('/api/v1/stream', CLEARCUT_BASE);
        upstream.searchParams.set('system', system);
        upstream.searchParams.set('talkgroup', talkgroup);

        const controller = new AbortController();
        res.on('close', () => controller.abort());
        let response;
        const connectTimer = setTimeout(() => controller.abort(), 15000);
        try {
          response = await fetch(upstream, {
            headers: {
              Accept: 'text/event-stream',
              'Accept-Encoding': 'identity',
            },
            signal: controller.signal,
          });
        } catch {
          if (!res.headersSent) sendError(res, 502, "Couldn't reach the live stream.");
          return true;
        } finally {
          clearTimeout(connectTimer);
        }
        if (!response.ok || !response.body) {
          sendError(
            res,
            response.status === 200 ? 502 : response.status,
            `The live stream returned ${response.status}.`,
          );
          return true;
        }
        res.writeHead(200, {
          'Content-Type': 'text/event-stream; charset=utf-8',
          'Cache-Control': 'no-cache, no-transform',
          Connection: 'keep-alive',
          'X-Accel-Buffering': 'no',
        });
        res.flushHeaders?.();
        const source = Readable.fromWeb(response.body);
        source.on('error', () => {
          if (!res.writableEnded) res.destroy();
        });
        res.on('close', () => source.destroy());
        source.pipe(res);
        return true;
      }

      if (path === '/api/clearcut/audio') {
        const file = url.searchParams.get('file');
        const upstream = audioUrl(file);
        const headers = {};
        if (req.headers.range) headers.Range = req.headers.range;
        let response;
        try {
          response = await fetchUpstream(
            upstream,
            { method: req.method === 'HEAD' ? 'HEAD' : 'GET', headers },
            60000,
          );
        } catch {
          sendError(res, 502, "Couldn't reach the audio server.");
          return true;
        }
        if (!response.ok && response.status !== 206) {
          sendError(res, response.status, `The audio server returned ${response.status}.`);
          return true;
        }
        res.writeHead(response.status, {
          ...copyHeaders(response, [
            'content-type',
            'content-length',
            'content-range',
            'accept-ranges',
            'etag',
            'last-modified',
          ]),
          'Cache-Control': 'public, max-age=3600',
        });
        pipeBody(req, res, response);
        return true;
      }

      if (path === '/api/clearcut/transcribe') {
        const id = url.searchParams.get('id');
        if (typeof id !== 'string' || !CALL_ID.test(id)) {
          throw new HttpError(400, 'Enter a valid call ID.');
        }
        let upstream;
        try {
          upstream = await fetchUpstream(
            new URL(
              `/api/v1/calls/transcribe?id=${encodeURIComponent(id)}`,
              CLEARCUT_BASE,
            ),
            { method: 'POST' },
            120000,
          );
        } catch {
          sendError(res, 504, "Clearcut didn't finish transcribing in time.");
          return true;
        }
        const text = await upstream.text();
        res.writeHead(upstream.status, {
          'Content-Type':
            upstream.headers.get('content-type') || 'application/json',
          'Cache-Control': 'no-store',
        });
        res.end(text || JSON.stringify({ ok: upstream.ok }));
        return true;
      }
    } catch (error) {
      if (error instanceof HttpError) {
        sendError(res, error.status, error.message);
        return true;
      }
      throw error;
    }

    sendError(res, 404, 'Not found.');
    return true;
  }

  return { handle };
}

module.exports = { createClearcutProxy, audioUrl };
