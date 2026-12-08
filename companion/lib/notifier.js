'use strict';

const { matchingKeywords, watches, cap } = require('./rules');

const DEFAULT_CLEARCUT_BASE = 'https://clearcutradio.app';
const CONNECT_TIMEOUT_MS = 15_000;
const IDLE_TIMEOUT_MS = 150_000;
const STABLE_CONNECTION_MS = 30_000;
const MAX_RETRY_MS = 30_000;
const RECENT_LIMIT = 5000;
const PUSHED_LIMIT = RECENT_LIMIT * 4;

/**
 * Keeps one Clearcut stream per watched system and sends Web Push to each
 * account's one active browser subscription. Rules are shared by account;
 * only the active device receives pushes.
 */
function createNotifier({
  store,
  push,
  baseUrl = process.env.CLEARCUT_BASE || DEFAULT_CLEARCUT_BASE,
}) {
  const streams = new Map();
  const rootCallIds = new Map();
  const pushed = new Set();
  let stopped = false;

  function remember(callId, rootId) {
    rootCallIds.set(callId, rootId);
    if (rootCallIds.size > RECENT_LIMIT) {
      rootCallIds.delete(rootCallIds.keys().next().value);
    }
  }

  function markPushed(key) {
    if (pushed.has(key)) return false;
    pushed.add(key);
    if (pushed.size > PUSHED_LIMIT) {
      pushed.delete(pushed.values().next().value);
    }
    return true;
  }

  function desiredTalkgroups() {
    const desired = new Map();
    for (const { userId } of store.activeSubscriptions()) {
      for (const rule of store.notificationState(userId).rules) {
        if (!rule.enabled) continue;
        let talkgroups = desired.get(rule.systemId);
        if (!talkgroups) {
          talkgroups = new Set();
          desired.set(rule.systemId, talkgroups);
        }
        for (const talkgroup of rule.talkgroups) {
          talkgroups.add(talkgroup.id);
        }
      }
    }
    return desired;
  }

  function sameTalkgroups(stream, next) {
    return (
      next &&
      next.size === stream.talkgroups.size &&
      [...next].every((id) => stream.talkgroups.has(id))
    );
  }

  function stopStream(system, stream) {
    stream.stopped = true;
    clearTimeout(stream.retry);
    clearTimeout(stream.idle);
    if (stream.controller) stream.controller.abort();
    if (streams.get(system) === stream) streams.delete(system);
  }

  function refresh() {
    if (stopped) return;
    const desired = desiredTalkgroups();
    for (const [system, stream] of streams) {
      if (!sameTalkgroups(stream, desired.get(system))) {
        stopStream(system, stream);
      }
    }
    for (const [system, talkgroups] of desired) {
      if (!streams.has(system)) {
        startStream(system, talkgroups);
      }
    }
  }

  function startStream(system, talkgroups) {
    const stream = {
      talkgroups: new Set(talkgroups),
      controller: null,
      retry: null,
      idle: null,
      failures: 0,
      stopped: false,
    };
    streams.set(system, stream);
    console.log(
      `Notifications: watching ${talkgroups.size} talkgroups on ${system}`,
    );
    connect(system, stream);
  }

  function handleSseBlock(system, block) {
    const data = [];
    for (const line of block.split('\n')) {
      if (!line.startsWith('data:')) continue;
      let value = line.slice(5);
      if (value.startsWith(' ')) value = value.slice(1);
      data.push(value);
    }
    if (data.length === 0) return;
    let event;
    try {
      event = JSON.parse(data.join('\n'));
    } catch {
      return;
    }
    if (event && typeof event === 'object') {
      handleEvent(system, event).catch((error) => {
        console.error('Notification event:', error);
      });
    }
  }

  async function connect(system, stream) {
    if (stopped || stream.stopped) return;
    const controller = new AbortController();
    stream.controller = controller;
    let connectedAt = null;
    let connectTimer = setTimeout(
      () => controller.abort(),
      CONNECT_TIMEOUT_MS,
    );
    let buffer = '';

    function resetIdle() {
      clearTimeout(stream.idle);
      stream.idle = setTimeout(() => controller.abort(), IDLE_TIMEOUT_MS);
    }

    try {
      const url = new URL('/api/v1/stream', baseUrl);
      url.searchParams.set('system', system);
      url.searchParams.set('talkgroup', [...stream.talkgroups].join(','));
      const response = await fetch(url, {
        headers: {
          Accept: 'text/event-stream',
          'Accept-Encoding': 'identity',
        },
        signal: controller.signal,
      });
      clearTimeout(connectTimer);
      if (!response.ok || !response.body) {
        throw new Error(`stream returned ${response.status}`);
      }
      connectedAt = Date.now();
      resetIdle();
      const reader = response.body.getReader();
      const decoder = new TextDecoder();
      while (!stopped && !stream.stopped) {
        const { value, done } = await reader.read();
        if (done) break;
        resetIdle();
        buffer += decoder.decode(value, { stream: true });
        for (;;) {
          const boundary = buffer.match(/\r?\n\r?\n/);
          if (!boundary) break;
          const block = buffer.slice(0, boundary.index);
          buffer = buffer.slice(boundary.index + boundary[0].length);
          handleSseBlock(system, block);
        }
      }
    } catch (error) {
      if (!stream.stopped && !stopped) {
        console.error(`Notifications: ${system} stream: ${error.message}`);
      }
    } finally {
      clearTimeout(connectTimer);
      clearTimeout(stream.idle);
      stream.idle = null;
      controller.abort();
    }

    if (stopped || stream.stopped || streams.get(system) !== stream) return;
    const lasted =
      connectedAt !== null && Date.now() - connectedAt >= STABLE_CONNECTION_MS;
    stream.failures = lasted ? 0 : Math.min(stream.failures + 1, 5);
    const delay =
      stream.failures === 0
        ? 1000
        : Math.min(1000 * 2 ** (stream.failures - 1), MAX_RETRY_MS);
    stream.retry = setTimeout(() => connect(system, stream), delay);
  }

  async function handleEvent(system, event) {
    const upload = event.upload;
    const transcript = event.transcript;
    let kind;
    let callId;
    let talkgroup;
    let text = '';
    let talkgroupName = null;
    let startTime = null;

    if (
      upload &&
      typeof upload === 'object' &&
      typeof upload.id === 'string' &&
      Number.isInteger(upload.talkgroup)
    ) {
      kind = 'call';
      callId = upload.id;
      talkgroup = upload.talkgroup;
      startTime = Number.isInteger(upload.startTime) ? upload.startTime : null;
      talkgroupName =
        typeof upload.talkgroupName === 'string'
          ? upload.talkgroupName
          : null;
      const replaced = upload.replacesCallIds;
      const first = Array.isArray(replaced)
        ? replaced.find((id) => typeof id === 'string')
        : null;
      remember(callId, rootCallIds.get(first) || first || callId);
    } else if (
      transcript &&
      typeof transcript === 'object' &&
      typeof transcript.callId === 'string' &&
      Number.isInteger(transcript.talkgroup)
    ) {
      kind = 'transcript';
      callId = transcript.callId;
      talkgroup = transcript.talkgroup;
      text =
        typeof transcript.text === 'string' ? transcript.text.trim() : '';
      talkgroupName =
        typeof transcript.talkgroupName === 'string'
          ? transcript.talkgroupName
          : null;
      if (!text) return;
    } else {
      return;
    }

    const rootId = rootCallIds.get(callId) || callId;
    const active = store.activeSubscriptions();
    for (const { userId, subscription } of active) {
      const state = store.notificationState(userId);
      const matched = [];
      const keywords = new Set();
      for (const rule of state.rules) {
        if (!watches(rule, system, talkgroup)) continue;
        if (kind === 'call') {
          if (rule.mode === 'all') matched.push(rule);
        } else if (rule.mode === 'keywords') {
          const found = matchingKeywords(rule, text);
          if (found.length) {
            matched.push(rule);
            for (const keyword of found) keywords.add(keyword);
          }
        } else {
          matched.push(rule);
        }
      }
      if (matched.length === 0) continue;
      if (!markPushed(`${subscription.id}|${kind}|${rootId}`)) continue;

      const talkgroupLabel =
        talkgroupName ||
        matched[0].talkgroups.find((item) => item.id === talkgroup)?.name ||
        `Talkgroup ${talkgroup}`;
      const title = `Clearcut: ${cap(talkgroupLabel, 80)}`;
      const body =
        kind === 'transcript' ? cap(text) : `New call on ${cap(talkgroupLabel, 200)}`;
      const payload = {
        type: kind,
        title,
        body,
        tag: rootId,
        url:
          `/#/listen?system=${encodeURIComponent(system)}` +
          `&tg=${talkgroup}`,
        systemId: system,
        talkgroupId: String(talkgroup),
        talkgroupName: cap(talkgroupLabel, 200),
        callId,
        rules: cap(matched.map((rule) => rule.name).join(', '), 200),
        keywords: cap([...keywords].join(', '), 200),
        timestamp: Date.now(),
        ...(startTime !== null ? { startTime: String(startTime) } : {}),
      };

      const result = await push.send(subscription, payload);
      if (result.ok) {
        store.markSubscriptionResult(userId, subscription.id, {
          pushedAt: new Date().toISOString(),
          error: null,
        });
      } else if (result.gone) {
        console.log(
          `Notifications: removing ${subscription.label} for @${userId}: ` +
            'its push endpoint is gone',
        );
        store.removeSubscription(userId, subscription.id);
        refresh();
      } else {
        console.error(
          `Notifications: push to ${subscription.label} failed: ` +
            `${result.statusCode} ${result.message}`,
        );
        store.markSubscriptionResult(userId, subscription.id, {
          error: result.message || 'Push failed.',
        });
      }
    }
  }

  async function sendTest(userId) {
    const active = store
      .activeSubscriptions()
      .find((item) => item.userId === userId);
    if (!active) {
      return { error: 'No device is set to receive notifications.' };
    }
    const result = await push.send(active.subscription, {
      type: 'test',
      title: 'Clearcut test',
      body: 'Notifications on this device are working.',
      tag: `test-${Date.now()}`,
      url: '/#/notifications',
      timestamp: Date.now(),
    });
    if (result.ok) {
      store.markSubscriptionResult(userId, active.subscription.id, {
        pushedAt: new Date().toISOString(),
        error: null,
      });
      return { ok: true };
    }
    console.error(
      `Notifications: test push failed: ${result.statusCode} ${result.message}`,
    );
    if (result.gone) {
      store.removeSubscription(userId, active.subscription.id);
      refresh();
    }
    return {
      error: result.gone
        ? 'This device is no longer subscribed. Enable notifications again.'
        : `The push service rejected the test: ${result.statusCode} ` +
          `${result.message}`,
    };
  }

  function start() {
    refresh();
  }

  function stop() {
    stopped = true;
    for (const [system, stream] of streams) {
      stopStream(system, stream);
    }
    streams.clear();
  }

  return { start, stop, refresh, sendTest, handleEvent };
}

module.exports = { createNotifier };
