#!/usr/bin/env node
'use strict';

const http = require('node:http');
const path = require('node:path');

const DATA_DIR = path.resolve(
  process.env.DATA_DIR || path.join(__dirname, 'data'),
);
const ADMIN_SOCKET =
  process.env.ADMIN_SOCKET === 'off'
    ? ''
    : path.resolve(
        process.env.ADMIN_SOCKET || path.join(DATA_DIR, 'admin.sock'),
      );

const MIN_PASSWORD = 8;
const MAX_PASSWORD = 200;

function usage() {
  console.log(`Manage Clearcut Web accounts.

Usage:
  node admin.js list
  node admin.js search <text>
  node admin.js delete <username|id> [--yes]
  node admin.js passwd <username|id> [--password-stdin]

The companion server must be running. In Docker:
  docker exec -it clearcut-companion node admin.js list

Passwords are read from a hidden prompt unless --password-stdin is used.`);
}

function request(method, pathname, body) {
  if (!ADMIN_SOCKET) {
    return Promise.reject(
      new Error('The admin socket is turned off (ADMIN_SOCKET=off).'),
    );
  }
  return new Promise((resolve, reject) => {
    const payload = body === undefined ? null : JSON.stringify(body);
    const req = http.request(
      {
        socketPath: ADMIN_SOCKET,
        path: pathname,
        method,
        headers: payload
          ? {
              'Content-Type': 'application/json',
              'Content-Length': Buffer.byteLength(payload),
            }
          : {},
        timeout: 5000,
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let parsed = null;
          try {
            parsed = text ? JSON.parse(text) : null;
          } catch {
            reject(new Error('The admin server returned invalid JSON.'));
            return;
          }
          if (res.statusCode < 200 || res.statusCode >= 300) {
            reject(
              new Error(
                parsed?.error || `The admin request failed (${res.statusCode}).`,
              ),
            );
            return;
          }
          resolve(parsed);
        });
      },
    );
    req.on('timeout', () => {
      req.destroy(new Error('The admin server did not answer.'));
    });
    req.on('error', (error) => {
      if (error.code === 'ENOENT' || error.code === 'ECONNREFUSED') {
        reject(
          new Error(
            `Couldn't reach the admin socket at ${ADMIN_SOCKET}. ` +
              'Start the companion first.',
          ),
        );
        return;
      }
      reject(error);
    });
    if (payload) req.write(payload);
    req.end();
  });
}

function printUsers(users) {
  if (users.length === 0) {
    console.log('No users.');
    return;
  }
  const headers = ['ID', 'USERNAME', 'CREATED', 'FAVORITES', 'SESSIONS'];
  const rows = users.map((user) => [
    user.id,
    user.username,
    String(user.createdAt || '').slice(0, 10) || '-',
    String(user.favorites),
    String(user.sessions),
  ]);
  const widths = headers.map((header, index) =>
    Math.max(header.length, ...rows.map((row) => row[index].length)),
  );
  const line = (cells) =>
    cells
      .map((cell, index) => cell.padEnd(widths[index]))
      .join('  ')
      .trimEnd();
  console.log(line(headers));
  console.log(line(widths.map((width) => '-'.repeat(width))));
  for (const row of rows) console.log(line(row));
}

async function lookup(target) {
  const data = await request(
    'GET',
    `/users?q=${encodeURIComponent(target)}`,
  );
  const key = target.toLowerCase();
  const user = data.users.find(
    (candidate) =>
      candidate.id === target || candidate.username.toLowerCase() === key,
  );
  if (!user) {
    throw new Error(`No user matches "${target}". Run list or search.`);
  }
  return user;
}

async function confirm(question) {
  if (!process.stdin.isTTY) {
    throw new Error('Use --yes to delete without a prompt.');
  }
  const readline = require('node:readline/promises');
  const rl = readline.createInterface({
    input: process.stdin,
    output: process.stdout,
  });
  try {
    const answer = await rl.question(question);
    return /^y(es)?$/i.test(answer.trim());
  } finally {
    rl.close();
  }
}

function readStdin() {
  return new Promise((resolve, reject) => {
    const chunks = [];
    process.stdin.on('data', (chunk) => chunks.push(chunk));
    process.stdin.on('end', () =>
      resolve(Buffer.concat(chunks).toString('utf8')),
    );
    process.stdin.on('error', reject);
    process.stdin.resume();
  });
}

function readHidden(prompt) {
  return new Promise((resolve, reject) => {
    const stdin = process.stdin;
    if (!stdin.isTTY) {
      reject(
        new Error('No terminal for a password. Use --password-stdin.'),
      );
      return;
    }
    process.stdout.write(prompt);
    stdin.setRawMode(true);
    stdin.resume();
    stdin.setEncoding('utf8');
    let value = '';
    let done = false;

    function finish(error) {
      if (done) return;
      done = true;
      stdin.setRawMode(false);
      stdin.pause();
      stdin.off('data', onData);
      process.stdout.write('\n');
      if (error) reject(error);
      else resolve(value);
    }

    function onData(chunk) {
      for (const character of chunk) {
        if (character === '\u0003') {
          finish(new Error('Cancelled.'));
          return;
        }
        if (character === '\r' || character === '\n') {
          finish();
          return;
        }
        if (character === '\u007f' || character === '\b') {
          value = value.slice(0, -1);
          continue;
        }
        if (character === '\u001b') continue;
        if (character >= ' ') value += character;
      }
    }

    stdin.on('data', onData);
  });
}

function checkPassword(password) {
  if (password.length < MIN_PASSWORD) {
    throw new Error(`Passwords must be at least ${MIN_PASSWORD} characters.`);
  }
  if (password.length > MAX_PASSWORD) {
    throw new Error('That password is too long.');
  }
  return password;
}

async function readNewPassword(passwordStdin) {
  if (passwordStdin) {
    return checkPassword((await readStdin()).replace(/\r?\n$/, ''));
  }
  const first = await readHidden('New password: ');
  const second = await readHidden('Repeat password: ');
  if (first !== second) throw new Error('The passwords do not match.');
  return checkPassword(first);
}

async function main() {
  const args = process.argv.slice(2);
  const knownFlags = new Set(['--yes', '--password-stdin', '--help']);
  const flags = new Set();
  const positional = [];
  for (const arg of args) {
    if (knownFlags.has(arg)) flags.add(arg);
    else positional.push(arg);
  }

  const command = positional.shift();
  if (!command || command === 'help' || flags.has('--help')) {
    usage();
    return;
  }

  if (command === 'list') {
    if (positional.length > 0) throw new Error('list takes no arguments.');
    const data = await request('GET', '/users');
    printUsers(data.users);
    return;
  }

  if (command === 'search') {
    const query = positional.join(' ').trim();
    if (!query) throw new Error('Search for a username or ID.');
    const data = await request(
      'GET',
      `/users?q=${encodeURIComponent(query)}`,
    );
    if (data.users.length === 0) {
      console.log(`No users match "${query}".`);
      return;
    }
    printUsers(data.users);
    return;
  }

  if (command === 'delete') {
    const target = positional.shift();
    if (!target || positional.length > 0) {
      throw new Error('Delete one user by username or ID.');
    }
    const user = await lookup(target);
    if (!flags.has('--yes')) {
      const ok = await confirm(
        `Delete ${user.username} (${user.id}) and their favorites? [y/N] `,
      );
      if (!ok) {
        console.log('Canceled.');
        return;
      }
    }
    const data = await request(
      'DELETE',
      `/users/${encodeURIComponent(user.id)}`,
    );
    const removed = data.removed;
    console.log(
      `Deleted ${removed.user.username} (${removed.user.id}): ` +
        `${removed.favorites} favorite(s), ${removed.sessions} session(s).`,
    );
    return;
  }

  if (command === 'passwd') {
    const target = positional.shift();
    if (!target || positional.length > 0) {
      throw new Error('Set the password for one user by username or ID.');
    }
    const user = await lookup(target);
    const password = await readNewPassword(flags.has('--password-stdin'));
    const data = await request(
      'POST',
      `/users/${encodeURIComponent(user.id)}/password`,
      { password },
    );
    console.log(
      `Password changed for ${data.user.username}. ` +
        `Signed out ${data.revoked} session(s).` +
        (data.devices
          ? ` Removed ${data.devices} notification device(s).`
          : ''),
    );
    return;
  }

  throw new Error(`Unknown command "${command}". Run node admin.js help.`);
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
