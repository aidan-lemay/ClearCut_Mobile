'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const SCRYPT_OPTIONS = { N: 16384, r: 8, p: 1, maxmem: 64 * 1024 * 1024 };
const KEY_LENGTH = 64;
const SALT_BYTES = 16;
const MAX_SESSIONS_PER_USER = 10;
const MAX_SUBSCRIPTIONS_PER_USER = 10;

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

function publicSubscription(subscription, activeId) {
  return {
    id: subscription.id,
    label: subscription.label,
    createdAt: subscription.createdAt,
    updatedAt: subscription.updatedAt,
    lastPushAt: subscription.lastPushAt || null,
    active: subscription.id === activeId,
  };
}

/** Users, sessions and favorites, kept in one small JSON file. */
class Store {
  constructor(dir) {
    this.dir = dir;
    this.file = path.join(dir, 'companion.json');
    this.data = {
      version: 1,
      users: [],
      sessions: {},
      favorites: {},
      notifications: {},
      aliases: {},
      vapid: null,
    };
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    try {
      fs.chmodSync(dir, 0o700);
    } catch {
      // A bind mount may not allow changing its permissions.
    }
    this.saveTimer = null;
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
      notifications:
        parsed.notifications && typeof parsed.notifications === 'object'
          ? parsed.notifications
          : {},
      aliases:
        parsed.aliases &&
        typeof parsed.aliases === 'object' &&
        !Array.isArray(parsed.aliases)
          ? parsed.aliases
          : {},
      vapid:
        parsed.vapid &&
        typeof parsed.vapid.publicKey === 'string' &&
        typeof parsed.vapid.privateKey === 'string'
          ? parsed.vapid
          : null,
    };
  }

  /** Writes atomically, so a crash can't leave a half-written file. */
  save() {
    if (this.saveTimer) {
      clearTimeout(this.saveTimer);
      this.saveTimer = null;
    }
    const temporary = `${this.file}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(this.data, null, 2)}\n`, {
      mode: 0o600,
    });
    fs.renameSync(temporary, this.file);
  }

  /** Saves later, so rapid push timestamps aren't one write each. */
  scheduleSave(delay = 2000) {
    if (this.saveTimer) return;
    this.saveTimer = setTimeout(() => {
      this.saveTimer = null;
      this.save();
    }, delay);
    this.saveTimer.unref?.();
  }

  flush() {
    if (this.saveTimer) this.save();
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
    delete this.data.notifications[user.id];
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
    const state = this.notificationState(user.id, true);
    const devices = state.subscriptions.length;
    state.subscriptions = [];
    state.activeSubscriptionId = null;
    this.save();
    return { user: publicUser(user), revoked, devices };
  }

  getVapid() {
    return this.data.vapid;
  }

  setVapid(vapid) {
    this.data.vapid = vapid;
    this.save();
  }

  notificationState(userId, create = false) {
    let state = this.data.notifications[userId];
    if (!state || typeof state !== 'object') {
      if (!create) {
        return { rules: [], subscriptions: [], activeSubscriptionId: null };
      }
      state = { rules: [], subscriptions: [], activeSubscriptionId: null };
      this.data.notifications[userId] = state;
    }
    if (!Array.isArray(state.rules)) state.rules = [];
    if (!Array.isArray(state.subscriptions)) state.subscriptions = [];
    if (typeof state.activeSubscriptionId !== 'string') {
      state.activeSubscriptionId = null;
    }
    return state;
  }

  rulesFor(userId) {
    return this.notificationState(userId).rules;
  }

  setRules(userId, rules) {
    const state = this.notificationState(userId, true);
    state.rules = rules;
    this.save();
  }

  subscriptionsFor(userId) {
    return this.notificationState(userId).subscriptions;
  }

  publicSubscriptionsFor(userId) {
    const state = this.notificationState(userId);
    return state.subscriptions.map((subscription) =>
      publicSubscription(subscription, state.activeSubscriptionId),
    );
  }

  /**
   * Adds or refreshes this browser's subscription and makes it the one active
   * device. A subscription endpoint belongs to one account at a time, so
   * signing into another account in the same browser moves it.
   */
  addSubscription(userId, subscription, label) {
    const now = new Date().toISOString();
    const state = this.notificationState(userId, true);
    let stored = state.subscriptions.find(
      (item) => item.endpoint === subscription.endpoint,
    );
    if (!stored && state.subscriptions.length >= MAX_SUBSCRIPTIONS_PER_USER) {
      return null;
    }

    // A browser subscription belongs to one account at a time.
    for (const [otherId, other] of Object.entries(this.data.notifications)) {
      if (otherId === userId) continue;
      if (!other || !Array.isArray(other.subscriptions)) continue;
      other.subscriptions = other.subscriptions.filter(
        (item) => item.endpoint !== subscription.endpoint,
      );
      if (
        other.activeSubscriptionId &&
        !other.subscriptions.some(
          (item) => item.id === other.activeSubscriptionId,
        )
      ) {
        other.activeSubscriptionId = null;
      }
    }

    if (!stored) {
      stored = {
        id: `s${randomId(12)}`,
        endpoint: subscription.endpoint,
        keys: {
          p256dh: subscription.keys.p256dh,
          auth: subscription.keys.auth,
        },
        label,
        createdAt: now,
        updatedAt: now,
        lastPushAt: null,
      };
      state.subscriptions.push(stored);
    } else {
      stored.keys = {
        p256dh: subscription.keys.p256dh,
        auth: subscription.keys.auth,
      };
      stored.label = label;
      stored.updatedAt = now;
      stored.lastPushAt = null;
    }
    state.activeSubscriptionId = stored.id;
    this.save();
    return publicSubscription(stored, state.activeSubscriptionId);
  }

  setActiveSubscription(userId, id) {
    const state = this.notificationState(userId);
    const subscription = state.subscriptions.find((item) => item.id === id);
    if (!subscription) return null;
    state.activeSubscriptionId = subscription.id;
    this.save();
    return publicSubscription(subscription, state.activeSubscriptionId);
  }

  removeSubscription(userId, id) {
    const state = this.notificationState(userId);
    const before = state.subscriptions.length;
    state.subscriptions = state.subscriptions.filter((item) => item.id !== id);
    if (state.subscriptions.length === before) return false;
    if (state.activeSubscriptionId === id) state.activeSubscriptionId = null;
    this.save();
    return true;
  }

  markSubscriptionResult(userId, id, { pushedAt = null, error = null } = {}) {
    const state = this.notificationState(userId);
    const subscription = state.subscriptions.find((item) => item.id === id);
    if (!subscription) return;
    if (pushedAt) subscription.lastPushAt = pushedAt;
    if (error !== undefined) subscription.lastError = error;
    this.scheduleSave();
  }

  /** Every account's active subscription, for the notification watcher. */
  activeSubscriptions() {
    const active = [];
    for (const [userId, state] of Object.entries(this.data.notifications)) {
      if (!state || !state.activeSubscriptionId) continue;
      if (!Array.isArray(state.subscriptions)) continue;
      const subscription = state.subscriptions.find(
        (item) => item.id === state.activeSubscriptionId,
      );
      if (subscription) active.push({ userId, subscription });
    }
    return active;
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

  /** A system's manual radio aliases and when they last changed. */
  aliasTable(systemId) {
    const table = this.data.aliases[systemId];
    if (!table || typeof table !== 'object' || Array.isArray(table)) {
      return { updatedAt: null, aliases: {} };
    }
    return {
      updatedAt:
        typeof table.updatedAt === 'string' ? table.updatedAt : null,
      aliases:
        table.aliases &&
        typeof table.aliases === 'object' &&
        !Array.isArray(table.aliases)
          ? table.aliases
          : {},
    };
  }

  setAliases(systemId, aliases) {
    const updatedAt = new Date().toISOString();
    this.data.aliases[systemId] = { updatedAt, aliases };
    this.save();
    return { updatedAt, aliases };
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
