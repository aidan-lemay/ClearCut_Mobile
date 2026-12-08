'use strict';

const fs = require('node:fs');
const path = require('node:path');

const TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.webmanifest': 'application/manifest+json',
  '.txt': 'text/plain; charset=utf-8',
};

/** Serves the single-page app from [root]. */
function serveStatic(req, res, url, root) {
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.writeHead(405, { Allow: 'GET, HEAD' });
    res.end();
    return;
  }

  let pathname;
  try {
    pathname = decodeURIComponent(url.pathname);
  } catch {
    res.writeHead(400);
    res.end('Bad path');
    return;
  }
  if (pathname === '/') pathname = '/index.html';

  const relative = pathname.replace(/^\/+/, '');
  const file = path.resolve(root, relative);
  const inside = file === root || file.startsWith(root + path.sep);
  if (!inside) {
    res.writeHead(403);
    res.end('Forbidden');
    return;
  }

  let stat;
  try {
    stat = fs.statSync(file);
  } catch {
    res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Not found');
    return;
  }
  if (!stat.isFile()) {
    res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Not found');
    return;
  }

  const extension = path.extname(file).toLowerCase();
  const type = TYPES[extension] || 'application/octet-stream';
  // iOS Home Screen apps keep the app shell aggressively; never reuse it.
  const noStore =
    extension === '.html' ||
    extension === '.js' ||
    extension === '.css' ||
    extension === '.webmanifest';
  res.writeHead(200, {
    'Content-Type': type,
    'Content-Length': stat.size,
    'Cache-Control': noStore ? 'no-store' : 'no-cache',
  });
  if (req.method === 'HEAD') {
    res.end();
    return;
  }
  fs.createReadStream(file)
    .on('error', () => {
      if (!res.headersSent) res.writeHead(500);
      res.destroy();
    })
    .pipe(res);
}

module.exports = { serveStatic };
