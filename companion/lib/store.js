'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const SCRYPT_OPTIONS = { N: 16384, r: 8, p: 1, maxmem: 64 * 1024 * 1024 };
const KEY_LENGTH = 64;
const SALT_BYTES = 16;
const MAX_SESSIONS_PER_USER = 10;

function randomId(bytes = 18) {
  return crypto.randomBytes(bytes).toString('base64url');
}

function hashToken(token) {
  return crypto.createHash('sha256').update(token).digest('hex');
}

function hashPassword(password, salt) {
  return crypto
    .scryptSync(password, salt, KEY_LENGTH, SCRYPT_OPTIONS)
    .toString('hex');
}

function verifyPassword(password, salt, expectedHex) {
  const candidate = Buffer.from(hashPassword(password, salt), 'hex');
  const expected = Buffer.from(expectedHex, 'hex');
  return (
    candidate.length === expected.length &&
    crypto.timingSafeEqual(candidate, expected)
  );
}

function newUser(username, password) {
  const salt = crypto.randomBytes(SALT_BYTES).toString('hex');
  return {
    id: `u${randomId(12)}`,
    username,
    usernameKey: username.toLowerCase(),
    salt,
    hash: hashPassword(password, salt),
    createdAt: new Date().toISOString(),
  };
}

function publicUser(user) {
  return {
    id: user.id,
    username: user.username,
    createdAt: user.createdAt,
  };
}

/** Users, sessions and favorites, kept in one small JSON file. */
class Store {
  constructor(dir) {
    this.dir = dir;
    this.file = path.join(dir, 'companion.json');
    this.data = { version: 1, users: [], sessions: {}, favorites: {} };
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    try {
      fs.chmodSync(dir, 0o700);
    } catch {
      // A bind mount may not allow changing its permissions.
    }
    this.load();
    this.pruneSessions();
    this.save();
  }

  load() {
    if (!fs.existsSync(this.file)) return;
    const parsed = JSON.parse(fs.readFileSync(this.file, 'utf8'));
    if (
      !parsed ||
      typeof parsed !== 'object' ||
      !Array.isArray(parsed.users) ||
      typeof parsed.sessions !== 'object' ||
      typeof parsed.favorites !== 'object'
    ) {
      throw new Error(`${this.file} isn't a valid companion data file.`);
    }
    this.data = {
      version: 1,
      users: parsed.users,
      sessions: parsed.sessions || {},
      favorites: parsed.favorites || {},
    };
  }

  /** Writes atomically, so a crash can't leave a half-written file. */
  save() {
    const temporary = `${this.file}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(this.data, null, 2)}\n`, {
      mode: 0o600,
    });
    fs.renameSync(temporary, this.file);
  }

  pruneSessions(now = Date.now()) {
    let changed = false;
    for (const [key, session] of Object.entries(this.data.sessions)) {
      if (!session || typeof session.expiresAt !== 'number' || session.expiresAt <= now) {
        delete this.data.sessions[key];
        changed = true;
      }
    }
    return changed;
  }

  findUserByName(username) {
    const key = username.toLowerCase();
    return this.data.users.find((user) => user.usernameKey === key) || null;
  }

  /** Finds a user by exact username (any case) or exact ID. */
  findUser(idOrName) {
    const key = String(idOrName || '').toLowerCase();
    return (
      this.data.users.find(
        (user) => user.id === idOrName || user.usernameKey === key,
      ) || null
    );
  }

  sessionCount(userId, now = Date.now()) {
    return Object.values(this.data.sessions).filter(
      (session) =>
        session &&
        session.userId === userId &&
        typeof session.expiresAt === 'number' &&
        session.expiresAt > now,
    ).length;
  }

  userSummary(user) {
    const favorites = this.data.favorites[user.id];
    return {
      ...publicUser(user),
      favorites: Array.isArray(favorites) ? favorites.length : 0,
      sessions: this.sessionCount(user.id),
    };
  }

  /** Sorted by username, optionally filtered by name or ID. */
  listUsers(query = '') {
    const term = String(query || '').trim().toLowerCase();
    return this.data.users
      .filter(
        (user) =>
          !term ||
          user.usernameKey.includes(term) ||
          user.id.toLowerCase().includes(term),
      )
      .sort((a, b) => a.username.localeCompare(b.username))
      .map((user) => this.userSummary(user));
  }

  /** Removes the user, their favorites, and all of their sessions. */
  deleteUser(idOrName) {
    const user = this.findUser(idOrName);
    if (!user) return null;
    const favorites = Array.isArray(this.data.favorites[user.id])
      ? this.data.favorites[user.id].length
      : 0;
    const sessions = Object.values(this.data.sessions).filter(
      (session) => session && session.userId === user.id,
    ).length;
    this.data.users = this.data.users.filter((item) => item.id !== user.id);
    delete this.data.favorites[user.id];
    for (const [key, session] of Object.entries(this.data.sessions)) {
      if (session && session.userId === user.id) delete this.data.sessions[key];
    }
    this.save();
    return { user: publicUser(user), favorites, sessions };
  }

  /** Sets a new password and signs the user out everywhere. */
  setPassword(idOrName, password) {
    const user = this.findUser(idOrName);
    if (!user) return null;
    const salt = crypto.randomBytes(SALT_BYTES).toString('hex');
    user.salt = salt;
    user.hash = hashPassword(password, salt);
    let revoked = 0;
    for (const [key, session] of Object.entries(this.data.sessions)) {
      if (session && session.userId === user.id) {
        delete this.data.sessions[key];
        revoked += 1;
      }
    }
    this.save();
    return { user: publicUser(user), revoked };
  }

  /** Returns null if the name is taken. */
  createUser(username, password) {
    if (this.findUserByName(username)) return null;
    const user = newUser(username, password);
    this.data.users.push(user);
    this.save();
    return user;
  }

  authenticate(username, password) {
    const user = this.findUserByName(username);
    if (!user) return null;
    return verifyPassword(password, user.salt, user.hash) ? user : null;
  }

  createSession(userId, lifetimeMs) {
    const now = Date.now();
    this.pruneSessions(now);
    const mine = Object.entries(this.data.sessions)
      .filter(([, session]) => session.userId === userId)
      .sort((a, b) => a[1].createdAt - b[1].createdAt);
    for (const [key] of mine.slice(0, Math.max(0, mine.length - MAX_SESSIONS_PER_USER + 1))) {
      delete this.data.sessions[key];
    }
    const token = randomId(32);
    this.data.sessions[hashToken(token)] = {
      userId,
      createdAt: now,
      expiresAt: now + lifetimeMs,
    };
    this.save();
    return token;
  }

  userForToken(token) {
    if (!token) return null;
    const session = this.data.sessions[hashToken(token)];
    if (!session || session.expiresAt <= Date.now()) {
      if (session) {
        delete this.data.sessions[hashToken(token)];
        this.save();
      }
      return null;
    }
    return this.data.users.find((user) => user.id === session.userId) || null;
  }

  destroySession(token) {
    if (!token) return;
    const key = hashToken(token);
    if (this.data.sessions[key]) {
      delete this.data.sessions[key];
      this.save();
    }
  }

  favoritesFor(userId) {
    const favorites = this.data.favorites[userId];
    return Array.isArray(favorites) ? favorites : [];
  }

  setFavorites(userId, favorites) {
    this.data.favorites[userId] = favorites;
    this.save();
  }
}

module.exports = { Store, publicUser };
