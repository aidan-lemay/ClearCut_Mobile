'use strict';

(() => {
  const STORAGE = 'clearcut.web.';
  const SYSTEM_ID = /^[A-Za-z0-9._-]{1,100}$/;
  const MAX_FAVORITES = 200;
  const MAX_TALKGROUPS = 100;
  const MAX_RULES = 50;
  const MAX_RULE_SYSTEMS = 10;
  const MAX_RULE_TALKGROUPS = 1000;
  const MAX_RULE_KEYWORDS = 50;
  const MAX_RULE_SOURCES = 100;
  const MAX_SOURCE_ALIAS = 100;
  const SOURCE_ID = /^[1-9]\d{0,19}$/;
  const RULE_ID = /^[A-Za-z0-9._:-]{8,100}$/;
  const BACKUP_FORMAT = 'clearcut_mobile';
  const BACKUP_VERSION = 1;

  const $ = (selector, root = document) => root.querySelector(selector);
  const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];

  function esc(value) {
    return String(value ?? '').replace(/[&<>"']/g, (character) => {
      switch (character) {
        case '&': return '&amp;';
        case '<': return '&lt;';
        case '>': return '&gt;';
        case '"': return '&quot;';
        default: return '&#39;';
      }
    });
  }

  const storage = {
    get(key, fallback) {
      try {
        const value = localStorage.getItem(STORAGE + key);
        return value === null ? fallback : JSON.parse(value);
      } catch {
        return fallback;
      }
    },
    set(key, value) {
      try {
        localStorage.setItem(STORAGE + key, JSON.stringify(value));
      } catch {
        toast('This browser could not save that.', 'error');
      }
    },
  };

  class ApiError extends Error {
    constructor(message, status, data) {
      super(message);
      this.status = status;
      this.data = data;
    }
  }

  async function api(path, { method = 'GET', body, headers = {} } = {}) {
    const response = await fetch(path, {
      method,
      credentials: 'same-origin',
      headers: {
        ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}),
        ...headers,
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
    let data = null;
    const text = await response.text();
    if (text) {
      try {
        data = JSON.parse(text);
      } catch {
        data = null;
      }
    }
    if (!response.ok) {
      throw new ApiError(
        data && typeof data.error === 'string'
          ? data.error
          : `Request failed (${response.status}).`,
        response.status,
        data,
      );
    }
    return data;
  }

  function copyFavorites(list) {
    return list.map((favorite) => ({
      systemId: favorite.systemId,
      ...(favoriteCustomName(favorite)
        ? { name: favoriteCustomName(favorite) }
        : {}),
      talkgroups: favorite.talkgroups.map((tg) => ({ id: tg.id, name: tg.name })),
    }));
  }

  function normalizeFavorites(value) {
    if (!Array.isArray(value)) throw new Error('Favorites must be a list.');
    if (value.length > MAX_FAVORITES) {
      throw new Error(`Keep at most ${MAX_FAVORITES} favorites.`);
    }
    const seen = new Set();
    const favorites = [];
    for (const favorite of value) {
      if (
        !favorite ||
        typeof favorite !== 'object' ||
        typeof favorite.systemId !== 'string' ||
        !SYSTEM_ID.test(favorite.systemId) ||
        !Array.isArray(favorite.talkgroups) ||
        favorite.talkgroups.length === 0
      ) {
        throw new Error('One of the favorites in that file is damaged.');
      }
      if (favorite.talkgroups.length > MAX_TALKGROUPS) {
        throw new Error(
          `Keep at most ${MAX_TALKGROUPS} talkgroups in a favorite.`,
        );
      }
      const ids = new Set();
      const talkgroups = [];
      for (const tg of favorite.talkgroups) {
        if (!tg || typeof tg !== 'object' || !Number.isInteger(tg.id)) {
          throw new Error('One of the favorites in that file is damaged.');
        }
        if (ids.has(tg.id)) continue;
        ids.add(tg.id);
        talkgroups.push({
          id: tg.id,
          name:
            typeof tg.name === 'string' && tg.name.trim()
              ? tg.name.trim().slice(0, 200)
              : `Talkgroup ${tg.id}`,
        });
      }
      if (talkgroups.length === 0) {
        throw new Error('One of the favorites in that file is damaged.');
      }
      let favoriteName = '';
      if (favorite.name !== undefined && favorite.name !== null) {
        if (typeof favorite.name !== 'string') {
          throw new Error('One of the favorites in that file is damaged.');
        }
        favoriteName = favorite.name.trim().slice(0, 200);
      }
      const key = favoriteKey({ systemId: favorite.systemId, talkgroups });
      if (seen.has(key)) continue;
      seen.add(key);
      favorites.push({
        systemId: favorite.systemId,
        ...(favoriteName ? { name: favoriteName } : {}),
        talkgroups,
      });
    }
    return favorites;
  }

  function safeFavorites(value) {
    try {
      return normalizeFavorites(value);
    } catch {
      return [];
    }
  }

  function normalizeHidden(value) {
    if (!Array.isArray(value)) return [];
    const seen = new Set();
    const systems = [];
    for (const system of value) {
      if (
        !system ||
        typeof system !== 'object' ||
        typeof system.id !== 'string' ||
        !SYSTEM_ID.test(system.id) ||
        seen.has(system.id)
      ) {
        continue;
      }
      seen.add(system.id);
      systems.push({
        id: system.id,
        name: typeof system.name === 'string' ? system.name.trim() : '',
      });
    }
    return systems;
  }

  function normalizeStartPage(value) {
    if (!value || typeof value !== 'object') return { kind: 'systems' };
    if (value.kind === 'favorites') return { kind: 'favorites' };
    if (
      value.kind === 'system' &&
      typeof value.systemId === 'string' &&
      SYSTEM_ID.test(value.systemId)
    ) {
      return {
        kind: 'system',
        systemId: value.systemId,
        systemName:
          typeof value.systemName === 'string' && value.systemName
            ? value.systemName
            : value.systemId,
      };
    }
    if (
      value.kind === 'talkgroups' &&
      typeof value.systemId === 'string' &&
      SYSTEM_ID.test(value.systemId) &&
      Array.isArray(value.talkgroups) &&
      value.talkgroups.length > 0
    ) {
      const talkgroups = [];
      for (const tg of value.talkgroups) {
        if (!tg || typeof tg !== 'object' || !Number.isInteger(tg.id)) {
          return { kind: 'systems' };
        }
        talkgroups.push({
          id: tg.id,
          name:
            typeof tg.name === 'string' && tg.name
              ? tg.name
              : `Talkgroup ${tg.id}`,
        });
      }
      return {
        kind: 'talkgroups',
        systemId: value.systemId,
        systemName:
          typeof value.systemName === 'string' && value.systemName
            ? value.systemName
            : value.systemId,
        talkgroups,
      };
    }
    return { kind: 'systems' };
  }

  function favoriteKey(favorite) {
    const ids = [...new Set(favorite.talkgroups.map((tg) => tg.id))].sort(
      (a, b) => a - b,
    );
    return `${favorite.systemId}:${ids.join(',')}`;
  }

  function favoriteTalkgroupNames(favorite) {
    return favorite.talkgroups.map((tg) => tg.name).join(', ');
  }

  function favoriteCustomName(favorite) {
    return typeof favorite?.name === 'string' ? favorite.name.trim() : '';
  }

  function favoriteDisplayName(favorite) {
    return favoriteCustomName(favorite) || favoriteTalkgroupNames(favorite);
  }

  function sameFavorites(a, b) {
    return (
      a.length === b.length &&
      a.every(
        (favorite, index) =>
          favoriteKey(favorite) === favoriteKey(b[index]),
      )
    );
  }

  const state = {
    user: null,
    systems: null,
    systemsError: null,
    systemsLoading: false,
    hiddenSystems: normalizeHidden(storage.get('hiddenSystems', [])),
    favoritesLocal: safeFavorites(storage.get('favorites', [])),
    favoritesAccount: [],
    startPage: normalizeStartPage(storage.get('startPage', { kind: 'systems' })),
    autoPlay: storage.get('autoPlay', false) === true,
    playingId: null,
    notifications: null,
    pushSubscriptionId: storage.get('pushSubscriptionId', null),
  };

  const audio = new Audio();
  audio.preload = 'none';
  let playbackListener = null;

  audio.addEventListener('ended', () => {
    state.playingId = null;
    playbackListener?.();
  });
  audio.addEventListener('error', () => {
    if (state.playingId) {
      state.playingId = null;
      toast("Couldn't play that call.", 'error');
      playbackListener?.();
    }
  });

  function stopPlayback() {
    playbackListener = null;
    state.playingId = null;
    try {
      audio.pause();
      audio.removeAttribute('src');
      audio.load();
    } catch {
      // Nothing was playing.
    }
  }

  function playCall(call) {
    const id = String(call.id);
    if (state.playingId === id) {
      stopPlayback();
      return;
    }
    if (!call.audioFile) return;
    state.playingId = id;
    audio.src = audioProxyUrl(call.audioFile);
    audio.play().catch(() => {
      if (state.playingId === id) state.playingId = null;
      toast("Couldn't play that call.", 'error');
      playbackListener?.();
    });
  }

  function audioProxyUrl(file) {
    return `/api/clearcut/audio?file=${encodeURIComponent(file)}`;
  }

  function directAudioUrl(file) {
    const path = file.startsWith('audio/') ? file.slice(6) : file;
    return `https://audio.clearcutradio.app/${path}`;
  }

  function audioFileName(file) {
    const parts = file.split('/');
    return parts[parts.length - 1] || 'call.m4a';
  }

  function toast(message, kind = '') {
    const container = $('#toasts');
    if (!container) return;
    const element = document.createElement('div');
    element.className = `toast${kind === 'error' ? ' error' : ''}`;
    element.textContent = message;
    container.append(element);
    setTimeout(() => element.remove(), 4500);
  }

  function showModal({ title, body, actions = [], wide = false, onClose }) {
    const root = $('#modal-root');
    const overlay = document.createElement('div');
    overlay.className = 'modal-overlay';
    const modal = document.createElement('div');
    modal.className = `modal${wide ? ' wide' : ''}`;
    modal.setAttribute('role', 'dialog');
    modal.setAttribute('aria-modal', 'true');

    const head = document.createElement('div');
    head.className = 'modal-head';
    head.innerHTML = `<h2>${esc(title)}</h2>`;
    const closeButton = document.createElement('button');
    closeButton.type = 'button';
    closeButton.className = 'icon';
    closeButton.setAttribute('aria-label', 'Close');
    closeButton.textContent = '×';
    head.append(closeButton);

    const bodyElement = document.createElement('div');
    bodyElement.className = 'modal-body';
    if (typeof body === 'string') {
      bodyElement.innerHTML = body;
    } else if (body) {
      bodyElement.append(body);
    }

    const actionElement = document.createElement('div');
    actionElement.className = 'modal-actions';

    let closed = false;
    function close() {
      if (closed) return;
      closed = true;
      document.removeEventListener('keydown', onKey);
      overlay.remove();
      onClose?.();
    }

    function onKey(event) {
      // Escape closes only the topmost dialog, so a confirmation opened from
      // an edit dialog doesn't close both.
      if (event.key === 'Escape' && root.lastElementChild === overlay) {
        event.preventDefault();
        close();
      }
    }

    closeButton.addEventListener('click', close);
    overlay.addEventListener('mousedown', (event) => {
      if (event.target === overlay) close();
    });
    document.addEventListener('keydown', onKey);

    for (const action of actions) {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = action.label;
      if (action.kind) button.className = action.kind;
      button.addEventListener('click', async () => {
        if (button.disabled) return;
        button.disabled = true;
        try {
          await action.onClick?.(close);
        } catch (error) {
          toast(error?.message || 'Something went wrong.', 'error');
        } finally {
          button.disabled = false;
        }
      });
      actionElement.append(button);
    }

    modal.append(head, bodyElement, actionElement);
    overlay.append(modal);
    root.append(overlay);

    requestAnimationFrame(() => {
      const focusable = bodyElement.querySelector(
        'input, textarea, select, button',
      );
      (focusable || actionElement.querySelector('button') || closeButton).focus();
    });

    const handle = { close, body: bodyElement, modal };
    overlay._handle = handle;
    return handle;
  }

  function confirmDialog(
    title,
    message,
    { confirmLabel = 'Confirm', danger = false } = {},
  ) {
    return new Promise((resolve) => {
      let answered = false;
      showModal({
        title,
        body: `<p>${esc(message)}</p>`,
        onClose: () => {
          if (!answered) resolve(false);
        },
        actions: [
          {
            label: 'Cancel',
            onClick: (close) => {
              answered = true;
              close();
              resolve(false);
            },
          },
          {
            label: confirmLabel,
            kind: danger ? 'danger' : 'primary',
            onClick: (close) => {
              answered = true;
              close();
              resolve(true);
            },
          },
        ],
      });
    });
  }

  /** Asks whether incoming items add to or replace current ones. */
  function chooseImportMode(title, message) {
    return new Promise((resolve) => {
      let answered = false;
      showModal({
        title,
        body: `<p>${esc(message)}</p>`,
        onClose: () => {
          if (!answered) resolve(null);
        },
        actions: [
          {
            label: 'Cancel',
            onClick: (close) => {
              answered = true;
              close();
              resolve(null);
            },
          },
          {
            label: 'Add',
            onClick: (close) => {
              answered = true;
              close();
              resolve('add');
            },
          },
          {
            label: 'Replace',
            kind: 'danger',
            onClick: (close) => {
              answered = true;
              close();
              resolve('replace');
            },
          },
        ],
      });
    });
  }

  function formatTimestamp(seconds) {
    if (!Number.isFinite(seconds)) return '';
    const time = new Date(seconds * 1000);
    const two = (value) => String(value).padStart(2, '0');
    return `${time.getMonth() + 1}/${time.getDate()}/${time.getFullYear()} ` +
      `${two(time.getHours())}:${two(time.getMinutes())}:${two(time.getSeconds())}`;
  }

  function formatDuration(startTime, endTime) {
    if (!Number.isFinite(startTime) || !Number.isFinite(endTime)) return '';
    const seconds = endTime - startTime;
    return seconds < 1 ? '<1 Sec' : `${seconds} Sec`;
  }

  /** Relative time for a talkgroup's lastSeen value, which is epoch seconds. */
  function formatLastHeard(seconds) {
    if (typeof seconds !== 'number' || !Number.isFinite(seconds) || seconds <= 0) {
      return '';
    }
    const elapsed = Math.max(0, Math.floor(Date.now() / 1000) - seconds);
    if (elapsed < 60) return 'just now';
    const units = [
      [365 * 24 * 60 * 60, 'year'],
      [30 * 24 * 60 * 60, 'month'],
      [24 * 60 * 60, 'day'],
      [60 * 60, 'hour'],
      [60, 'minute'],
    ];
    for (const [size, unit] of units) {
      if (elapsed >= size) {
        const count = Math.floor(elapsed / size);
        return `${count} ${unit}${count === 1 ? '' : 's'} ago`;
      }
    }
    return 'just now';
  }

  function normalizeCall(call) {
    const transcript = call.transcript;
    const text =
      transcript && typeof transcript === 'object'
        ? transcript.text
        : transcript;
    return {
      ...call,
      transcript: typeof text === 'string' ? text : '',
    };
  }

  function transcriptOf(call) {
    return typeof call.transcript === 'string' ? call.transcript : '';
  }

  function callSourceId(value) {
    const number =
      typeof value === 'number'
        ? Math.trunc(value)
        : typeof value === 'string' && value.trim() !== ''
          ? Number(value)
          : NaN;
    return Number.isFinite(number) && number > 0 ? String(number) : null;
  }

  function callSourcePosition(value) {
    if (typeof value === 'number' && Number.isFinite(value)) return value;
    if (
      typeof value === 'string' &&
      value.trim() !== '' &&
      Number.isFinite(Number(value))
    ) {
      return Number(value);
    }
    return null;
  }

  function callSourceLabels(call, aliases = {}) {
    if (!Array.isArray(call.sourceList)) return [];
    const sources = [];
    let order = 0;
    for (const item of call.sourceList) {
      if (!item || typeof item !== 'object') continue;
      const id = callSourceId(item.source);
      const alias =
        typeof item.otaAlias === 'string' && item.otaAlias.trim()
          ? item.otaAlias.trim()
          : null;
      if (id == null && alias == null) continue;
      sources.push({
        id,
        alias,
        position: callSourcePosition(item.position),
        order: order++,
      });
    }
    sources.sort((a, b) => {
      if (a.position == null && b.position == null) return a.order - b.order;
      if (a.position == null) return 1;
      if (b.position == null) return -1;
      return a.position - b.position || a.order - b.order;
    });
    const byKey = new Map();
    for (const source of sources) {
      const key = source.id != null ? `id:${source.id}` : `alias:${source.alias}`;
      const existing = byKey.get(key);
      if (!existing) {
        byKey.set(key, source);
      } else if (existing.alias == null && source.alias != null) {
        existing.alias = source.alias;
      }
    }
    return [...byKey.values()].map((source) => {
      const manual =
        source.id != null &&
        aliases &&
        typeof aliases[source.id] === 'string'
          ? aliases[source.id].trim()
          : '';
      const names = [];
      if (manual) names.push(manual);
      if (source.alias != null && source.alias !== manual) {
        names.push(source.alias);
      }
      const prefix = names.join(' - ');
      if (source.id != null) {
        return prefix ? `${prefix} (ID ${source.id})` : `ID ${source.id}`;
      }
      return prefix;
    });
  }

  function mergeCalls(existing, incoming) {
    const byId = new Map(existing.map((call) => [String(call.id), call]));
    for (const raw of incoming) {
      const call = normalizeCall(raw);
      const key = String(call.id);
      const previous = byId.get(key);
      if (previous && !call.transcript && previous.transcript) {
        call.transcript = previous.transcript;
      }
      byId.set(key, call);
    }
    for (const raw of incoming) {
      if (Array.isArray(raw.replacesCallIds)) {
        for (const id of raw.replacesCallIds) byId.delete(String(id));
      }
    }
    return [...byId.values()].sort((a, b) => {
      const byTime = (b.startTime || 0) - (a.startTime || 0);
      if (byTime !== 0) return byTime;
      return String(b.id).localeCompare(String(a.id));
    });
  }

  function callCardHtml(
    call,
    {
      talkgroupName,
      playing,
      transcribing,
      aliases = {},
      systemId = '',
      clickable = false,
      highlighted = false,
    },
  ) {
    const id = esc(String(call.id));
    const transcript = transcriptOf(call);
    const duration = formatDuration(call.startTime, call.endTime);
    const details = [
      formatTimestamp(call.startTime),
      duration,
    ].filter(Boolean).join(' | ');
    const sources = callSourceLabels(call, aliases);
    const talkgroup = Number(call.talkgroup);
    const talkgroupHref =
      systemId && Number.isInteger(talkgroup)
        ? listenHash(systemId, [talkgroup])
        : '';
    const talkgroupLabel = esc(talkgroupName);
    const talkgroupHtml = talkgroupHref
      ? `<a class="call-tg" href="${esc(talkgroupHref)}">${talkgroupLabel}</a>`
      : `<div class="call-tg">${talkgroupLabel}</div>`;
    return `<article class="call-card${clickable ? ' clickable' : ''}${highlighted ? ' highlighted' : ''}" data-call-id="${id}">
      ${talkgroupHtml}
      ${sources.map((label) => `<div class="call-source">${esc(label)}</div>`).join('')}
      ${transcript ? `<div class="transcript">${esc(transcript)}</div>` : ''}
      <div class="call-meta">${esc(details)}</div>
      <div class="buttons">
        <button type="button" data-call-action="play" ${call.audioFile ? '' : 'disabled'}>
          ${playing ? 'Stop' : 'Play'}
        </button>
        ${transcript
          ? ''
          : `<button type="button" data-call-action="transcribe" ${transcribing ? 'disabled' : ''}>
              ${transcribing ? 'Transcribing…' : 'Get transcript'}
            </button>`}
        <button type="button" data-call-action="menu">Actions</button>
      </div>
    </article>`;
  }

  async function copyText(text, successMessage, errorMessage) {
    try {
      await navigator.clipboard.writeText(text);
      toast(successMessage);
    } catch {
      const helper = document.createElement('textarea');
      helper.className = 'clipboard-helper';
      helper.value = text;
      document.body.append(helper);
      helper.select();
      try {
        document.execCommand('copy');
        toast(successMessage);
      } catch {
        toast(errorMessage, 'error');
      }
      helper.remove();
    }
  }

  async function copyAudioLink(file) {
    await copyText(
      directAudioUrl(file),
      'Audio link copied.',
      "Couldn't copy the link.",
    );
  }

  async function copyCallId(call) {
    const id = call.id == null ? '' : String(call.id).trim();
    if (!id) return;
    await copyText(id, 'Call ID copied.', "Couldn't copy the call ID.");
  }

  async function downloadCallAudio(call) {
    if (!call.audioFile) return;
    toast('Downloading audio…');
    try {
      const response = await fetch(audioProxyUrl(call.audioFile));
      if (!response.ok) throw new Error('Download failed');
      const blob = await response.blob();
      const link = document.createElement('a');
      link.href = URL.createObjectURL(blob);
      link.download = audioFileName(call.audioFile);
      document.body.append(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(link.href), 10000);
      toast('Audio saved.');
    } catch {
      toast("Couldn't download that call's audio.", 'error');
    }
  }

  function showCallActions(call, systemId, onOpenInTimeline = null) {
    const file = call.audioFile;
    const body = document.createElement('div');
    body.className = 'action-list';
    const hasId = call.id != null && String(call.id).trim() !== '';
    body.innerHTML = `
      ${onOpenInTimeline ? `<button type="button" class="action-item" data-act="open-timeline" ${hasId ? '' : 'disabled'}>Open in timeline</button>` : ''}
      <button type="button" class="action-item" data-act="copy-id" ${hasId ? '' : 'disabled'}>Copy call ID</button>
      <button type="button" class="action-item" data-act="copy" ${file ? '' : 'disabled'}>Copy audio link</button>
      <button type="button" class="action-item" data-act="download" ${file ? '' : 'disabled'}>Download audio</button>
      <button type="button" class="action-item" data-act="correct">Correct transcript</button>`;
    const modal = showModal({
      title: 'Call actions',
      body,
      actions: [{ label: 'Close', onClick: (close) => close() }],
    });
    body.addEventListener('click', async (event) => {
      const button = event.target.closest('[data-act]');
      if (!button || button.disabled) return;
      const action = button.dataset.act;
      if (action === 'open-timeline') {
        modal.close();
        onOpenInTimeline?.(call);
      } else if (action === 'copy-id') {
        modal.close();
        await copyCallId(call);
      } else if (action === 'copy') {
        modal.close();
        await copyAudioLink(file);
      } else if (action === 'download') {
        modal.close();
        await downloadCallAudio(call);
      } else if (action === 'correct') {
        modal.close();
        openCorrectionDialog(call, systemId);
      }
    });
  }

  const PENDING_KEY = 'pendingCorrections';

  function pendingCorrections() {
    const list = storage.get(PENDING_KEY, []);
    return Array.isArray(list) ? list : [];
  }

  function savePendingCorrections(list) {
    storage.set(PENDING_KEY, list);
  }

  function getInstallId() {
    let id = storage.get('correctionsInstallId', '');
    if (typeof id !== 'string' || !/^[A-Za-z0-9_-]{16,64}$/.test(id)) {
      const bytes = new Uint8Array(18);
      crypto.getRandomValues(bytes);
      id = `w${btoa(String.fromCharCode(...bytes))
        .replace(/\+/g, '-')
        .replace(/\//g, '_')
        .replace(/=+$/, '')}`;
      storage.set('correctionsInstallId', id);
    }
    return id;
  }

  function removePendingCorrection(correction) {
    const identity = `${correction.callId}\n${correction.corrected}`;
    savePendingCorrections(
      pendingCorrections().filter(
        (item) => `${item.callId}\n${item.corrected}` !== identity,
      ),
    );
  }

  let sendingCorrections = false;

  async function sendPendingCorrections() {
    const results = {};
    if (sendingCorrections) return results;
    sendingCorrections = true;
    try {
      const installId = getInstallId();
      for (const correction of pendingCorrections()) {
        const identity = `${correction.callId}\n${correction.corrected}`;
        let response;
        try {
          response = await fetch('/api/corrections', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              installId,
              callId: correction.callId,
              systemId: correction.systemId,
              talkgroupId: correction.talkgroupId,
              ...(correction.audioFile.startsWith('audio/')
                ? { audioFile: correction.audioFile }
                : {}),
              originalTranscript: correction.original,
              correctedTranscript: correction.corrected,
              submittedAt: correction.createdAt,
            }),
          });
        } catch {
          results[identity] = { queued: true };
          break;
        }
        if (response.ok) {
          results[identity] = { sent: true };
          removePendingCorrection(correction);
          continue;
        }
        let reason = '';
        try {
          const data = await response.json();
          if (data && typeof data.error === 'string') reason = data.error;
        } catch {
          // The relay didn't send JSON.
        }
        if (response.status === 400 || response.status === 415) {
          results[identity] = {
            rejected: reason || 'The relay refused that correction.',
          };
          removePendingCorrection(correction);
          continue;
        }
        results[identity] = { queued: true };
        break;
      }
    } finally {
      sendingCorrections = false;
    }
    return results;
  }

  async function submitCorrection(call, systemId, corrected) {
    const original = transcriptOf(call);
    const correction = {
      callId: String(call.id),
      systemId,
      talkgroupId: Number.isInteger(call.talkgroup) ? call.talkgroup : null,
      audioFile: typeof call.audioFile === 'string' ? call.audioFile : '',
      original,
      corrected,
      createdAt: new Date().toISOString(),
    };
    savePendingCorrections([
      ...pendingCorrections().filter(
        (item) => item.callId !== correction.callId,
      ),
      correction,
    ]);
    const results = await sendPendingCorrections();
    return (
      results[`${correction.callId}\n${correction.corrected}`] || {
        queued: true,
      }
    );
  }

  function openCorrectionDialog(call, systemId) {
    const original = transcriptOf(call);
    const body = document.createElement('div');
    body.innerHTML = `
      <p>${original
        ? 'Fix any words the transcript got wrong. Corrections are used to make transcripts more accurate.'
        : 'This call has no transcript. Write what was said, as closely as you can.'}</p>
      <label class="field">Transcript
        <textarea id="correction-text" maxlength="4000"></textarea>
      </label>
      <p class="form-error" id="correction-error" role="alert"></p>`;
    const textarea = $('#correction-text', body);
    textarea.value = original;
    const error = $('#correction-error', body);
    const modal = showModal({
      title: 'Correct Transcript',
      body,
      wide: true,
      actions: [
        { label: 'Cancel', onClick: (close) => close() },
        {
          label: 'Submit',
          kind: 'primary',
          onClick: async (close) => {
            const corrected = textarea.value.trim();
            if (!corrected) {
              error.textContent = 'Write the corrected transcript first.';
              return;
            }
            if (corrected === original.trim()) {
              error.textContent = 'Make a change before submitting.';
              return;
            }
            error.textContent = '';
            const outcome = await submitCorrection(call, systemId, corrected);
            if (outcome.sent) {
              toast('Correction submitted.');
            } else if (outcome.queued) {
              toast(
                'Correction saved. It will be sent when the server can be reached.',
              );
            } else {
              error.textContent = `Correction not accepted: ${outcome.rejected}`;
              return;
            }
            close();
          },
        },
      ],
    });
    textarea.addEventListener('input', () => {
      error.textContent = '';
    });
    requestAnimationFrame(() => {
      textarea.focus();
      textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    });
    return modal;
  }

  let talkgroupCache = new Map();
  const aliasCache = new Map();

  async function getAliases(systemId, force = false) {
    if (!force && aliasCache.has(systemId)) {
      return aliasCache.get(systemId);
    }
    try {
      const data = await api(
        `/api/aliases?system=${encodeURIComponent(systemId)}`,
      );
      const aliases =
        data && data.aliases && typeof data.aliases === 'object'
          ? data.aliases
          : {};
      aliasCache.set(systemId, aliases);
      return aliases;
    } catch (error) {
      if (aliasCache.has(systemId)) return aliasCache.get(systemId);
      throw error;
    }
  }

  function allSystems() {
    const listed = (state.systems || []).map((system) => ({
      ...system,
      hidden: false,
    }));
    const listedIds = new Set(listed.map((system) => String(system.id)));
    return [
      ...listed,
      ...state.hiddenSystems
        .filter((system) => !listedIds.has(system.id))
        .map((system) => ({
          id: system.id,
          name: system.name || system.id,
          hidden: true,
        })),
    ];
  }

  function systemName(id) {
    const system = allSystems().find(
      (candidate) => String(candidate.id) === String(id),
    );
    return system ? system.name : id;
  }

  async function ensureSystems(force = false) {
    if (state.systems && !force) return state.systems;
    if (state.systemsLoading) {
      while (state.systemsLoading) {
        await new Promise((resolve) => setTimeout(resolve, 40));
      }
      if (state.systems) return state.systems;
    }
    state.systemsLoading = true;
    state.systemsError = null;
    try {
      const data = await api('/api/clearcut/systems');
      state.systems = Array.isArray(data) ? data : [];
    } catch (error) {
      state.systemsError = error.message || "Couldn't load systems.";
    } finally {
      state.systemsLoading = false;
    }
    return state.systems;
  }

  async function getTalkgroups(systemId, force = false) {
    if (!force && talkgroupCache.has(systemId)) {
      return talkgroupCache.get(systemId);
    }
    const data = await api(
      `/api/clearcut/talkgroups?system=${encodeURIComponent(systemId)}`,
    );
    const list = Array.isArray(data) ? data : [];
    talkgroupCache.set(systemId, list);
    return list;
  }

  function favorites() {
    return state.user ? state.favoritesAccount : state.favoritesLocal;
  }

  function favoritesDiffer() {
    // A browser with no saved favorites isn't a conflict; the account favorites
    // are simply in use. Only warn when there are browser favorites to compare.
    return Boolean(state.user) &&
      state.favoritesLocal.length > 0 &&
      !sameFavorites(state.favoritesLocal, state.favoritesAccount);
  }

  function accountFavoritesCanCopyToBrowser() {
    return Boolean(state.user) &&
      state.favoritesAccount.length > 0 &&
      !sameFavorites(state.favoritesLocal, state.favoritesAccount);
  }

  function favoritesConflictIgnored() {
    return storage.get('favoritesConflictIgnored', false) === true;
  }

  function copyBrowserFavoritesToAccount() {
    const added = mergeFavorites(copyFavorites(state.favoritesLocal), false);
    render();
    toast(
      added > 0
        ? `Copied ${added} favorite${added === 1 ? '' : 's'} to your account.`
        : 'Those favorites were already in your account.',
    );
  }

  function copyAccountFavoritesToBrowser() {
    if (!state.user) return;
    const count = state.favoritesAccount.length;
    state.favoritesLocal = copyFavorites(state.favoritesAccount);
    storage.set('favorites', state.favoritesLocal);
    render();
    toast(
      `Copied ${count} favorite${count === 1 ? '' : 's'} to this browser.`,
    );
  }

  function isFavorite(systemId, talkgroups) {
    const key = favoriteKey({ systemId, talkgroups });
    return favorites().some((favorite) => favoriteKey(favorite) === key);
  }

  function persistFavorites() {
    if (state.user) {
      scheduleSaveAccount();
    } else {
      storage.set('favorites', state.favoritesLocal);
    }
  }

  function addFavorite(systemId, talkgroups) {
    if (isFavorite(systemId, talkgroups)) return false;
    favorites().push({
      systemId,
      talkgroups: talkgroups.map((tg) => ({
        id: tg.id,
        name: tg.name || `Talkgroup ${tg.id}`,
      })),
    });
    persistFavorites();
    return true;
  }

  function removeFavoriteAt(index) {
    favorites().splice(index, 1);
    persistFavorites();
  }

  function mergeFavorites(incoming, replace) {
    const list = favorites();
    if (replace) list.length = 0;
    let added = 0;
    for (const favorite of incoming) {
      const existing = list.find(
        (item) => favoriteKey(item) === favoriteKey(favorite),
      );
      if (!existing) {
        list.push({
          systemId: favorite.systemId,
          ...(favoriteCustomName(favorite)
            ? { name: favoriteCustomName(favorite) }
            : {}),
          talkgroups: favorite.talkgroups.map((tg) => ({ ...tg })),
        });
        added++;
      } else if (
        !favoriteCustomName(existing) &&
        favoriteCustomName(favorite)
      ) {
        existing.name = favoriteCustomName(favorite);
      }
    }
    persistFavorites();
    return added;
  }

  let accountSaveTimer = null;

  function scheduleSaveAccount() {
    if (!state.user) return;
    clearTimeout(accountSaveTimer);
    const snapshot = copyFavorites(state.favoritesAccount);
    accountSaveTimer = setTimeout(async () => {
      accountSaveTimer = null;
      if (!state.user) return;
      try {
        await api('/api/favorites', {
          method: 'PUT',
          body: { favorites: snapshot },
        });
      } catch (error) {
        toast(
          error.message || "Couldn't save favorites to your account.",
          'error',
        );
      }
    }, 250);
  }

  async function loadAccountFavorites() {
    const data = await api('/api/favorites');
    state.favoritesAccount = normalizeFavorites(data?.favorites || []);
  }

  /// Picks up favorite renames or edits made on another device while this tab
  /// was hidden, without overwriting pending local saves.
  async function refreshAccountFavoritesFromServer() {
    if (!state.user || accountSaveTimer) return;
    const before = JSON.stringify(copyFavorites(state.favoritesAccount));
    try {
      await loadAccountFavorites();
    } catch {
      return;
    }
    const after = JSON.stringify(copyFavorites(state.favoritesAccount));
    if (before !== after) {
      render();
      toast('Favorites updated from your account.');
    }
  }

  async function refreshMe() {
    try {
      const data = await api('/api/auth/me');
      state.user = data?.user || null;
      if (state.user) {
        try {
          await loadAccountFavorites();
        } catch {
          state.user = null;
          state.favoritesAccount = [];
        }
      }
    } catch {
      state.user = null;
      state.favoritesAccount = [];
    }
  }

  let serviceWorkerRegistration = null;

  function registerServiceWorker() {
    if (!('serviceWorker' in navigator)) return Promise.resolve(null);
    if (!serviceWorkerRegistration) {
      serviceWorkerRegistration = navigator.serviceWorker
        .register('/sw.js')
        .catch((error) => {
          serviceWorkerRegistration = null;
          throw error;
        });
    }
    return serviceWorkerRegistration;
  }

  function pushSupport() {
    if (!window.isSecureContext) {
      return {
        ok: false,
        message: 'Notifications need HTTPS or localhost.',
      };
    }
    const ua = navigator.userAgent;
    const ios =
      /iPad|iPhone|iPod/.test(ua) ||
      (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
    const standalone =
      window.matchMedia('(display-mode: standalone)').matches ||
      navigator.standalone === true;
    if (ios && !standalone) {
      return {
        ok: false,
        ios: true,
        message:
          'On iPhone and iPad, Web Push only works from the Home Screen. ' +
          'Open Clearcut in Safari, tap Share, choose Add to Home Screen, ' +
          'then open it from the new icon. If it is already there, remove ' +
          'it and add it again so it opens as a standalone web app.',
      };
    }
    if (
      !('serviceWorker' in navigator) ||
      !('PushManager' in window) ||
      !('Notification' in window)
    ) {
      if (ios) {
        const version = ua.match(/OS (\d+)_(\d+)/);
        const major = version ? Number(version[1]) : 0;
        const minor = version ? Number(version[2]) : 0;
        if (major > 0 && (major < 16 || (major === 16 && minor < 4))) {
          return {
            ok: false,
            ios: true,
            message:
              'Web Push on iPhone and iPad needs iOS 16.4 or later. ' +
              'Update iOS, then open Clearcut from the Home Screen icon.',
          };
        }
        return {
          ok: false,
          ios: true,
          message:
            'Web Push needs iOS 16.4 or later and a Home Screen web app. ' +
            'Update iOS if needed, then remove and re-add Clearcut from ' +
            'Safari and open it from the Home Screen icon.',
        };
      }
      return {
        ok: false,
        message: 'This browser does not support web push notifications.',
      };
    }
    return { ok: true, ios, standalone };
  }

  function pushKey(value) {
    const padding = '='.repeat((4 - (value.length % 4)) % 4);
    const raw = atob(
      `${value}${padding}`.replace(/-/g, '+').replace(/_/g, '/'),
    );
    return Uint8Array.from(raw, (character) => character.charCodeAt(0));
  }

  function deviceLabel() {
    const ua = navigator.userAgent;
    let browser = 'Browser';
    if (/Edg\//.test(ua)) browser = 'Edge';
    else if (/Firefox\//.test(ua)) browser = 'Firefox';
    else if (/Chrome\//.test(ua)) browser = 'Chrome';
    else if (/Safari\//.test(ua)) browser = 'Safari';
    let system = 'device';
    if (/iPhone|iPad|iPod/.test(ua)) system = 'iPhone/iPad';
    else if (/Android/.test(ua)) system = 'Android';
    else if (/Mac OS X/.test(ua)) system = 'Mac';
    else if (/Windows/.test(ua)) system = 'Windows';
    else if (/Linux/.test(ua)) system = 'Linux';
    return `${browser} on ${system}`.slice(0, 60);
  }

  async function loadNotifications() {
    const data = await api('/api/notifications');
    state.notifications = data;
    return data;
  }

  async function enableNotifications(settings) {
    const support = pushSupport();
    if (!support.ok) throw new Error(support.message);
    const permission = await Notification.requestPermission();
    if (permission !== 'granted') {
      throw new Error(
        permission === 'denied'
          ? 'Notifications are blocked. Allow them in your browser settings.'
          : 'Notifications were not allowed.',
      );
    }
    const registration = await registerServiceWorker();
    await navigator.serviceWorker.ready;
    let subscription = await registration.pushManager.getSubscription();
    if (!subscription) {
      const options = {
        userVisibleOnly: true,
        applicationServerKey: pushKey(settings.vapidPublicKey),
      };
      try {
        subscription = await registration.pushManager.subscribe(options);
      } catch {
        const old = await registration.pushManager.getSubscription();
        if (old) await old.unsubscribe().catch(() => {});
        subscription = await registration.pushManager.subscribe(options);
      }
    }
    const data = await api('/api/notifications/subscribe', {
      method: 'POST',
      body: {
        subscription: subscription.toJSON(),
        label: deviceLabel(),
      },
    });
    state.notifications = data;
    if (data.subscription?.id) {
      state.pushSubscriptionId = data.subscription.id;
      storage.set('pushSubscriptionId', data.subscription.id);
    }
    return data;
  }

  async function disableNotifications() {
    const registration = await registerServiceWorker().catch(() => null);
    const subscription =
      registration && registration.pushManager
        ? await registration.pushManager
            .getSubscription()
            .catch(() => null)
        : null;
    const id = state.pushSubscriptionId;
    if (id) {
      try {
        await api(`/api/notifications/subscriptions/${encodeURIComponent(id)}`, {
          method: 'DELETE',
        });
      } catch {
        // The server may already have removed it.
      }
    }
    if (subscription) await subscription.unsubscribe().catch(() => {});
    state.pushSubscriptionId = null;
    storage.set('pushSubscriptionId', null);
  }

  function renderAccountButton() {
    const button = $('#account-button');
    if (!button) return;
    button.textContent = state.user ? `@${state.user.username}` : 'Sign in';
    button.title = state.user
      ? 'Your account'
      : 'Sign in or create an account to sync favorites';
  }

  function openAccountModal() {
    if ($('#modal-root .modal-overlay')) return;
    if (!state.user) {
      openAuth('login');
      return;
    }
    const differ = favoritesDiffer();
    const copyAccountToBrowser = accountFavoritesCanCopyToBrowser();
    const localCount = state.favoritesLocal.length;
    const accountCount = state.favoritesAccount.length;
    const body = document.createElement('div');
    body.innerHTML = `<p>Signed in as <strong>@${esc(state.user.username)}</strong>.</p>
      <p class="small muted">Your favorites and notification rules are saved to this account.</p>
      ${
        differ
          ? `<p><strong>Browser and account favorites are different.</strong>
              This browser has ${localCount} favorite${localCount === 1 ? '' : 's'}
              and @${esc(state.user.username)} has ${accountCount} favorite${accountCount === 1 ? '' : 's'}.</p>`
          : ''
      }
      ${
        differ || copyAccountToBrowser
          ? `<div class="buttons">
               ${differ ? '<button type="button" data-copy-local>Copy Browser Favorites to Account</button>' : ''}
               ${copyAccountToBrowser ? '<button type="button" data-copy-account>Copy Account Favorites to Browser</button>' : ''}
             </div>`
          : ''
      }`;
    const modal = showModal({
      title: 'Account',
      body,
      actions: [
        { label: 'Close', onClick: (close) => close() },
        {
          label: 'Sign out',
          kind: 'danger',
          onClick: async (close) => {
            close();
            await logout();
          },
        },
      ],
    });
    body.addEventListener('click', (event) => {
      if (event.target.closest('[data-copy-local]')) {
        modal.close();
        copyBrowserFavoritesToAccount();
      } else if (event.target.closest('[data-copy-account]')) {
        modal.close();
        copyAccountFavoritesToBrowser();
      }
    });
  }

  function openAuth(initialMode = 'login') {
    if ($('#modal-root .modal-overlay')) return;
    let mode = initialMode === 'register' ? 'register' : 'login';
    const wrap = document.createElement('div');
    wrap.innerHTML = `
      <div class="tabs" role="tablist">
        <button type="button" data-mode="login">Sign in</button>
        <button type="button" data-mode="register">Create account</button>
      </div>
      <form id="auth-form" novalidate>
        <label class="field">Username
          <input name="username" autocomplete="username" minlength="3" maxlength="32" required>
        </label>
        <label class="field">Password
          <input name="password" type="password" minlength="8" maxlength="200" required>
        </label>
        <p class="form-error" id="auth-error" role="alert"></p>
        <button type="submit" class="primary block" id="auth-submit"></button>
      </form>
      <p class="small muted" id="auth-note"></p>`;
    const form = $('#auth-form', wrap);
    const error = $('#auth-error', wrap);
    const submit = $('#auth-submit', wrap);
    const note = $('#auth-note', wrap);
    const password = form.elements.password;
    const tabs = $$('[data-mode]', wrap);

    function drawMode() {
      for (const tab of tabs) {
        tab.setAttribute('aria-selected', String(tab.dataset.mode === mode));
      }
      submit.textContent = mode === 'login' ? 'Sign in' : 'Create account';
      password.autocomplete =
        mode === 'login' ? 'current-password' : 'new-password';
      note.textContent =
        mode === 'login'
          ? 'Accounts keep your favorites and notification rules in sync.'
          : 'An account stores a username, a password hash, favorites, and notification rules.';
      error.textContent = '';
    }

    for (const tab of tabs) {
      tab.addEventListener('click', () => {
        mode = tab.dataset.mode;
        drawMode();
      });
    }
    drawMode();

    const modal = showModal({
      title: mode === 'login' ? 'Sign in' : 'Create account',
      body: wrap,
      actions: [{ label: 'Close', onClick: (close) => close() }],
    });

    tabs.forEach((tab) =>
      tab.addEventListener('click', () => {
        $('.modal-head h2', modal.modal).textContent =
          mode === 'login' ? 'Sign in' : 'Create account';
      }),
    );

    form.addEventListener('submit', async (event) => {
      event.preventDefault();
      error.textContent = '';
      submit.disabled = true;
      const username = form.elements.username.value.trim();
      const secret = password.value;
      if (username.length < 3) {
        error.textContent = 'Enter a username of at least 3 characters.';
        submit.disabled = false;
        return;
      }
      if (secret.length < 8) {
        error.textContent = 'Passwords must be at least 8 characters.';
        submit.disabled = false;
        return;
      }
      try {
        const data = await api(`/api/auth/${mode}`, {
          method: 'POST',
          body: { username, password: secret },
        });
        state.user = data.user;
        state.favoritesAccount = [];
        try {
          await loadAccountFavorites();
        } catch {
          // The account is still usable; favorites will load next time.
        }
        modal.close();
        renderAccountButton();
        render();
        toast(`Signed in as ${data.user.username}.`);
        maybeCopyLocalFavorites();
      } catch (authError) {
        error.textContent = authError.message || 'Sign in failed.';
      } finally {
        submit.disabled = false;
      }
    });
  }

  function askSignOutFavorites() {
    const count = (n) => `${n} favorite${n === 1 ? '' : 's'}`;
    const localCount = state.favoritesLocal.length;
    const accountCount = state.favoritesAccount.length;
    return new Promise((resolve) => {
      let answered = false;
      showModal({
        title: 'Sign out?',
        body: `<p>This browser has ${esc(count(localCount))} from before you signed in and @${esc(state.user.username)} has ${esc(count(accountCount))}. Choose which to keep in this browser after signing out.</p>`,
        onClose: () => {
          if (!answered) resolve(null);
        },
        actions: [
          {
            label: 'Cancel',
            onClick: (close) => {
              answered = true;
              close();
              resolve(null);
            },
          },
          {
            label: 'Use Browser Favorites',
            onClick: (close) => {
              answered = true;
              close();
              resolve('local');
            },
          },
          {
            label: 'Keep Account Favorites',
            kind: 'primary',
            onClick: (close) => {
              answered = true;
              close();
              resolve('account');
            },
          },
        ],
      });
    });
  }

  async function logout() {
    if (state.user && !sameFavorites(state.favoritesLocal, state.favoritesAccount)) {
      const choice = await askSignOutFavorites();
      if (!choice) return;
      if (choice === 'account') {
        state.favoritesLocal = copyFavorites(state.favoritesAccount);
        storage.set('favorites', state.favoritesLocal);
      }
    }
    if (state.user) await disableNotifications().catch(() => {});
    try {
      await api('/api/auth/logout', { method: 'POST' });
    } catch {
      // The local session is dropped either way.
    }
    clearTimeout(accountSaveTimer);
    state.user = null;
    state.favoritesAccount = [];
    state.notifications = null;
    renderAccountButton();
    render();
    toast('Signed out.');
  }

  async function maybeCopyLocalFavorites() {
    if (!state.user || state.favoritesLocal.length === 0) return;
    if (state.favoritesAccount.length > 0) {
      toast(
        `Loaded ${state.favoritesAccount.length} account favorite` +
          `${state.favoritesAccount.length === 1 ? '' : 's'}.`,
      );
      return;
    }
    const copy = await confirmDialog(
      'Copy browser favorites?',
      `You have ${state.favoritesLocal.length} favorite` +
        `${state.favoritesLocal.length === 1 ? '' : 's'} saved in this browser. ` +
        `Copy them to @${state.user.username}?`,
      { confirmLabel: 'Copy' },
    );
    if (!copy) return;
    state.favoritesAccount = copyFavorites(state.favoritesLocal);
    scheduleSaveAccount();
    render();
    toast('Browser favorites copied to your account.');
  }

  function downloadJson(fileName, value) {
    const blob = new Blob([`${JSON.stringify(value, null, 2)}\n`], {
      type: 'application/json',
    });
    const link = document.createElement('a');
    link.href = URL.createObjectURL(blob);
    link.download = fileName;
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(link.href), 10000);
  }

  function fileDate() {
    const now = new Date();
    const two = (value) => String(value).padStart(2, '0');
    return `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())}`;
  }

  function exportFavorites() {
    const list = favorites();
    if (list.length === 0) {
      toast('You have no favorites to export.');
      return;
    }
    downloadJson(`clearcut-favorites-${fileDate()}.json`, {
      format: BACKUP_FORMAT,
      kind: 'favorites',
      version: BACKUP_VERSION,
      exportedAt: new Date().toISOString(),
      favorites: copyFavorites(list),
    });
    toast('Favorites saved.');
  }

  function readBackupDoc(text, expectedKind) {
    let doc;
    try {
      doc = JSON.parse(text);
    } catch {
      throw new Error("This file isn't valid JSON.");
    }
    if (
      !doc ||
      typeof doc !== 'object' ||
      doc.format !== BACKUP_FORMAT
    ) {
      throw new Error("This file isn't a Clearcut Mobile backup.");
    }
    if (doc.kind !== expectedKind) {
      throw new Error(
        doc.kind === 'favorites'
          ? 'This is a favorites backup. Use Import Favorites for it.'
          : doc.kind === 'settings'
            ? 'This is a settings backup. Use Import Settings for it.'
            : doc.kind === 'alertRules'
              ? 'This is an alert rules backup. Use Import Mobile Rules for it.'
              : "This backup can't be imported here.",
      );
    }
    if (!Number.isInteger(doc.version) || doc.version > BACKUP_VERSION) {
      throw new Error(
        'This backup is from a newer version. Update the web app to import it.',
      );
    }
    return doc;
  }

  async function pickFile() {
    return new Promise((resolve) => {
      const input = $('#file-input');
      input.value = '';
      const onChange = () => {
        input.removeEventListener('change', onChange);
        resolve(input.files?.[0] || null);
      };
      input.addEventListener('change', onChange);
      input.click();
    });
  }

  async function importFavoritesFile() {
    const file = await pickFile();
    if (!file) return;
    let incoming;
    try {
      const doc = readBackupDoc(await file.text(), 'favorites');
      incoming = normalizeFavorites(doc.favorites);
    } catch (error) {
      toast(error.message, 'error');
      return;
    }
    let mode = 'add';
    if (favorites().length > 0) {
      mode = await chooseImportMode(
        'Import favorites',
        `Add these ${incoming.length} favorite` +
          `${incoming.length === 1 ? '' : 's'} after your current ones, or replace ` +
          'your current favorites with them?',
      );
      if (!mode) return;
    }
    const added = mergeFavorites(incoming, mode === 'replace');
    render();
    if (mode === 'replace' || added === incoming.length) {
      toast(
        `Imported ${added} favorite${added === 1 ? '' : 's'}.`,
      );
    } else if (added === 0) {
      toast('You already had everything in this file.');
    } else {
      toast(
        `Imported ${added} favorite${added === 1 ? '' : 's'}. ` +
          `You already had ${incoming.length - added} other` +
          `${incoming.length - added === 1 ? '' : 's'}.`,
      );
    }
  }

  function settingsBackup() {
    return {
      format: BACKUP_FORMAT,
      kind: 'settings',
      version: BACKUP_VERSION,
      exportedAt: new Date().toISOString(),
      settings: {
        hiddenSystems: state.hiddenSystems.map((system) => ({
          id: system.id,
          name: system.name,
        })),
        startPage: state.startPage,
      },
    };
  }

  function exportSettings() {
    downloadJson(`clearcut-settings-${fileDate()}.json`, settingsBackup());
    toast('Settings saved. The file has no password or access key.');
  }

  async function importSettingsFile() {
    const file = await pickFile();
    if (!file) return;
    let hidden;
    let startPage;
    try {
      const doc = readBackupDoc(await file.text(), 'settings');
      const settings = doc.settings;
      if (!settings || typeof settings !== 'object') {
        throw new Error('The settings in this file are damaged.');
      }
      hidden = normalizeHidden(settings.hiddenSystems || []);
      startPage = settings.startPage
        ? normalizeStartPage(settings.startPage)
        : null;
    } catch (error) {
      toast(error.message, 'error');
      return;
    }

    const hasCurrent =
      state.hiddenSystems.length > 0 ||
      state.startPage.kind !== 'systems';
    let mode = 'add';
    if (hasCurrent) {
      mode = await chooseImportMode(
        'Import settings',
        'Add these settings after your current ones, or replace your current settings with them?',
      );
      if (!mode) return;
    }
    if (mode === 'replace') state.hiddenSystems = [];
    for (const system of hidden) {
      if (!state.hiddenSystems.some((item) => item.id === system.id)) {
        state.hiddenSystems.push(system);
      }
    }
    if (startPage && (mode === 'replace' || state.startPage.kind === 'systems')) {
      state.startPage = startPage;
    }
    storage.set('hiddenSystems', state.hiddenSystems);
    storage.set('startPage', state.startPage);
    render();
    toast('Settings imported.');
  }

  function normalizeRuleSources(raw) {
    if (raw === undefined) return [];
    if (!Array.isArray(raw) || raw.length > MAX_RULE_SOURCES) {
      throw new Error(`Keep at most ${MAX_RULE_SOURCES} radio sources per rule.`);
    }
    const sources = [];
    const seen = new Set();
    for (const item of raw) {
      if (!item || typeof item !== 'object' || Array.isArray(item)) {
        throw new Error('One of the alert rules has an invalid radio source.');
      }
      let id = null;
      if (item.id !== undefined && item.id !== null && item.id !== '') {
        if (
          typeof item.id === 'number' &&
          Number.isInteger(item.id) &&
          item.id > 0
        ) {
          id = String(item.id);
        } else if (
          typeof item.id === 'string' &&
          SOURCE_ID.test(item.id.trim())
        ) {
          id = item.id.trim();
        } else {
          throw new Error('One of the alert rules has an invalid radio ID.');
        }
      }
      let alias = null;
      if (item.alias !== undefined && item.alias !== null) {
        if (
          typeof item.alias !== 'string' ||
          item.alias.length > MAX_SOURCE_ALIAS
        ) {
          throw new Error('One of the alert rules has an invalid radio alias.');
        }
        alias = item.alias.trim() || null;
      }
      if (!id && !alias) continue;
      const key = `${id || ''}|${(alias || '').toLowerCase()}`;
      if (seen.has(key)) continue;
      seen.add(key);
      sources.push({
        ...(id ? { id } : {}),
        ...(alias ? { alias } : {}),
      });
    }
    return sources;
  }

  function parseRuleSources(text, aliases = {}) {
    const byAlias = new Map();
    for (const [id, value] of Object.entries(aliases || {})) {
      const alias = typeof value === 'string' ? value.trim() : '';
      if (!alias) continue;
      const key = alias.toLowerCase();
      if (!byAlias.has(key)) byAlias.set(key, []);
      byAlias.get(key).push({ id, alias });
    }
    const sources = [];
    const seen = new Set();
    const add = (source) => {
      const key = `${source.id || ''}|${(source.alias || '').toLowerCase()}`;
      if (seen.has(key)) return;
      seen.add(key);
      sources.push(source);
    };
    for (const part of String(text || '').split(/[,\n]/)) {
      const token = part.trim();
      if (!token) continue;
      if (/^\d+$/.test(token)) {
        if (!SOURCE_ID.test(token)) {
          throw new Error(`"${token}" is not a valid radio ID.`);
        }
        const alias =
          aliases && typeof aliases[token] === 'string'
            ? aliases[token].trim()
            : '';
        add({ id: token, ...(alias ? { alias } : {}) });
        continue;
      }
      const matches = byAlias.get(token.toLowerCase());
      if (matches && matches.length) {
        for (const match of matches) add(match);
      } else {
        add({ alias: token });
      }
    }
    return sources;
  }

  function ruleSourceLabel(source) {
    const alias = typeof source?.alias === 'string' ? source.alias.trim() : '';
    const id = source?.id;
    if (alias && id) return `${alias} (ID ${id})`;
    if (alias) return alias;
    if (id) return `ID ${id}`;
    return '';
  }

  function ruleSourceInput(rule) {
    return (rule?.sources || [])
      .map((source) => source.alias || source.id || '')
      .filter(Boolean)
      .join(', ');
  }

  function normalizeImportedRules(value) {
    if (!Array.isArray(value)) {
      throw new Error('The alert rules in this file are damaged.');
    }
    if (value.length > MAX_RULES) {
      throw new Error(`Keep at most ${MAX_RULES} rules.`);
    }
    const rules = [];
    const usedIds = new Set();
    for (const raw of value) {
      if (!raw || typeof raw !== 'object') {
        throw new Error('One of the alert rules in this file is damaged.');
      }
      const systemId = raw.systemId;
      if (typeof systemId !== 'string' || !SYSTEM_ID.test(systemId)) {
        throw new Error('One of the alert rules has an invalid system.');
      }
      const mode = raw.mode;
      if (!['all', 'transcripts', 'keywords'].includes(mode)) {
        throw new Error('One of the alert rules has an unknown mode.');
      }
      if (
        raw.keywordRegex !== undefined &&
        typeof raw.keywordRegex !== 'boolean'
      ) {
        throw new Error(
          'One of the alert rules has an invalid regex setting.',
        );
      }
      const keywordRegex = raw.keywordRegex === true;
      if (
        !Array.isArray(raw.talkgroups) ||
        raw.talkgroups.length === 0 ||
        raw.talkgroups.length > MAX_RULE_TALKGROUPS
      ) {
        throw new Error('One of the alert rules has an invalid talkgroup list.');
      }
      const talkgroups = [];
      const seenTalkgroups = new Set();
      for (const talkgroup of raw.talkgroups) {
        if (
          !talkgroup ||
          typeof talkgroup !== 'object' ||
          !Number.isInteger(talkgroup.id)
        ) {
          throw new Error('One of the alert rules has an invalid talkgroup.');
        }
        if (seenTalkgroups.has(talkgroup.id)) continue;
        seenTalkgroups.add(talkgroup.id);
        talkgroups.push({
          id: talkgroup.id,
          name:
            typeof talkgroup.name === 'string' && talkgroup.name.trim()
              ? talkgroup.name.trim().slice(0, 200)
              : `Talkgroup ${talkgroup.id}`,
        });
      }
      if (talkgroups.length > MAX_RULE_TALKGROUPS) {
        throw new Error(`Keep at most ${MAX_RULE_TALKGROUPS} talkgroups per rule.`);
      }

      const keywords = [];
      const seenKeywords = new Set();
      if (Array.isArray(raw.keywords)) {
        if (raw.keywords.length > MAX_RULE_KEYWORDS) {
          throw new Error(`Keep at most ${MAX_RULE_KEYWORDS} keywords per rule.`);
        }
        for (const keyword of raw.keywords) {
          if (typeof keyword !== 'string' || keyword.length > 100) {
            throw new Error('One of the alert rules has an invalid keyword.');
          }
          const trimmed = keyword.trim();
          const key = trimmed.toLowerCase();
          if (keywordRegex) {
            if (!trimmed || seenKeywords.has(key)) continue;
            try {
              new RegExp(trimmed, 'iu');
            } catch {
              throw new Error(
                `One of the alert rules has an invalid regular expression "${trimmed}".`,
              );
            }
            seenKeywords.add(key);
            keywords.push(trimmed);
          } else if (
            trimmed.replaceAll('*', '').trim() &&
            !seenKeywords.has(key)
          ) {
            seenKeywords.add(key);
            keywords.push(trimmed);
          }
        }
      }
      if (mode === 'keywords' && keywords.length === 0) {
        throw new Error('One of the alert rules has no keywords.');
      }
      const sources = normalizeRuleSources(raw.sources);

      let name =
        typeof raw.name === 'string' ? raw.name.trim().slice(0, 100) : '';
      if (!name) {
        name = talkgroups.map((talkgroup) => talkgroup.name).join(', ').slice(0, 100);
      }
      if (!name) name = 'Imported rule';

      let id =
        typeof raw.id === 'string' && RULE_ID.test(raw.id)
          ? raw.id
          : newRuleId();
      while (usedIds.has(id)) id = newRuleId();
      usedIds.add(id);

      rules.push({
        id,
        name,
        enabled: raw.enabled !== false,
        systemId,
        talkgroups,
        mode,
        keywords,
        keywordRegex,
        sources,
      });
    }
    return rules;
  }

  function ruleSignature(rule) {
    const talkgroups = [...new Set(rule.talkgroups.map((tg) => tg.id))]
      .sort((a, b) => a - b)
      .join(',');
    const keywords = [...new Set(rule.keywords.map((keyword) =>
      keyword.trim().toLowerCase(),
    ))]
      .sort()
      .join('\u0001');
    const sources = [...new Set((rule.sources || []).map((source) =>
      `${source.id || ''}:${(source.alias || '').toLowerCase()}`,
    ))]
      .sort()
      .join('\u0001');
    return [
      rule.name,
      rule.systemId,
      talkgroups,
      rule.mode,
      rule.keywordRegex ? 'regex' : 'words',
      keywords,
      sources,
    ].join('\u0002');
  }

  function mergeImportedRules(current, incoming, replace) {
    const next = replace ? incoming : current.slice();
    let added = 0;
    let skipped = 0;

    if (replace) {
      const usedIds = new Set();
      for (const rule of next) {
        while (usedIds.has(rule.id)) rule.id = newRuleId();
        usedIds.add(rule.id);
      }
      added = next.length;
    } else {
      const byId = new Map(current.map((rule) => [rule.id, rule]));
      const usedIds = new Set(current.map((rule) => rule.id));
      const seen = new Set(current.map(ruleSignature));
      const addedRules = [];
      for (const rule of incoming) {
        const sameId = byId.get(rule.id);
        if (sameId) {
          if (ruleSignature(sameId) === ruleSignature(rule)) {
            skipped += 1;
            continue;
          }
          while (usedIds.has(rule.id)) rule.id = newRuleId();
        }
        const signature = ruleSignature(rule);
        if (seen.has(signature)) {
          skipped += 1;
          continue;
        }
        while (usedIds.has(rule.id)) rule.id = newRuleId();
        usedIds.add(rule.id);
        seen.add(signature);
        addedRules.push(rule);
        added += 1;
      }
      next.push(...addedRules);
    }

    if (next.length > MAX_RULES) {
      throw new Error(`Keep at most ${MAX_RULES} rules.`);
    }
    const systems = new Set(next.map((rule) => rule.systemId));
    if (systems.size > MAX_RULE_SYSTEMS) {
      throw new Error(`Rules can cover at most ${MAX_RULE_SYSTEMS} systems.`);
    }
    return { rules: next, added, skipped };
  }

  async function importMobileAlertRules() {
    const file = await pickFile();
    if (!file) return;
    let incoming;
    try {
      const doc = readBackupDoc(await file.text(), 'alertRules');
      if (!Array.isArray(doc.rules) || doc.rules.length === 0) {
        throw new Error('That file has no alert rules.');
      }
      incoming = normalizeImportedRules(doc.rules);
    } catch (error) {
      toast(error.message, 'error');
      return;
    }

    const current = state.notifications?.rules || [];
    let mode = 'add';
    if (current.length > 0) {
      mode = await chooseImportMode(
        'Import mobile rules',
        `Add these ${incoming.length} alert rule` +
          `${incoming.length === 1 ? '' : 's'} after your current rules, or ` +
          'replace your current rules with them?',
      );
      if (!mode) return;
    }

    let result;
    try {
      result = mergeImportedRules(current, incoming, mode === 'replace');
    } catch (error) {
      toast(error.message, 'error');
      return;
    }
    if (mode === 'add' && result.added === 0) {
      toast('You already had everything in this file.');
      return;
    }

    try {
      const data = await api('/api/notifications/rules', {
        method: 'PUT',
        body: { rules: result.rules },
      });
      state.notifications = data;
      render();
      if (mode === 'replace') {
        toast(
          `Replaced your rules with ${result.added} imported rule` +
            `${result.added === 1 ? '' : 's'}.`,
        );
      } else if (result.skipped > 0) {
        toast(
          `Imported ${result.added} rule` +
            `${result.added === 1 ? '' : 's'}. Skipped ${result.skipped} ` +
            'duplicate rule' +
            `${result.skipped === 1 ? '' : 's'}.`,
        );
      } else {
        toast(
          `Imported ${result.added} rule` +
            `${result.added === 1 ? '' : 's'}.`,
        );
      }
    } catch (error) {
      toast(error.message || "Couldn't import those rules.", 'error');
    }
  }

  function listenHash(systemId, ids) {
    return (
      `#/listen?system=${encodeURIComponent(systemId)}` +
      `&tg=${ids.join(',')}`
    );
  }

  function parseRoute() {
    const hash = location.hash || '';
    if (hash.startsWith('#/system/')) {
      const systemId = decodeURIComponent(hash.slice('#/system/'.length));
      if (SYSTEM_ID.test(systemId)) return { name: 'system', systemId };
      return { name: 'systems' };
    }
    if (hash.startsWith('#/listen')) {
      const query = new URLSearchParams(
        hash.includes('?') ? hash.slice(hash.indexOf('?') + 1) : '',
      );
      const systemId = query.get('system') || '';
      const tgIds = (query.get('tg') || '')
        .split(',')
        .map((value) => Number(value))
        .filter((value) => Number.isInteger(value));
      if (SYSTEM_ID.test(systemId) && tgIds.length > 0) {
        const callId = query.get('call') || '';
        const rawStart = Number(query.get('ts'));
        const highlightStartTime =
          Number.isFinite(rawStart) && rawStart > 0 ? rawStart : null;
        return {
          name: 'listen',
          systemId,
          tgIds,
          highlightCallId: callId || null,
          highlightStartTime,
        };
      }
      return { name: 'systems' };
    }
    if (hash === '#/favorites') return { name: 'favorites' };
    if (hash === '#/notifications') return { name: 'settings' };
    if (hash === '#/search') return { name: 'search' };
    if (hash === '#/settings') return { name: 'settings' };
    if (hash === '#/info') return { name: 'info' };
    return { name: 'systems' };
  }

  function updateNav(route) {
    const active =
      route.name === 'system' || route.name === 'listen'
        ? 'systems'
        : route.name;
    for (const link of $$('#nav a')) {
      if (link.dataset.nav === active) {
        link.setAttribute('aria-current', 'page');
      } else {
        link.removeAttribute('aria-current');
      }
    }
  }

  function go(hash) {
    if (location.hash === hash) {
      render();
    } else {
      location.hash = hash;
    }
  }

  function setMenu(open) {
    const nav = $('#nav');
    const button = $('#menu-button');
    if (!nav || !button) return;
    nav.classList.toggle('open', open);
    button.setAttribute('aria-expanded', String(open));
    button.textContent = open ? 'Close' : 'Menu';
  }

  let activeToken = null;
  let searchReturn = null;

  function startToken() {
    if (activeToken) {
      activeToken.cancelled = true;
      for (const cleanup of activeToken.cleanups.splice(0)) {
        try {
          cleanup();
        } catch {
          // A cleanup must not stop the next page.
        }
      }
    }
    const token = {
      cancelled: false,
      cleanups: [],
      add(cleanup) {
        if (this.cancelled) {
          try {
            cleanup();
          } catch {
            // Ignore.
          }
        } else {
          this.cleanups.push(cleanup);
        }
      },
    };
    activeToken = token;
    return token;
  }

  function currentRoute() {
    return parseRoute();
  }

  function render() {
    stopPlayback();
    setMenu(false);
    const token = startToken();
    const route = parseRoute();
    if (
      route.name !== 'search' &&
      !(route.name === 'listen' && route.highlightCallId)
    ) {
      searchReturn = null;
    }
    updateNav(route);
    // A fresh element per view drops every listener the last view attached.
    // Views attach click handlers to their root and lists; reusing one element
    // would stack old handlers on each navigation.
    const oldView = $('#view');
    const root = document.createElement('div');
    root.id = 'view';
    root.tabIndex = -1;
    oldView.replaceWith(root);
    window.scrollTo(0, 0);

    const show = (promise) => {
      Promise.resolve(promise).catch((error) => {
        if (token.cancelled) return;
        console.error(error);
        root.innerHTML = `<section class="page"><div class="empty">
          <h2>Something went wrong</h2>
          <p>${esc(error?.message || 'Try reloading the page.')}</p>
        </div></section>`;
      });
    };

    switch (route.name) {
      case 'system':
        show(viewTalkgroups(root, route.systemId, token));
        break;
      case 'listen':
        show(
          viewListener(
            root,
            route.systemId,
            route.tgIds,
            token,
            route.highlightCallId,
            route.highlightStartTime,
          ),
        );
        break;
      case 'favorites':
        show(viewFavorites(root, token));
        break;
      case 'search':
        show(viewSearch(root, token));
        break;
      case 'settings':
        show(viewSettings(root, token));
        break;
      case 'info':
        show(viewInfo(root));
        break;
      default:
        show(viewSystems(root, token));
    }
    renderAccountButton();
  }

  // ---------------------------------------------------------------- Systems

  async function viewSystems(root, token) {
    root.innerHTML = `<section class="page">
      <div class="page-head">
        <h1>Systems</h1>
      </div>
      <div id="systems-body"><div class="spinner" role="status" aria-label="Loading systems"></div></div>
    </section>`;
    if (!state.systems && !state.systemsError) {
      await ensureSystems();
    }
    if (token.cancelled) return;
    const body = $('#systems-body', root);
    if (!state.systems && state.systemsError) {
      body.innerHTML = `<div class="empty">
        <p>${esc(state.systemsError)}</p>
        <button type="button" id="retry-systems">Retry</button>
      </div>`;
      $('#retry-systems', body).addEventListener('click', async () => {
        await ensureSystems(true);
        render();
      });
      return;
    }
    const systems = allSystems();
    if (systems.length === 0) {
      body.innerHTML = `<div class="empty">
        <p>No systems found.</p>
        <button type="button" id="retry-systems">Retry</button>
      </div>`;
      $('#retry-systems', body).addEventListener('click', async () => {
        await ensureSystems(true);
        render();
      });
      return;
    }
    body.innerHTML = `<div class="list">${systems
      .map((system) => `<button type="button" class="system-card" data-system="${esc(system.id)}">
        <span class="system-main">
          <h2>${esc(system.name)}</h2>
          <p>${esc(
            system.hidden
              ? 'Hidden system'
              : (system.description || '').trim() ||
                  'No description',
          )}</p>
        </span>
        <span class="chev" aria-hidden="true">›</span>
      </button>`)
      .join('')}</div>`;
    body.addEventListener('click', (event) => {
      const card = event.target.closest('[data-system]');
      if (card) go(`#/system/${encodeURIComponent(card.dataset.system)}`);
    });
  }

  // ------------------------------------------------------------- Talkgroups

  async function viewTalkgroups(root, systemId, token) {
    const name = systemName(systemId);
    root.innerHTML = `<section class="page">
      <div class="page-head">
        <a class="back" href="#/systems">← Systems</a>
        <h1>${esc(name)}</h1>
      </div>
      <div id="talkgroups-body"><div class="spinner" role="status" aria-label="Loading talkgroups"></div></div>
    </section>`;
    let talkgroups;
    try {
      talkgroups = await getTalkgroups(systemId);
    } catch (error) {
      if (token.cancelled) return;
      const body = $('#talkgroups-body', root);
      body.innerHTML = `<div class="empty">
        <p>${esc(error.message || "Couldn't load talkgroups.")}</p>
        <button type="button" id="retry-talkgroups">Retry</button>
      </div>`;
      $('#retry-talkgroups', body).addEventListener('click', () => {
        talkgroupCache.delete(systemId);
        render();
      });
      return;
    }
    if (token.cancelled) return;
    if (talkgroups.length === 0) {
      $('#talkgroups-body', root).innerHTML =
        '<div class="empty"><p>No talkgroups found for this system.</p></div>';
      return;
    }

    root.innerHTML = `<section class="page">
      <div class="page-head">
        <a class="back" href="#/systems">← Systems</a>
        <h1>${esc(name)}</h1>
      </div>
      <div class="section">
        <div class="toolbar listener-head">
          <div class="search-field">
            <input type="search" id="tg-search" placeholder="Search talkgroups" aria-label="Search talkgroups by name, description, or ID">
          </div>
          <label class="toggle"><input type="checkbox" id="only-transcribed"${storage.get('onlyTranscribed', false) === true ? ' checked' : ''}> Only transcribed</label>
          <button type="button" class="primary" id="listen-selected-top" disabled>
            Listen to Selected
          </button>
        </div>
        <div class="list mt-12" id="tg-list"></div>
      </div>
      <div id="tg-footer"></div>
    </section>`;

    const search = $('#tg-search', root);
    const only = $('#only-transcribed', root);
    const list = $('#tg-list', root);
    const footer = $('#tg-footer', root);
    const selected = new Set();

    function draw() {
      const query = search.value.trim().toLowerCase();
      const filtered = talkgroups.filter((tg) => {
        const matches =
          !query ||
          String(tg.name || '').toLowerCase().includes(query) ||
          String(tg.description || '').toLowerCase().includes(query) ||
          String(tg.id).includes(query);
        if (!matches) return false;
        if (only.checked && tg.transcribe !== true) return false;
        // Talkgroups Clearcut has never heard have no lastSeen. Hide them from
        // the browse list, but let a search find them by name or ID.
        const hasCalls =
          typeof tg.lastSeen === 'number' &&
          Number.isFinite(tg.lastSeen) &&
          tg.lastSeen > 0;
        return Boolean(query) || hasCalls;
      });
      const emptyMessage = query
        ? 'No talkgroups match that search.'
        : only.checked
          ? 'No transcribed talkgroups with calls found for this system.'
          : 'No talkgroups with calls found for this system.';
      list.innerHTML = filtered.length
        ? filtered
            .map((tg) => {
              const id = Number(tg.id);
              const checkboxId = `tg-${id}`;
              const lastHeard = formatLastHeard(tg.lastSeen);
              return `<div class="tg-row${selected.has(id) ? ' tg-selected' : ''}">
                <input type="checkbox" id="${checkboxId}" data-tg-check="${id}"
                  ${selected.has(id) ? 'checked' : ''}
                  aria-label="Select ${esc(tg.name)}">
                <div class="tg-info">
                  <a class="tg-name" href="${esc(listenHash(systemId, [id]))}">${esc(tg.name)}</a>
                  <label class="tg-id" for="${checkboxId}">ID ${esc(String(id))}</label>
                  <label class="tg-desc" for="${checkboxId}">${esc(
                    (tg.description || '').trim() ||
                      (tg.transcribe === true ? 'Transcribed' : 'No description'),
                  )}</label>
                  ${lastHeard ? `<label class="tg-last-heard" for="${checkboxId}">Last heard ${esc(lastHeard)}</label>` : ''}
                </div>
                ${tg.transcribe === true ? '<span class="badge accent">Transcribed</span>' : ''}
                <button type="button" class="tg-open" data-open-tg="${id}"
                  aria-label="Listen to ${esc(tg.name)}">Listen</button>
              </div>`;
            })
            .join('')
        : `<div class="empty"><p>${emptyMessage}</p></div>`;
      const label = selected.size
        ? `Listen to Selected (${selected.size})`
        : 'Listen to Selected';
      const top = $('#listen-selected-top', root);
      top.disabled = selected.size === 0;
      top.textContent = label;
      footer.innerHTML = `<button type="button" class="primary block" id="listen-selected"
        ${selected.size === 0 ? 'disabled' : ''}>${label}</button>`;
    }

    search.addEventListener('input', draw);
    only.addEventListener('change', () => {
      storage.set('onlyTranscribed', only.checked);
      draw();
    });
    list.addEventListener('change', (event) => {
      const checkbox = event.target.closest('[data-tg-check]');
      if (!checkbox) return;
      const id = Number(checkbox.dataset.tgCheck);
      if (checkbox.checked) selected.add(id);
      else selected.delete(id);
      draw();
    });
    list.addEventListener('click', (event) => {
      const open = event.target.closest('[data-open-tg]');
      if (!open) return;
      go(listenHash(systemId, [Number(open.dataset.openTg)]));
    });
    const listen = () => {
      if (selected.size > 0) go(listenHash(systemId, [...selected]));
    };
    $('#listen-selected-top', root).addEventListener('click', listen);
    footer.addEventListener('click', (event) => {
      if (event.target.closest('#listen-selected')) listen();
    });
    draw();
  }

  // --------------------------------------------------------------- Listener

  async function viewListener(
    root,
    systemId,
    tgIds,
    token,
    highlightCallId = null,
    highlightStartTime = null,
  ) {
    let talkgroups = [];
    if (talkgroupCache.has(systemId)) {
      const all = talkgroupCache.get(systemId);
      talkgroups = tgIds.map(
        (id) =>
          all.find((tg) => Number(tg.id) === id) || {
            id,
            name: `Talkgroup ${id}`,
          },
      );
    } else {
      try {
        const all = await getTalkgroups(systemId);
        talkgroups = tgIds.map(
          (id) =>
            all.find((tg) => Number(tg.id) === id) || {
              id,
              name: `Talkgroup ${id}`,
            },
        );
      } catch {
        talkgroups = tgIds.map((id) => ({ id, name: `Talkgroup ${id}` }));
      }
    }
    if (token.cancelled) return;

    const selectedNames = talkgroups.map((tg) => tg.name).join(', ');
    const controlsCollapsed =
      storage.get('listenerControlsCollapsed', false) === true;
    root.innerHTML = `<section class="page">
      <div class="page-head">
        <a class="back" href="#/system/${encodeURIComponent(systemId)}">← ${esc(systemName(systemId))}</a>
        <div class="listener-head-row">
          <button type="button" class="header-toggle" id="listener-toggle"
            aria-expanded="${controlsCollapsed ? 'false' : 'true'}"
            title="${controlsCollapsed ? 'Show stream controls' : 'Hide stream controls'}">
            <h1>Stream <span class="chev" aria-hidden="true">${controlsCollapsed ? '▸' : '▾'}</span></h1>
          </button>
          <button type="button" id="add-favorite">Add to Favorites</button>
        </div>
      </div>
      <div id="listener-controls" class="${controlsCollapsed ? 'hidden' : ''}">
        <p class="selected-tgs">Selected talkgroups: ${esc(selectedNames)}</p>
        <div class="toolbar">
          <div class="search-field">
            <input type="search" id="call-search" placeholder="Search calls by transcript" aria-label="Search calls">
          </div>
          <label class="toggle">
            <input type="checkbox" id="auto-play" ${state.autoPlay ? 'checked' : ''}>
            Auto-play new calls
          </label>
        </div>
      </div>
      <div class="status-line" id="listener-status"></div>
      <div class="list" id="call-list"></div>
      <div id="call-footer"></div>
    </section>`;

    const toggleButton = $('#listener-toggle', root);
    const controls = $('#listener-controls', root);
    const searchInput = $('#call-search', root);
    const list = $('#call-list', root);
    const footer = $('#call-footer', root);
    const status = $('#listener-status', root);
    const favoriteButton = $('#add-favorite', root);
    const autoPlayInput = $('#auto-play', root);

    toggleButton.addEventListener('click', () => {
      const collapsed = !controls.classList.contains('hidden');
      controls.classList.toggle('hidden', collapsed);
      toggleButton.setAttribute('aria-expanded', String(!collapsed));
      toggleButton.title = collapsed
        ? 'Show stream controls'
        : 'Hide stream controls';
      $('.chev', toggleButton).textContent = collapsed ? '▸' : '▾';
      storage.set('listenerControlsCollapsed', collapsed);
    });

    let calls = [];
    let systemAliases = aliasCache.get(systemId) || {};
    let initialLoading = true;
    let loadFailed = false;
    let loadingMore = false;
    let loadMoreFailed = false;
    let hasMore = true;
    let search = '';
    let pagesLeft = 12;
    const transcribing = new Set();
    let focusedCallId = highlightCallId;
    let focusedStartTime = highlightStartTime;
    let revealing = Boolean(focusedCallId);

    function isHighlightedCall(call) {
      if (!call || !focusedCallId) return false;
      if (String(call.id) === String(focusedCallId)) return true;
      return (
        Array.isArray(call.replacesCallIds) &&
        call.replacesCallIds.some((id) => String(id) === String(focusedCallId))
      );
    }

    function scrollToFocusedCall() {
      requestAnimationFrame(() => {
        const target = calls.find(isHighlightedCall);
        if (!target) return;
        const card = list.querySelector(
          `[data-call-id="${CSS.escape(String(target.id))}"]`,
        );
        card?.scrollIntoView({ block: 'center' });
      });
    }

    function focusCall(call) {
      if (!call || call.id == null || String(call.id).trim() === '') return;
      focusedCallId = String(call.id);
      focusedStartTime = Number.isFinite(call.startTime)
        ? call.startTime
        : null;
      if (!calls.some(isHighlightedCall)) return;
      // Leave any transcript search so the call appears with the rest of the
      // stream for context.
      search = '';
      searchInput.value = '';
      pagesLeft = 12;
      drawCalls();
      scrollToFocusedCall();
    }

    function talkgroupName(id) {
      const tg = talkgroups.find((item) => Number(item.id) === Number(id));
      return tg ? tg.name : `Talkgroup ${id}`;
    }

    function callsUrl(before) {
      const ids = tgIds.join(',');
      return (
        `/api/clearcut/calls?system=${encodeURIComponent(systemId)}` +
        `&talkgroup=${ids}` +
        (before ? `&before_ts=${encodeURIComponent(before)}` : '')
      );
    }

    function visibleCalls() {
      if (!search) return calls;
      const query = search.toLowerCase();
      return calls.filter((call) =>
        transcriptOf(call).toLowerCase().includes(query),
      );
    }

    function updateFavoriteButton() {
      const saved = isFavorite(systemId, talkgroups);
      favoriteButton.textContent = saved ? 'In Favorites' : 'Add to Favorites';
      favoriteButton.disabled = saved;
    }

    function drawFooter() {
      if (loadingMore) {
        footer.innerHTML = `<div class="list-footer"><span><span class="spinner inline"></span> Loading calls…</span></div>`;
      } else if (loadFailed) {
        footer.innerHTML = '';
      } else if (calls.length === 0) {
        footer.innerHTML = '';
      } else if (!hasMore) {
        footer.innerHTML = '<div class="list-footer">No older calls.</div>';
      } else if (search && pagesLeft <= 0) {
        footer.innerHTML = `<div class="list-footer">
          <span>Searched back to ${esc(formatTimestamp(calls[calls.length - 1]?.startTime))}</span>
          <button type="button" id="search-further">Search Further Back</button>
        </div>`;
      } else {
        footer.innerHTML = `<div class="list-footer">
          <button type="button" id="load-more" ${loadingMore ? 'disabled' : ''}>Load More Calls</button>
        </div>`;
      }
    }

    function drawCalls() {
      const visible = visibleCalls();
      if (initialLoading) {
        list.innerHTML = '<div class="spinner" role="status" aria-label="Loading calls"></div>';
        status.textContent = '';
      } else if (loadFailed) {
        list.innerHTML = `<div class="empty">
          <p>Couldn't load calls.</p>
          <button type="button" id="retry-calls">Retry</button>
        </div>`;
        status.textContent = '';
      } else if (visible.length === 0) {
        list.innerHTML = `<div class="empty"><p>${
          search ? `No calls match “${esc(search)}”.` : 'No calls found.'
        }</p></div>`;
        status.textContent = '';
      } else {
        list.innerHTML = visible
          .map((call) =>
            callCardHtml(call, {
              talkgroupName: talkgroupName(call.talkgroup),
              playing: state.playingId === String(call.id),
              transcribing: transcribing.has(String(call.id)),
              aliases: systemAliases,
              systemId,
              highlighted: isHighlightedCall(call),
            }),
          )
          .join('');
        const shown = visible.length;
        status.textContent =
          search && shown !== calls.length
            ? `${shown} of ${calls.length} loaded calls match`
            : '';
      }
      drawFooter();
      updateFavoriteButton();
    }

    function queueAutoLoad() {
      setTimeout(() => {
        if (token.cancelled) return;
        maybeLoadMore();
      }, 80);
    }

    function drawAll() {
      drawCalls();
      queueAutoLoad();
    }

    playbackListener = drawCalls;

    getAliases(systemId, true)
      .then((aliases) => {
        if (token.cancelled) return;
        systemAliases = aliases;
        drawCalls();
      })
      .catch(() => {});

    async function fetchLatest() {
      try {
        const newestKnown = calls.length ? calls[0].startTime : null;
        const latest = await api(callsUrl());
        if (token.cancelled) return false;
        const list = Array.isArray(latest) ? latest : [];
        const oldestLatest = list.length ? list[list.length - 1].startTime : null;
        const hasGap =
          newestKnown !== null &&
          oldestLatest !== null &&
          oldestLatest > newestKnown;
        if (hasGap) {
          calls = [];
          hasMore = true;
        }
        calls = mergeCalls(calls, list);
        initialLoading = false;
        loadFailed = false;
        loadMoreFailed = false;
        drawAll();
        return true;
      } catch (error) {
        if (token.cancelled) return false;
        initialLoading = false;
        loadFailed = calls.length === 0;
        drawAll();
        return false;
      }
    }

    async function fetchMore({ manual = false } = {}) {
      if (initialLoading || loadingMore || !hasMore || calls.length === 0) {
        return;
      }
      if (loadMoreFailed && !manual) return;
      loadingMore = true;
      loadMoreFailed = false;
      drawFooter();
      try {
        const last = calls[calls.length - 1].startTime;
        const older = await api(callsUrl(last));
        if (token.cancelled) return;
        const list = Array.isArray(older) ? older : [];
        const before = calls.length;
        calls = mergeCalls(calls, list);
        hasMore = calls.length > before;
      } catch {
        loadMoreFailed = true;
        toast("Couldn't load more calls.", 'error');
      } finally {
        loadingMore = false;
        if (!token.cancelled) drawAll();
      }
    }

    function maybeLoadMore() {
      if (
        token.cancelled ||
        revealing ||
        initialLoading ||
        loadingMore ||
        !hasMore ||
        loadMoreFailed ||
        calls.length === 0
      ) {
        return;
      }
      const nearBottom =
        window.innerHeight + window.scrollY >=
        document.documentElement.scrollHeight - 800;
      if (!nearBottom) return;
      if (search) {
        if (pagesLeft <= 0) return;
        pagesLeft--;
      }
      fetchMore();
    }

    searchInput.addEventListener('input', () => {
      search = searchInput.value.trim();
      pagesLeft = 12;
      // Like mobile, searching keeps paging back through older calls while
      // the list is too short, until it finds matches or hits the page limit.
      drawAll();
    });

    list.addEventListener('click', async (event) => {
      if (event.target.closest('#retry-calls')) {
        initialLoading = true;
        loadFailed = false;
        drawAll();
        fetchLatest();
        return;
      }
      const action = event.target.closest('[data-call-action]');
      if (!action) return;
      const card = action.closest('[data-call-id]');
      if (!card) return;
      const call = calls.find((item) => String(item.id) === card.dataset.callId);
      if (!call) return;
      if (action.dataset.callAction === 'play') {
        playCall(call);
        drawCalls();
      } else if (action.dataset.callAction === 'menu') {
        showCallActions(call, systemId, (target) => focusCall(target));
      } else if (action.dataset.callAction === 'transcribe') {
        await transcribeCall(call, systemId, {
          transcribing,
          rerender: drawCalls,
          reload: fetchLatest,
        });
      }
    });

    footer.addEventListener('click', (event) => {
      if (event.target.closest('#load-more')) {
        fetchMore({ manual: true });
      } else if (event.target.closest('#search-further')) {
        pagesLeft = 12;
        fetchMore({ manual: true });
      }
    });

    favoriteButton.addEventListener('click', () => {
      if (addFavorite(systemId, talkgroups)) {
        toast('Added to favorites!');
        updateFavoriteButton();
      }
    });

    autoPlayInput.addEventListener('change', () => {
      state.autoPlay = autoPlayInput.checked;
      storage.set('autoPlay', state.autoPlay);
    });

    const onScroll = () => maybeLoadMore();
    window.addEventListener('scroll', onScroll, { passive: true });
    window.addEventListener('resize', onScroll);
    token.add(() => {
      window.removeEventListener('scroll', onScroll);
      window.removeEventListener('resize', onScroll);
      if (playbackListener === drawCalls) playbackListener = null;
    });

    await fetchLatest();
    if (token.cancelled) return;

    async function revealHighlightedCall() {
      if (!focusedCallId) return;
      try {
        let pages = 0;
        while (
          !token.cancelled &&
          !calls.some(isHighlightedCall) &&
          hasMore &&
          !loadMoreFailed &&
          pages < 20
        ) {
          const oldest = calls.length
            ? calls[calls.length - 1].startTime
            : null;
          if (
            focusedStartTime != null &&
            oldest != null &&
            oldest < focusedStartTime
          ) {
            break;
          }
          pages++;
          const before = calls.length;
          await fetchMore();
          if (calls.length === before) break;
        }
        if (token.cancelled) return;
        if (!calls.some(isHighlightedCall)) {
          toast("Couldn't find that call.");
          return;
        }
        drawCalls();
        scrollToFocusedCall();
      } finally {
        revealing = false;
      }
    }

    if (focusedCallId) await revealHighlightedCall();
    if (token.cancelled) return;

    const streamUrl =
      `/api/clearcut/stream?system=${encodeURIComponent(systemId)}` +
      `&talkgroup=${tgIds.join(',')}`;
    let openedBefore = false;
    let streamStopped = false;
    let events = null;
    let retryTimer = null;
    let retryDelay = 1000;

    function scheduleReconnect() {
      if (streamStopped) return;
      const delay = retryDelay;
      retryDelay = Math.min(retryDelay * 2, 30000);
      clearTimeout(retryTimer);
      retryTimer = setTimeout(() => {
        retryTimer = null;
        openStream();
      }, delay);
    }

    function openStream() {
      if (streamStopped) return;
      clearTimeout(retryTimer);
      retryTimer = null;
      if (events) {
        const previous = events;
        events = null;
        previous.close();
      }
      const source = new EventSource(streamUrl);
      events = source;
      source.onopen = () => {
        if (events !== source) return;
        retryDelay = 1000;
        if (openedBefore) fetchLatest();
        openedBefore = true;
      };
      source.onmessage = (event) => {
        if (events !== source) return;
        let data;
        try {
          data = JSON.parse(event.data);
        } catch {
          return;
        }
        if (data.upload && typeof data.upload === 'object') {
          const liveCall = normalizeCall(data.upload);
          calls = mergeCalls(calls, [liveCall]);
          initialLoading = false;
          if (
            state.autoPlay &&
            liveCall.audioFile &&
            state.playingId !== String(liveCall.id)
          ) {
            playCall(liveCall);
          }
          drawAll();
        } else if (data.transcript && typeof data.transcript === 'object') {
          const index = calls.findIndex(
            (call) => String(call.id) === String(data.transcript.callId),
          );
          if (index >= 0) {
            calls[index] = {
              ...calls[index],
              transcript:
                typeof data.transcript.text === 'string'
                  ? data.transcript.text
                  : '',
            };
            drawAll();
          }
        }
      };
      source.onerror = () => {
        if (events !== source) return;
        events = null;
        source.close();
        openedBefore = true;
        scheduleReconnect();
      };
    }

    function reconnectNow() {
      if (streamStopped) return;
      clearTimeout(retryTimer);
      retryTimer = null;
      retryDelay = 1000;
      openedBefore = false;
      openStream();
      fetchLatest();
    }

    function onVisibilityChange() {
      if (document.visibilityState === 'visible') reconnectNow();
    }
    function onPageShow(event) {
      if (event.persisted) reconnectNow();
    }
    function onOnline() {
      reconnectNow();
    }

    document.addEventListener('visibilitychange', onVisibilityChange);
    window.addEventListener('online', onOnline);
    window.addEventListener('pageshow', onPageShow);
    openStream();
    token.add(() => {
      streamStopped = true;
      clearTimeout(retryTimer);
      retryTimer = null;
      if (events) {
        const current = events;
        events = null;
        current.close();
      }
      document.removeEventListener('visibilitychange', onVisibilityChange);
      window.removeEventListener('online', onOnline);
      window.removeEventListener('pageshow', onPageShow);
    });
    updateFavoriteButton();
  }

  async function transcribeCall(call, systemId, { transcribing, rerender, reload }) {
    const id = String(call.id);
    if (transcribing.has(id)) return;
    transcribing.add(id);
    rerender();
    try {
      await api(
        `/api/clearcut/transcribe?id=${encodeURIComponent(id)}`,
        { method: 'POST' },
      );
      await reload?.();
    } catch (error) {
      toast(error.message || "Couldn't transcribe that call.", 'error');
    } finally {
      transcribing.delete(id);
      rerender();
    }
  }

  // --------------------------------------------------------------- Favorites

  function viewFavorites(root, token) {
    root.innerHTML = `<section class="page">
      <div class="page-head">
        <h1>Favorites</h1>
      </div>
      <div id="fav-account"></div>
      <div class="toolbar" id="fav-toolbar"></div>
      <div id="fav-list"></div>
    </section>`;

    const account = $('#fav-account', root);
    const toolbar = $('#fav-toolbar', root);
    const list = $('#fav-list', root);
    function drawAccount() {
      if (
        state.user &&
        favoritesDiffer() &&
        !favoritesConflictIgnored()
      ) {
        account.innerHTML = `<div class="account-card">
          <div class="account-main">
            <h2>@${esc(state.user.username)}</h2>
            <p class="small muted">Browser favorites and account favorites are different.</p>
          </div>
          <div class="account-actions">
            <button type="button" data-account-resolve>Resolve</button>
            <button type="button" data-ignore-fav-conflict>Ignore</button>
          </div>
        </div>`;
      } else {
        account.innerHTML = '';
      }
    }

    function drawToolbar() {
      const listNow = favorites();
      toolbar.innerHTML = `
        <button type="button" data-export ${listNow.length === 0 ? 'disabled' : ''}>Export Favorites</button>
        <button type="button" data-import>Import Favorites</button>
        <span class="spacer"></span>
        <span class="muted small">${listNow.length} favorite${listNow.length === 1 ? '' : 's'}</span>`;
    }

    function drawList() {
      const listNow = favorites();
      if (listNow.length === 0) {
        list.innerHTML = `<div class="empty">
          <p>No favorites yet.</p>
          <p class="small">Add one from a call stream.</p>
          <a class="button" href="#/systems">Browse systems</a>
        </div>`;
        return;
      }
      list.innerHTML = `<div class="list">${listNow
        .map((favorite, index) => {
          const custom = favoriteCustomName(favorite);
          const names = favoriteDisplayName(favorite);
          const system = systemName(favorite.systemId);
          const subtitle = custom
            ? `${system} · ${favoriteTalkgroupNames(favorite)}`
            : system;
          return `<div class="fav-row" data-fav-index="${index}">
            <button type="button" class="fav-drag" data-drag="${index}" aria-label="Drag to reorder" title="Drag to reorder">⋮⋮</button>
            <button type="button" class="fav-open" data-open-fav="${index}">
              <span class="fav-title">${esc(names)}</span>
              <span class="fav-sub">${esc(subtitle)}</span>
            </button>
            <div class="fav-controls">
              <button type="button" class="small-button" data-rename="${index}" aria-label="Edit favorite" title="Edit favorite">✎</button>
              <button type="button" class="small-button danger" data-del="${index}" aria-label="Remove favorite">Remove</button>
            </div>
          </div>`;
        })
        .join('')}</div>`;
    }

    function editFavorite(index) {
      const favorite = favorites()[index];
      if (!favorite) return;
      const systemId = favorite.systemId;
      const selected = new Map();
      for (const tg of favorite.talkgroups) {
        const id = Number(tg.id);
        selected.set(id, { id, name: tg.name || `Talkgroup ${id}` });
      }
      let talkgroups = [];
      let filter = '';

      const wrap = document.createElement('div');
      wrap.innerHTML = `
        <label class="field">Favorite name
          <input id="favorite-name-input" maxlength="200" autocomplete="off"
            value="${esc(favoriteCustomName(favorite))}"
            placeholder="${esc(favoriteTalkgroupNames(favorite))}">
        </label>
        <p class="small muted">Leave blank to show the talkgroup names.</p>
        <div class="field">Talkgroups (<span id="favorite-tg-count">${selected.size}</span> chosen)
          <input type="search" id="favorite-tg-filter" class="mt-8" placeholder="Search talkgroups">
          <div class="check-list mt-8" id="favorite-tg-list"></div>
        </div>
        <p class="form-error" id="favorite-error" role="alert"></p>`;
      const nameInput = $('#favorite-name-input', wrap);
      const filterInput = $('#favorite-tg-filter', wrap);
      const tgList = $('#favorite-tg-list', wrap);
      const tgCount = $('#favorite-tg-count', wrap);
      const error = $('#favorite-error', wrap);

      function availableTalkgroups() {
        const known = new Set(talkgroups.map((tg) => Number(tg.id)));
        return [
          ...talkgroups,
          ...[...selected.values()].filter((tg) => !known.has(tg.id)),
        ];
      }

      function drawTalkgroups() {
        const query = filter.trim().toLowerCase();
        const available = availableTalkgroups().filter(
          (tg) =>
            !query ||
            String(tg.name || '').toLowerCase().includes(query) ||
            String(tg.description || '').toLowerCase().includes(query) ||
            String(tg.id).includes(query),
        );
        tgList.innerHTML = available.length
          ? available
              .map((tg) => {
                const id = Number(tg.id);
                return `<label class="check-row">
                  <input type="checkbox" data-favorite-tg="${id}" ${selected.has(id) ? 'checked' : ''}>
                  <span class="check-main">
                    <span class="check-name">${esc(tg.name || `Talkgroup ${id}`)}</span>
                    <span class="check-desc">ID ${id}${tg.description ? ` · ${esc(String(tg.description).trim())}` : ''}</span>
                  </span>
                </label>`;
              })
              .join('')
          : '<p class="muted small">No talkgroups match that search.</p>';
        tgCount.textContent = String(selected.size);
      }

      async function loadTalkgroups() {
        tgList.innerHTML = '<div class="spinner" role="status" aria-label="Loading talkgroups"></div>';
        try {
          talkgroups = (await getTalkgroups(systemId)).map((tg) => ({
            ...tg,
            id: Number(tg.id),
          }));
        } catch (loadError) {
          talkgroups = [];
          error.textContent = loadError.message || "Couldn't load talkgroups.";
        }
        drawTalkgroups();
      }

      filterInput.addEventListener('input', () => {
        filter = filterInput.value;
        drawTalkgroups();
      });
      tgList.addEventListener('change', (event) => {
        const box = event.target.closest('[data-favorite-tg]');
        if (!box) return;
        const id = Number(box.dataset.favoriteTg);
        const tg = availableTalkgroups().find((item) => Number(item.id) === id);
        if (box.checked && tg) {
          selected.set(id, { id, name: tg.name || `Talkgroup ${id}` });
        } else {
          selected.delete(id);
        }
        error.textContent = '';
        tgCount.textContent = String(selected.size);
      });

      showModal({
        title: 'Edit Favorite',
        body: wrap,
        wide: true,
        actions: [
          { label: 'Cancel', onClick: (close) => close() },
          {
            label: 'Save',
            kind: 'primary',
            onClick: (close) => {
              if (selected.size === 0) {
                error.textContent = 'Choose at least one talkgroup.';
                return;
              }
              const nextTalkgroups = [...selected.values()].map((tg) => ({
                id: tg.id,
                name: tg.name,
              }));
              const key = favoriteKey({ systemId, talkgroups: nextTalkgroups });
              const duplicate = favorites().some(
                (other, otherIndex) =>
                  otherIndex !== index && favoriteKey(other) === key,
              );
              if (duplicate) {
                error.textContent = 'A favorite with those talkgroups already exists.';
                return;
              }
              const name = nameInput.value.trim().slice(0, 200);
              if (name) favorite.name = name;
              else delete favorite.name;
              favorite.talkgroups = nextTalkgroups;
              persistFavorites();
              close();
              draw();
              toast('Favorite updated.');
            },
          },
        ],
      });
      loadTalkgroups();
    }

    function draw() {
      drawAccount();
      drawToolbar();
      drawList();
    }

    root.addEventListener('click', async (event) => {
      const auth = event.target.closest('[data-auth]');
      if (auth) {
        openAuth(auth.dataset.auth);
        return;
      }
      if (event.target.closest('[data-export]')) {
        exportFavorites();
        return;
      }
      if (event.target.closest('[data-import]')) {
        await importFavoritesFile();
        return;
      }
      if (event.target.closest('[data-account-resolve]')) {
        openAccountModal();
        return;
      }
      if (event.target.closest('[data-ignore-fav-conflict]')) {
        storage.set('favoritesConflictIgnored', true);
        drawAccount();
        toast('Favorites differences will stay in Settings > Account.');
        return;
      }
      const open = event.target.closest('[data-open-fav]');
      if (open) {
        const favorite = favorites()[Number(open.dataset.openFav)];
        if (favorite) {
          go(listenHash(favorite.systemId, favorite.talkgroups.map((tg) => tg.id)));
        }
        return;
      }
      const rename = event.target.closest('[data-rename]');
      if (rename) {
        editFavorite(Number(rename.dataset.rename));
        return;
      }
      const remove = event.target.closest('[data-del]');
      if (remove) {
        const index = Number(remove.dataset.del);
        const favorite = favorites()[index];
        if (!favorite) return;
        const names = favoriteDisplayName(favorite);
        if (await confirmDialog('Remove favorite?', `Remove “${names}” from your favorites?`, { confirmLabel: 'Remove', danger: true })) {
          removeFavoriteAt(index);
          draw();
        }
        return;
      }
    });

    function onDragStart(event) {
      const handle = event.target.closest('[data-drag]');
      if (!handle) return;
      const row = handle.closest('.fav-row');
      const container = list.querySelector('.list');
      if (!row || !container) return;
      event.preventDefault();
      const startY = event.clientY;
      let dragging = false;
      const onMove = (moveEvent) => {
        if (!dragging && Math.abs(moveEvent.clientY - startY) < 6) return;
        if (!dragging) {
          dragging = true;
          row.classList.add('dragging');
          document.body.classList.add('fav-dragging');
        }
        const target = document
          .elementFromPoint(moveEvent.clientX, moveEvent.clientY)
          ?.closest('.fav-row');
        if (!target || target === row || target.parentElement !== container) {
          return;
        }
        const rect = target.getBoundingClientRect();
        if (moveEvent.clientY < rect.top + rect.height / 2) {
          container.insertBefore(row, target);
        } else {
          container.insertBefore(row, target.nextSibling);
        }
      };
      const onUp = () => {
        window.removeEventListener('pointermove', onMove);
        window.removeEventListener('pointerup', onUp);
        window.removeEventListener('pointercancel', onUp);
        row.classList.remove('dragging');
        document.body.classList.remove('fav-dragging');
        if (!dragging) return;
        const current = favorites();
        const order = [...container.querySelectorAll('.fav-row')].map((item) =>
          Number(item.dataset.favIndex),
        );
        const next = order.map((itemIndex) => current[itemIndex]).filter(Boolean);
        if (next.length !== current.length) return;
        current.length = 0;
        current.push(...next);
        persistFavorites();
        draw();
      };
      window.addEventListener('pointermove', onMove);
      window.addEventListener('pointerup', onUp);
      window.addEventListener('pointercancel', onUp);
    }
    list.addEventListener('pointerdown', onDragStart);

    token.add(() => root.replaceChildren());
    draw();
  }

  // --------------------------------------------------------------- Settings

  function startPageOptions() {
    const options = [
      { value: 'systems', label: 'Systems', description: 'The list of all systems' },
      { value: 'favorites', label: 'Favorites', description: 'Your favorites' },
    ];
    for (const system of allSystems()) {
      options.push({
        value: `system:${system.id}`,
        label: `System: ${system.name}`,
        description: "That system's talkgroups",
      });
    }
    favorites().forEach((favorite, index) => {
      options.push({
        value: `talkgroups:${index}`,
        label: `Talkgroups: ${favoriteDisplayName(favorite)}`,
        description: systemName(favorite.systemId),
      });
    });
    options.push({
      value: 'talkgroups-custom',
      label: 'Talkgroups…',
      description: 'Choose specific talkgroups from a system',
    });
    return options;
  }

  function startPageValue(page) {
    if (page.kind === 'favorites') return 'favorites';
    if (page.kind === 'system') return `system:${page.systemId}`;
    if (page.kind === 'talkgroups') {
      const index = favorites().findIndex(
        (favorite) =>
          favorite.systemId === page.systemId &&
          favoriteKey(favorite) === favoriteKey(page),
      );
      if (index >= 0) return `talkgroups:${index}`;
      return 'current';
    }
    return 'systems';
  }

  function describeStartPage(page) {
    if (page.kind === 'favorites') return 'Favorites';
    if (page.kind === 'system') return page.systemName;
    if (page.kind === 'talkgroups') {
      return `${page.talkgroups.map((tg) => tg.name).join(', ')} (${page.systemName})`;
    }
    return 'Systems';
  }

  /** Opens a system-and-talkgroups picker for the start page. */
  function pickTalkgroupsForStart() {
    const systems = allSystems();
    if (systems.length === 0) {
      toast("Systems haven't loaded yet. Try again shortly.", 'error');
      return Promise.resolve(null);
    }
    const current =
      state.startPage.kind === 'talkgroups' ? state.startPage : null;
    let systemId =
      current?.systemId && systems.some((system) => system.id === current.systemId)
        ? current.systemId
        : systems[0].id;
    let talkgroups = [];
    let selected = new Map();
    let filter = '';
    let loadRequest = 0;
    if (current && current.systemId === systemId) {
      for (const tg of current.talkgroups) selected.set(tg.id, tg.name);
    }

    const body = document.createElement('div');
    body.innerHTML = `
      <label class="field">System
        <select id="pick-system">${systems
          .map(
            (system) =>
              `<option value="${esc(system.id)}">${esc(system.name)}</option>`,
          )
          .join('')}</select>
      </label>
      <div class="field">Talkgroups (<span id="pick-count">0</span> chosen)
        <input type="search" id="pick-filter" class="mt-8" placeholder="Search talkgroups">
        <div class="check-list mt-8" id="pick-list"></div>
      </div>
      <p class="form-error" id="pick-error" role="alert"></p>`;

    const systemSelect = $('#pick-system', body);
    const filterInput = $('#pick-filter', body);
    const list = $('#pick-list', body);
    const count = $('#pick-count', body);
    const error = $('#pick-error', body);
    systemSelect.value = systemId;

    function drawList() {
      const query = filter.trim().toLowerCase();
      const filtered = talkgroups.filter(
        (tg) =>
          !query ||
          String(tg.name || '').toLowerCase().includes(query) ||
          String(tg.description || '').toLowerCase().includes(query),
      );
      list.innerHTML = filtered.length
        ? filtered
            .map((tg) => {
              const id = Number(tg.id);
              return `<label class="check-row">
                <input type="checkbox" data-pick-tg="${id}" ${selected.has(id) ? 'checked' : ''}>
                <span class="check-main">
                  <span class="check-name">${esc(tg.name)}</span>
                  <span class="check-desc">${esc(
                    (tg.description || '').trim() || 'No description',
                  )}</span>
                </span>
              </label>`;
            })
            .join('')
        : '<p class="muted small">No talkgroups match that search.</p>';
      count.textContent = String(selected.size);
    }

    async function loadTalkgroups() {
      const wanted = systemId;
      const seq = ++loadRequest;
      list.innerHTML = '<div class="spinner" role="status" aria-label="Loading talkgroups"></div>';
      try {
        const loaded = await getTalkgroups(wanted);
        if (seq !== loadRequest) return;
        talkgroups = loaded;
      } catch (loadError) {
        if (seq !== loadRequest) return;
        talkgroups = [];
        list.innerHTML = `<p class="form-error">${esc(loadError.message || "Couldn't load talkgroups.")}</p>`;
        return;
      }
      drawList();
    }

    return new Promise((resolve) => {
      let answered = false;
      const finish = (value) => {
        if (answered) return;
        answered = true;
        resolve(value);
      };
      showModal({
        title: 'Start on Talkgroups',
        body,
        wide: true,
        onClose: () => finish(null),
        actions: [
          {
            label: 'Cancel',
            onClick: (close) => {
              finish(null);
              close();
            },
          },
          {
            label: 'Save',
            kind: 'primary',
            onClick: (close) => {
              if (selected.size === 0) {
                error.textContent = 'Choose at least one talkgroup.';
                return;
              }
              finish({
                kind: 'talkgroups',
                systemId,
                systemName: systemName(systemId),
                talkgroups: [...selected.entries()].map(([id, name]) => ({
                  id,
                  name,
                })),
              });
              close();
            },
          },
        ],
      });

      systemSelect.addEventListener('change', () => {
        systemId = systemSelect.value;
        selected = new Map();
        error.textContent = '';
        drawList();
        loadTalkgroups();
      });
      filterInput.addEventListener('input', () => {
        filter = filterInput.value.trim();
        drawList();
      });
      list.addEventListener('change', (event) => {
        const checkbox = event.target.closest('[data-pick-tg]');
        if (!checkbox) return;
        const id = Number(checkbox.dataset.pickTg);
        if (checkbox.checked) {
          const tg = talkgroups.find((item) => Number(item.id) === id);
          selected.set(id, tg ? tg.name : `Talkgroup ${id}`);
        } else {
          selected.delete(id);
        }
        error.textContent = '';
        count.textContent = String(selected.size);
      });
      loadTalkgroups();
    });
  }

  async function viewSettings(root, token) {
    if (!state.systems && !state.systemsError) {
      await ensureSystems();
    }
    if (token.cancelled) return;
    root.innerHTML = `<section class="page">
      <div class="page-head">
        <h1>Settings</h1>
      </div>

      <div class="section">
        <h2>Start Page</h2>
        <div id="start-setting" class="mt-12"></div>
      </div>

      <div class="section">
        <h2>Account</h2>
        <div class="row mt-12" id="settings-account"></div>
      </div>

      <div class="section">
        <h2>Notifications</h2>
        <div id="settings-notifications" class="mt-12">
          <div class="spinner" role="status" aria-label="Loading notifications"></div>
        </div>
      </div>

      <div class="section">
        <h2>Hidden Systems</h2>
        <div class="inline-form mt-12">
          <label class="field">System ID
            <input id="hidden-id" placeholder="e.g. county-fire" autocapitalize="off" spellcheck="false">
          </label>
          <label class="field">Display name (optional)
            <input id="hidden-name" placeholder="Shown instead of the ID">
          </label>
          <button type="button" class="primary" id="add-hidden">Add</button>
        </div>
        <div id="hidden-list" class="settings-list mt-12"></div>
      </div>

      <div class="section">
        <h2>Backup</h2>
        <div class="settings-list mt-8">
          <div class="settings-item">
            <div class="settings-main"><strong>Export Favorites</strong><p>Save your favorites, in order, to a file.</p></div>
            <div class="settings-actions"><button type="button" id="settings-export-fav">Export</button></div>
          </div>
          <div class="settings-item">
            <div class="settings-main"><strong>Import Favorites</strong><p>Load favorites from a file.</p></div>
            <div class="settings-actions"><button type="button" id="settings-import-fav">Import</button></div>
          </div>
          <div class="settings-item">
            <div class="settings-main"><strong>Export Settings</strong><p>Save hidden systems and your start page.</p></div>
            <div class="settings-actions"><button type="button" id="settings-export">Export</button></div>
          </div>
          <div class="settings-item">
            <div class="settings-main"><strong>Import Settings</strong><p>Load hidden systems and your start page from a file.</p></div>
            <div class="settings-actions"><button type="button" id="settings-import">Import</button></div>
          </div>
        </div>
      </div>
    </section>`;

    const startSetting = $('#start-setting', root);
    const hiddenList = $('#hidden-list', root);
    const account = $('#settings-account', root);
    const notifications = $('#settings-notifications', root);

    function drawStartSetting() {
      const options = startPageOptions();
      const value = startPageValue(state.startPage);
      if (value === 'current') {
        options.push({
          value: 'current',
          label: `Talkgroups: ${state.startPage.talkgroups.map((tg) => tg.name).join(', ')}`,
          description: 'Current choice',
        });
      } else if (value !== 'systems' && !options.some((option) => option.value === value)) {
        options.push({
          value,
          label: describeStartPage(state.startPage),
          description: 'Current choice',
        });
      }
      startSetting.innerHTML = `<label class="field">Open on
        <select id="start-page-select">${options
          .map(
            (option) =>
              `<option value="${esc(option.value)}">${esc(option.label)}</option>`,
          )
          .join('')}</select>
      </label>
      <p class="muted small mt-8">${esc(describeStartPage(state.startPage))}</p>`;
      const select = $('#start-page-select', startSetting);
      select.value = value;
      select.addEventListener('change', async () => {
        const chosen = select.value;
        if (chosen === 'current') return;
        if (chosen === 'talkgroups-custom') {
          const picked = await pickTalkgroupsForStart();
          if (!picked) {
            drawStartSetting();
            return;
          }
          state.startPage = picked;
          storage.set('startPage', picked);
          drawStartSetting();
          toast(`The web app will open on ${describeStartPage(picked)}.`);
          return;
        }
        let page = { kind: 'systems' };
        if (chosen === 'favorites') {
          page = { kind: 'favorites' };
        } else if (chosen.startsWith('system:')) {
          const id = chosen.slice('system:'.length);
          page = { kind: 'system', systemId: id, systemName: systemName(id) };
        } else if (chosen.startsWith('talkgroups:')) {
          const favorite = favorites()[Number(chosen.slice('talkgroups:'.length))];
          if (favorite) {
            page = {
              kind: 'talkgroups',
              systemId: favorite.systemId,
              systemName: systemName(favorite.systemId),
              talkgroups: favorite.talkgroups.map((tg) => ({
                id: tg.id,
                name: tg.name,
              })),
            };
          }
        }
        state.startPage = page;
        storage.set('startPage', page);
        drawStartSetting();
        toast(`The web app will open on ${describeStartPage(page)}.`);
      });
    }

    function drawHidden() {
      if (state.hiddenSystems.length === 0) {
        hiddenList.innerHTML = '<p class="muted small">No hidden systems added.</p>';
        return;
      }
      hiddenList.innerHTML = state.hiddenSystems
        .map(
          (system, index) => `<div class="settings-item">
            <div class="settings-main">
              <strong>${esc(system.name || system.id)}</strong>
              <p>ID: ${esc(system.id)}</p>
            </div>
            <div class="settings-actions">
              <button type="button" data-edit-hidden="${index}">Edit</button>
              <button type="button" class="danger" data-remove-hidden="${index}">Remove</button>
            </div>
          </div>`,
        )
        .join('');
    }

    function saveHidden() {
      storage.set('hiddenSystems', state.hiddenSystems);
      drawHidden();
      drawStartSetting();
    }

    function drawAccount() {
      if (state.user) {
        account.innerHTML = `<div class="stack">
          <span class="small">Signed in as <strong>@${esc(state.user.username)}</strong>.</span>
          ${
            favoritesDiffer()
              ? '<span class="small">Browser and account favorites are different. Open Account to copy favorites.</span>'
              : ''
          }
          <div><button type="button" data-account-open>Account</button></div>
        </div>`;
      } else {
        account.innerHTML = `<button type="button" class="primary" data-auth="login">Sign in</button>
          <button type="button" data-auth="register">Create account</button>`;
      }
    }

    async function addHidden() {
      const idInput = $('#hidden-id', root);
      const nameInput = $('#hidden-name', root);
      const id = idInput.value.trim();
      const name = nameInput.value.trim();
      if (!SYSTEM_ID.test(id)) {
        toast('System IDs only use letters, numbers, dots, dashes and underscores.', 'error');
        return;
      }
      if (
        state.hiddenSystems.some((system) => system.id === id) ||
        allSystems().some((system) => String(system.id) === id && !system.hidden)
      ) {
        toast(`"${id}" is already on the Systems page.`, 'error');
        return;
      }
      let warning = null;
      try {
        const list = await getTalkgroups(id);
        if (list.length === 0) {
          warning = `Clearcut has no talkgroups for "${id}". Check the ID for typos.`;
        }
      } catch {
        warning = `Couldn't reach Clearcut to check "${id}".`;
      }
      if (warning) {
        const proceed = await confirmDialog('Add this system?', warning, {
          confirmLabel: 'Add Anyway',
        });
        if (!proceed) return;
      }
      state.hiddenSystems.push({ id, name });
      saveHidden();
      idInput.value = '';
      nameInput.value = '';
      toast(`Added ${id} to the Systems page.`);
    }

    function editHidden(index) {
      const system = state.hiddenSystems[index];
      if (!system) return;
      const body = document.createElement('div');
      body.innerHTML = `<label class="field">System ID
          <input id="edit-hidden-id" value="${esc(system.id)}" autocapitalize="off" spellcheck="false">
        </label>
        <label class="field">Display name
          <input id="edit-hidden-name" value="${esc(system.name)}" placeholder="Optional, shown instead of the ID">
        </label>
        <p class="form-error" id="edit-hidden-error" role="alert"></p>`;
      const idInput = $('#edit-hidden-id', body);
      const nameInput = $('#edit-hidden-name', body);
      const error = $('#edit-hidden-error', body);
      showModal({
        title: 'Edit Hidden System',
        body,
        actions: [
          { label: 'Cancel', onClick: (close) => close() },
          {
            label: 'Save',
            kind: 'primary',
            onClick: async (close) => {
              const id = idInput.value.trim();
              const name = nameInput.value.trim();
              if (!SYSTEM_ID.test(id)) {
                error.textContent =
                  'System IDs only use letters, numbers, dots, dashes and underscores.';
                return;
              }
              const clash =
                state.hiddenSystems.some(
                  (item, itemIndex) => itemIndex !== index && item.id === id,
                ) ||
                allSystems().some(
                  (item) => String(item.id) === id && !item.hidden,
                );
              if (clash) {
                error.textContent = `"${id}" is already on the Systems page.`;
                return;
              }
              if (id !== system.id) {
                let warning = null;
                try {
                  const list = await getTalkgroups(id);
                  if (list.length === 0) {
                    warning = `Clearcut has no talkgroups for "${id}". Check the ID for typos.`;
                  }
                } catch {
                  warning = `Couldn't reach Clearcut to check "${id}".`;
                }
                if (warning) {
                  const proceed = await confirmDialog('Use this system?', warning, {
                    confirmLabel: 'Use Anyway',
                  });
                  if (!proceed) return;
                }
              }
              state.hiddenSystems[index] = { id, name };
              saveHidden();
              close();
            },
          },
        ],
      });
    }

    drawStartSetting();
    drawHidden();
    drawAccount();
    drawNotifications(notifications, token);

    root.addEventListener('click', async (event) => {
      if (event.target.closest('#add-hidden')) {
        await addHidden();
        return;
      }
      const edit = event.target.closest('[data-edit-hidden]');
      if (edit) {
        editHidden(Number(edit.dataset.editHidden));
        return;
      }
      const remove = event.target.closest('[data-remove-hidden]');
      if (remove) {
        const index = Number(remove.dataset.removeHidden);
        const system = state.hiddenSystems[index];
        if (!system) return;
        if (
          await confirmDialog(
            `Remove ${system.name || system.id}?`,
            'It will no longer appear on the Systems page. Favorites from it keep working.',
            { confirmLabel: 'Remove', danger: true },
          )
        ) {
          state.hiddenSystems.splice(index, 1);
          saveHidden();
        }
        return;
      }
      if (event.target.closest('#settings-export-fav')) {
        exportFavorites();
        return;
      }
      if (event.target.closest('#settings-import-fav')) {
        await importFavoritesFile();
        return;
      }
      if (event.target.closest('#settings-export')) {
        exportSettings();
        return;
      }
      if (event.target.closest('#settings-import')) {
        await importSettingsFile();
        return;
      }
      const auth = event.target.closest('[data-auth]');
      if (auth) {
        openAuth(auth.dataset.auth);
        return;
      }
      if (event.target.closest('[data-account-open]')) openAccountModal();
    });

    token.add(() => root.replaceChildren());
  }

  // ----------------------------------------------------------- Notifications

  function formatWhen(value) {
    const date = new Date(value);
    return Number.isNaN(date.getTime()) ? '' : date.toLocaleString();
  }

  function ruleModeText(rule) {
    if (rule.mode === 'all') return 'Every call';
    if (rule.mode === 'transcripts') return 'Every transcript';
    return `${rule.keywordRegex ? 'Regex' : 'Keywords'}: ${rule.keywords.join(', ')}`;
  }

  function ruleSummary(rule) {
    const count = rule.talkgroups.length;
    const from = rule.sources?.length
      ? ` · From ${rule.sources.map(ruleSourceLabel).join(', ')}`
      : '';
    return `${ruleModeText(rule)} · ${systemName(rule.systemId)} · ${count} ${
      count === 1 ? 'talkgroup' : 'talkgroups'
    }${from}`;
  }

  function newRuleId() {
    return crypto.randomUUID
      ? crypto.randomUUID()
      : `r${Date.now()}${Math.random().toString(36).slice(2)}`;
  }

  async function drawNotifications(container, token) {
    if (!state.user) {
      container.innerHTML = `<p class="muted small">Sign in to set up
        notifications and keep alert rules across your devices. Only one device
        receives notifications at a time. Notifications work in Chrome,
        Chromium, Firefox, Edge, and Safari. On iPhone and iPad, add Clearcut to
        the Home Screen first.</p>`;
      container.onclick = null;
      container.onchange = null;
      return;
    }

    container.innerHTML =
      '<div class="spinner" role="status" aria-label="Loading notifications"></div>';
    try {
      await loadNotifications();
    } catch (error) {
      if (token.cancelled) return;
      if (error.status === 401) {
        state.user = null;
        state.notifications = null;
        render();
        return;
      }
      container.innerHTML = `<div class="empty"><p>${esc(
        error.message || "Couldn't load notifications.",
      )}</p><button type="button" id="notifications-retry">Try Again</button></div>`;
      container.onclick = (event) => {
        if (event.target.closest('#notifications-retry')) {
          drawNotifications(container, token);
        }
      };
      container.onchange = null;
      return;
    }
    if (token.cancelled) return;

    const support = pushSupport();
    const subscriptions = state.notifications.subscriptions || [];
    const active = subscriptions.find((item) => item.active);
    const local = subscriptions.find(
      (item) => item.id === state.pushSubscriptionId,
    );
    const localActive = Boolean(active && local && active.id === local.id);
    const permission =
      'Notification' in window ? Notification.permission : 'default';

    let statusTitle = 'Notifications are off on this device.';
    let statusText = active
      ? `${active.label} is receiving notifications.`
      : 'No device is receiving notifications.';
    const statusButtons = [];
    if (!support.ok) {
      statusTitle = 'Notifications are not available here.';
      statusText = support.message;
    } else if (permission === 'denied') {
      statusTitle = 'Notifications are blocked.';
      statusText =
        'Allow notifications for this site in your browser settings, then reload.';
    } else if (localActive && permission === 'granted') {
      statusTitle = 'This device is receiving notifications.';
      statusText = 'Rules are shared by your account. Only this device receives alerts.';
      statusButtons.push(
        '<button type="button" class="primary" data-test-push>Send Test</button>',
        '<button type="button" data-disable-push>Stop on this Device</button>',
      );
    } else {
      statusButtons.push(
        '<button type="button" class="primary" data-enable-push>Start on this Device</button>',
      );
    }

    const deviceRows = subscriptions
      .map((subscription) => {
        const isLocal = subscription.id === state.pushSubscriptionId;
        const last = subscription.lastPushAt
          ? formatWhen(subscription.lastPushAt)
          : '';
        return `<div class="settings-item">
          <div class="settings-main">
            <strong>${esc(subscription.label)}${
              isLocal ? ' <span class="badge">This browser</span>' : ''
            }${
              subscription.active
                ? ' <span class="badge accent">Receiving</span>'
                : ''
            }</strong>
            <p>${last ? `Last push ${esc(last)}` : 'No pushes yet'}</p>
          </div>
          ${
            isLocal
              ? ''
              : `<div class="settings-actions"><button type="button" class="danger" data-remove-push="${esc(
                  subscription.id,
                )}">Remove</button></div>`
          }
        </div>`;
      })
      .join('');

    const rules = state.notifications.rules || [];
    const ruleRows = rules
      .map(
        (rule) => `<div class="settings-item">
          <label class="toggle" title="Enable this rule">
            <input type="checkbox" data-rule-toggle="${esc(rule.id)}" ${
              rule.enabled ? 'checked' : ''
            }>
          </label>
          <div class="settings-main">
            <strong>${esc(rule.name)}</strong>
            <p>${esc(ruleSummary(rule))}</p>
          </div>
          <div class="settings-actions">
            <button type="button" data-edit-rule="${esc(rule.id)}">Edit</button>
          </div>
        </div>`,
      )
      .join('');

    container.innerHTML = `<div class="stack">
      <h3>This Device</h3>
      <p><strong>${esc(statusTitle)}</strong></p>
      <p class="muted small">${esc(statusText)}</p>
      <div class="buttons">${statusButtons.join('')}</div>
      ${
        support.ok && !localActive
          ? '<p class="muted small mt-8">Starting here turns notifications off on the device that is currently receiving them.</p>'
          : ''
      }
    </div>

    <div class="mt-12">
      <h3>Notification Devices</h3>
      <div class="settings-list mt-8">${
        deviceRows || '<p class="muted small">No devices yet.</p>'
      }</div>
    </div>

    <div class="mt-12">
      <h3>Alert Rules</h3>
      <p class="muted small">Choose which named systems and talkgroups alert
        you. Rules apply wherever notifications are active.</p>
      <div class="settings-list mt-8">${
        ruleRows ||
        '<p class="muted small">No rules yet. Add one to choose which calls notify you.</p>'
      }</div>
      <div class="buttons">
        <button type="button" data-add-rule>Add Rule</button>
        <button type="button" data-import-rules>Import Mobile Rules</button>
      </div>
    </div>`;

    container.onclick = async (event) => {
      const button = event.target.closest('button');
      if (!button) return;
      if (button.closest('[data-enable-push]')) {
        button.disabled = true;
        try {
          await enableNotifications(state.notifications);
          toast('Notifications are on for this device.');
          await drawNotifications(container, token);
        } catch (error) {
          toast(error.message || "Couldn't enable notifications.", 'error');
          button.disabled = false;
        }
        return;
      }
      if (button.closest('[data-disable-push]')) {
        if (
          !(await confirmDialog(
            'Stop notifications?',
            'This device will no longer receive notifications. Your rules stay saved.',
            { confirmLabel: 'Stop', danger: true },
          ))
        ) {
          return;
        }
        try {
          await disableNotifications();
          await loadNotifications();
          toast('Notifications are off on this device.');
          await drawNotifications(container, token);
        } catch (error) {
          toast(error.message || "Couldn't stop notifications.", 'error');
        }
        return;
      }
      if (button.closest('[data-test-push]')) {
        button.disabled = true;
        try {
          const data = await api('/api/notifications/test', { method: 'POST' });
          state.notifications = data;
          toast('Test sent. It should arrive shortly.');
          await drawNotifications(container, token);
        } catch (error) {
          toast(error.message || "Couldn't send a test.", 'error');
        } finally {
          button.disabled = false;
        }
        return;
      }
      if (button.closest('[data-add-rule]')) {
        await openRuleEditor();
        return;
      }
      if (button.closest('[data-import-rules]')) {
        await importMobileAlertRules();
        return;
      }
      const edit = button.closest('[data-edit-rule]');
      if (edit) {
        const rule = state.notifications.rules.find(
          (item) => item.id === edit.dataset.editRule,
        );
        if (rule) await openRuleEditor(rule);
        return;
      }
      const remove = button.closest('[data-remove-push]');
      if (remove) {
        const subscription = state.notifications.subscriptions.find(
          (item) => item.id === remove.dataset.removePush,
        );
        if (!subscription) return;
        if (
          !(await confirmDialog(
            `Remove ${subscription.label}?`,
            'This browser will stop receiving notifications. Other devices are not affected.',
            { confirmLabel: 'Remove', danger: true },
          ))
        ) {
          return;
        }
        try {
          const data = await api(
            `/api/notifications/subscriptions/${encodeURIComponent(subscription.id)}`,
            { method: 'DELETE' },
          );
          state.notifications = data;
          toast('Notification device removed.');
          await drawNotifications(container, token);
        } catch (error) {
          toast(error.message || "Couldn't remove that device.", 'error');
        }
      }
    };

    container.onchange = async (event) => {
      const toggle = event.target.closest('[data-rule-toggle]');
      if (!toggle) return;
      const rule = state.notifications.rules.find(
        (item) => item.id === toggle.dataset.ruleToggle,
      );
      if (!rule) return;
      const previous = rule.enabled;
      rule.enabled = toggle.checked;
      try {
        const data = await api('/api/notifications/rules', {
          method: 'PUT',
          body: { rules: state.notifications.rules },
        });
        state.notifications = data;
      } catch (error) {
        rule.enabled = previous;
        toggle.checked = previous;
        toast(error.message || "Couldn't save that rule.", 'error');
      }
    };
  }

  async function openRuleEditor(rule = null) {
    const systems = allSystems().slice();
    if (rule && !systems.some((system) => system.id === rule.systemId)) {
      systems.push({ id: rule.systemId, name: systemName(rule.systemId) });
    }
    let systemId = rule?.systemId || systems[0]?.id || '';
    let mode = rule?.mode || 'keywords';
    let keywordRegex = rule?.keywordRegex === true;
    let aliasTable = {};
    let selected = new Map(
      (rule?.talkgroups || []).map((talkgroup) => [
        talkgroup.id,
        { id: talkgroup.id, name: talkgroup.name },
      ]),
    );
    let talkgroups = [];
    let filter = '';
    let favoriteIndex = '';

    const body = document.createElement('div');
    body.innerHTML = `<label class="field">Rule name
        <input id="rule-name" maxlength="100" value="${esc(rule?.name || '')}" placeholder="Optional, defaults to talkgroup names">
      </label>
      <label class="field">Notify me about
        <select id="rule-mode">
          <option value="keywords">Keywords</option>
          <option value="transcripts">Transcripts</option>
          <option value="all">Every call</option>
        </select>
      </label>
      <p class="muted small" id="rule-mode-note"></p>
      <div id="rule-keywords-field">
        <label class="field">Keywords
          <textarea id="rule-keywords" rows="2" placeholder="fire, shots fired, mva">${esc(rule?.keywords ? rule.keywords.join(rule.keywordRegex ? '\n' : ', ') : '')}</textarea>
        </label>
        <label class="toggle"><input type="checkbox" id="rule-keyword-regex" ${keywordRegex ? 'checked' : ''}> Use regular expressions</label>
        <p class="muted small" id="rule-keyword-note"></p>
      </div>
      <label class="field">System
        <select id="rule-system">${systems
          .map(
            (system) =>
              `<option value="${esc(system.id)}">${esc(system.name)}</option>`,
          )
          .join('')}</select>
      </label>
      <label class="field">From radios (optional)
        <input id="rule-sources" list="rule-alias-list" value="${esc(ruleSourceInput(rule))}" placeholder="AMR17, 2271217" autocomplete="off">
        <datalist id="rule-alias-list"></datalist>
      </label>
      <p class="muted small">IDs or aliases, separated by commas. Leave blank for any radio.</p>
      <label class="field">Choose from favorites
        <select id="rule-favorite"><option value="">Choose a favorite</option></select>
      </label>
      <div class="row mt-12">
        <strong class="grow">Talkgroups (<span id="rule-tg-count">0</span> chosen)</strong>
        <button type="button" class="ghost small" id="rule-clear-tgs">Clear</button>
      </div>
      <label class="field mt-8">Search talkgroups
        <input type="search" id="rule-tg-filter" placeholder="Search talkgroups">
      </label>
      <div class="check-list mt-8" id="rule-tg-list"></div>
      <p class="form-error" id="rule-error" role="alert"></p>`;

    const name = $('#rule-name', body);
    const modeSelect = $('#rule-mode', body);
    const modeNote = $('#rule-mode-note', body);
    const keywordsField = $('#rule-keywords-field', body);
    const keywords = $('#rule-keywords', body);
    const keywordRegexInput = $('#rule-keyword-regex', body);
    const keywordNote = $('#rule-keyword-note', body);
    const systemSelect = $('#rule-system', body);
    const sourceInput = $('#rule-sources', body);
    const aliasList = $('#rule-alias-list', body);
    const favoriteSelect = $('#rule-favorite', body);
    const count = $('#rule-tg-count', body);
    const clear = $('#rule-clear-tgs', body);
    const filterInput = $('#rule-tg-filter', body);
    const list = $('#rule-tg-list', body);
    const error = $('#rule-error', body);

    systemSelect.value = systemId;
    modeSelect.value = mode;

    const accountFavorites = state.user ? state.favoritesAccount : [];
    favoriteSelect.innerHTML = '<option value="">Choose a favorite</option>' +
      accountFavorites
        .map(
          (favorite, index) =>
            `<option value="${index}">${esc(
              systemName(favorite.systemId),
            )}: ${esc(favoriteDisplayName(favorite))}</option>`,
        )
        .join('');
    if (accountFavorites.length === 0) {
      favoriteSelect.disabled = true;
      favoriteSelect.innerHTML =
        '<option value="">No favorites saved</option>';
    }

    function drawMode() {
      const keywordMode = mode === 'keywords';
      keywordsField.style.display = keywordMode ? '' : 'none';
      keywordRegexInput.disabled = !keywordMode;
      keywordNote.textContent = keywordRegex
        ? 'One regular expression per line. Matches anywhere; ignores case.'
        : 'Separate with commas. Matches whole words; end one with * to match word starts, like fire*.';
      modeNote.textContent =
        mode === 'keywords'
          ? 'Transcripts that contain one of your keywords.'
          : mode === 'transcripts'
            ? "Every call once it's transcribed."
            : 'Every call as it comes in, updated with its transcript if it gets one.';
      const notTranscribed = talkgroups.filter(
        (tg) => selected.has(tg.id) && tg.transcribe !== true,
      ).length;
      if (mode !== 'all' && notTranscribed > 0) {
        error.textContent =
          notTranscribed === 1
            ? '1 chosen talkgroup is not transcribed, so it will never match. Use Every call for it.'
            : `${notTranscribed} chosen talkgroups are not transcribed, so they will never match. Use Every call for them.`;
      } else if (error.dataset.validation !== '1') {
        error.textContent = '';
      }
    }

    function drawTalkgroups() {
      const query = filter.trim().toLowerCase();
      const shown = talkgroups.filter(
        (tg) =>
          !query ||
          `${tg.name} ${tg.description || ''} ${tg.id}`
            .toLowerCase()
            .includes(query),
      );
      list.innerHTML = shown.length
        ? shown
            .map((tg) => {
              const id = Number(tg.id);
              return `<label class="check-row">
                <input type="checkbox" data-rule-tg="${id}" ${
                  selected.has(id) ? 'checked' : ''
                }>
                <span class="check-main">
                  <span class="check-name">${esc(tg.name)}${
                    tg.transcribe === true
                      ? ' <span class="badge accent">Transcribed</span>'
                      : ''
                  }</span>
                  <span class="check-desc">${esc(
                    (tg.description || '').trim() || 'No description',
                  )}</span>
                </span>
              </label>`;
            })
            .join('')
        : '<p class="muted small">No talkgroups match that search.</p>';
      count.textContent = String(selected.size);
      drawMode();
    }

    async function loadAliases() {
      aliasTable = {};
      aliasList.innerHTML = '';
      if (!systemId) return;
      try {
        aliasTable = await getAliases(systemId, true);
      } catch {
        aliasTable = {};
      }
      if (!sourceInput.isConnected) return;
      aliasList.innerHTML = Object.entries(aliasTable)
        .map(
          ([id, alias]) =>
            `<option value="${esc(alias)}">ID ${esc(id)}</option>`,
        )
        .join('');
    }

    async function loadTalkgroups() {
      if (!systemId) {
        talkgroups = [];
        drawTalkgroups();
        return;
      }
      list.innerHTML =
        '<div class="spinner" role="status" aria-label="Loading talkgroups"></div>';
      try {
        talkgroups = await getTalkgroups(systemId);
      } catch (loadError) {
        talkgroups = [];
        list.innerHTML = `<p class="form-error">${esc(
          loadError.message || "Couldn't load talkgroups.",
        )}</p>`;
        return;
      }
      if (!list.isConnected) return;
      drawTalkgroups();
    }

    modeSelect.addEventListener('change', () => {
      mode = modeSelect.value;
      error.dataset.validation = '';
      drawMode();
    });
    keywordRegexInput.addEventListener('change', () => {
      const next = keywordRegexInput.checked;
      const current = keywords.value;
      if (next && !keywordRegex) {
        keywords.value = current
          .split(',')
          .map((value) => value.trim())
          .filter(Boolean)
          .join('\n');
      } else if (!next && keywordRegex) {
        keywords.value = current
          .split('\n')
          .map((value) => value.trim())
          .filter(Boolean)
          .join(', ');
      }
      keywordRegex = next;
      error.dataset.validation = '';
      drawMode();
    });
    systemSelect.addEventListener('change', () => {
      systemId = systemSelect.value;
      selected = new Map();
      favoriteSelect.value = '';
      sourceInput.value = '';
      error.dataset.validation = '';
      drawTalkgroups();
      loadTalkgroups();
      loadAliases();
    });
    favoriteSelect.addEventListener('change', () => {
      favoriteIndex = favoriteSelect.value;
      const favorite = accountFavorites[Number(favoriteIndex)];
      if (!favorite) return;
      const changed = favorite.systemId !== systemId;
      systemId = favorite.systemId;
      systemSelect.value = systemId;
      selected = new Map(
        favorite.talkgroups.map((tg) => [
          tg.id,
          { id: tg.id, name: tg.name },
        ]),
      );
      favoriteSelect.value = favoriteIndex;
      error.dataset.validation = '';
      if (changed) {
        talkgroups = [];
        sourceInput.value = '';
        drawTalkgroups();
        loadTalkgroups();
        loadAliases();
      } else {
        drawTalkgroups();
      }
    });
    filterInput.addEventListener('input', () => {
      filter = filterInput.value;
      drawTalkgroups();
    });
    clear.addEventListener('click', () => {
      selected.clear();
      error.dataset.validation = '';
      drawTalkgroups();
    });
    list.addEventListener('change', (event) => {
      const checkbox = event.target.closest('[data-rule-tg]');
      if (!checkbox) return;
      const id = Number(checkbox.dataset.ruleTg);
      if (checkbox.checked) {
        const tg = talkgroups.find((item) => Number(item.id) === id);
        selected.set(id, { id, name: tg ? tg.name : `Talkgroup ${id}` });
      } else {
        selected.delete(id);
      }
      error.dataset.validation = '';
      drawTalkgroups();
    });

    drawMode();
    if (systemId) {
      loadTalkgroups();
      loadAliases();
    }

    return new Promise((resolve) => {
      let answered = false;
      const finish = (value) => {
        if (answered) return;
        answered = true;
        resolve(value);
      };
      showModal({
        title: rule ? 'Edit Rule' : 'New Rule',
        body,
        wide: true,
        onClose: () => finish(null),
        actions: [
          {
            label: 'Cancel',
            onClick: (close) => {
              finish(null);
              close();
            },
          },
          ...(rule
            ? [
                {
                  label: 'Delete',
                  kind: 'danger',
                  onClick: async (close) => {
                    if (
                      !(await confirmDialog(
                        `Delete ${rule.name}?`,
                        'This rule will stop matching calls.',
                        { confirmLabel: 'Delete', danger: true },
                      ))
                    ) {
                      return;
                    }
                    const next = state.notifications.rules.filter(
                      (item) => item.id !== rule.id,
                    );
                    try {
                      const data = await api('/api/notifications/rules', {
                        method: 'PUT',
                        body: { rules: next },
                      });
                      state.notifications = data;
                      finish(true);
                      close();
                      toast('Rule deleted.');
                      render();
                    } catch (deleteError) {
                      error.dataset.validation = '1';
                      error.textContent =
                        deleteError.message || "Couldn't delete that rule.";
                    }
                  },
                },
              ]
            : []),
          {
            label: 'Save',
            kind: 'primary',
            onClick: async (close) => {
              let chosenKeywords;
              let chosenSources;
              try {
                if (keywordRegex) {
                  const seen = new Set();
                  chosenKeywords = keywords.value
                    .split('\n')
                    .map((value) => value.trim())
                    .filter(Boolean)
                    .filter((value) => {
                      const key = value.toLowerCase();
                      if (seen.has(key)) return false;
                      seen.add(key);
                      return true;
                    });
                  for (const pattern of chosenKeywords) {
                    new RegExp(pattern, 'iu');
                  }
                } else {
                  chosenKeywords = keywords.value
                    .split(',')
                    .map((value) => value.trim())
                    .filter((value) => value.replaceAll('*', '').trim());
                }
              } catch {
                error.dataset.validation = '1';
                error.textContent = 'Invalid regular expression.';
                return;
              }
              try {
                chosenSources = parseRuleSources(
                  sourceInput.value,
                  aliasTable,
                );
              } catch (sourceError) {
                error.dataset.validation = '1';
                error.textContent = sourceError.message;
                return;
              }
              const chosenName =
                name.value.trim() ||
                [...selected.values()]
                  .map((talkgroup) => talkgroup.name)
                  .join(', ')
                  .slice(0, 100);
              if (!systemId) {
                error.dataset.validation = '1';
                error.textContent = 'Choose a system.';
                return;
              }
              if (selected.size === 0) {
                error.dataset.validation = '1';
                error.textContent = 'Choose at least one talkgroup.';
                return;
              }
              if (mode === 'keywords' && chosenKeywords.length === 0) {
                error.dataset.validation = '1';
                error.textContent = 'Enter at least one keyword.';
                return;
              }
              const nextRule = {
                id: rule?.id || newRuleId(),
                name: chosenName.slice(0, 100),
                enabled: rule?.enabled ?? true,
                systemId,
                talkgroups: [...selected.values()],
                mode,
                keywords: mode === 'keywords' ? chosenKeywords : [],
                keywordRegex: mode === 'keywords' ? keywordRegex : false,
                sources: chosenSources,
              };
              const next = [...(state.notifications.rules || [])];
              const index = next.findIndex((item) => item.id === nextRule.id);
              if (index >= 0) next[index] = nextRule;
              else next.push(nextRule);
              try {
                const data = await api('/api/notifications/rules', {
                  method: 'PUT',
                  body: { rules: next },
                });
                state.notifications = data;
                finish(true);
                close();
                toast(rule ? 'Rule saved.' : 'Rule added.');
                render();
              } catch (saveError) {
                error.dataset.validation = '1';
                error.textContent =
                  saveError.message || "Couldn't save that rule.";
              }
            },
          },
        ],
      });
    });
  }

  // ------------------------------------------------------------------- Info

  function viewInfo(root) {
    root.innerHTML = `<section class="page">
      <div class="page-head">
        <h1>Clearcut Web Companion</h1>
      </div>
      <div class="section stack">
        <p>Listen to live calls, search transcripts, review historical calls,
          keep favorites, and get web push notifications.</p>
        <p class="muted small">Favorites and notification rules are saved to
          your account when logged in. Favorites also work in this browser
          when logged out, with import and export. On iPhone and iPad,
          notifications require adding Clearcut to the Home Screen.</p>
      </div>
      <div class="section stack">
        <h2>Links</h2>
        <div class="info-links">
          <a class="button" href="https://play.google.com/store/apps/details?id=com.aidanlemay.clearcut_mobile" target="_blank" rel="noreferrer">Clearcut Mobile app</a>
          <a class="button" href="https://github.com/aidan-lemay/ClearCut_Mobile" target="_blank" rel="noreferrer">Project on GitHub</a>
          <a class="button" href="https://aidanlemay.com" target="_blank" rel="noreferrer">Aidan LeMay's website</a>
          <a class="button" href="mailto:clearcutfeedback@aidanlemay.com?subject=Clearcut%20Web%20Companion%20Feedback">Email feedback</a>
          <a class="button" href="https://github.com/aidan-lemay/ClearCut_Mobile/blob/main/PRIVACY.md" target="_blank" rel="noreferrer">Privacy policy</a>
        </div>
      </div>
      <div class="section stack">
        <h2>Credits</h2>
        <p class="muted small">Created by Aidan LeMay. Live audio and call data
          come from <a href="https://clearcutradio.app" target="_blank" rel="noreferrer">clearcutradio.app</a>.</p>
      </div>
    </section>`;
  }

  // ----------------------------------------------------------------- Search

  async function viewSearch(root, token) {
    if (!state.systems && !state.systemsError) {
      await ensureSystems();
    }
    if (token.cancelled) return;
    const systems = allSystems();

    let systemId = systems[0]?.id || '';
    let talkgroups = [];
    let selected = new Set();
    let selectedNames = new Map();
    let keyword = '';
    let start = '';
    let end = '';
    let results = [];
    let busy = false;
    let loadingMore = false;
    let reached = false;
    let rangeStart = null;
    let nextBefore = null;
    let activeSystemId = null;
    let activeTalkgroups = '';
    let activeAliases = {};
    let activeKeyword = '';
    let progress = '';
    let error = '';
    let sortOrder = 'newest';
    let tgFilter = '';
    let request = 0;
    const transcribing = new Set();
    const savedSearch = searchReturn;
    searchReturn = null;
    let restoreScrollY = 0;
    if (savedSearch) {
      systemId = savedSearch.systemId || systemId;
      selected = new Set(savedSearch.selected || []);
      selectedNames = new Map(savedSearch.selectedNames || []);
      keyword = savedSearch.keyword || '';
      start = savedSearch.start || '';
      end = savedSearch.end || '';
      results = (savedSearch.results || []).slice();
      reached = Boolean(savedSearch.reached);
      rangeStart = savedSearch.rangeStart ?? null;
      nextBefore = savedSearch.nextBefore ?? null;
      activeSystemId = savedSearch.activeSystemId ?? null;
      activeTalkgroups = savedSearch.activeTalkgroups || '';
      activeAliases = { ...(savedSearch.activeAliases || {}) };
      activeKeyword = savedSearch.activeKeyword || '';
      progress = savedSearch.progress || '';
      error = savedSearch.error || '';
      sortOrder = savedSearch.sortOrder || 'newest';
      tgFilter = savedSearch.tgFilter || '';
      restoreScrollY = savedSearch.scrollY || 0;
    }

    root.innerHTML = `<section class="page">
      <div class="page-head">
        <h1>Advanced Search</h1>
      </div>
      <div class="section">
        <div class="search-grid">
          <label class="field wide">System
            <select id="search-system">${systems
              .map(
                (system) =>
                  `<option value="${esc(system.id)}">${esc(system.name)}</option>`,
              )
              .join('')}</select>
          </label>
          <div class="wide">
            <label class="field grow">Choose from favorites
              <select id="search-favorite"><option value="">Choose a favorite…</option>${favorites()
                .map(
                  (favorite, index) =>
                    `<option value="${index}">${esc(
                      favoriteDisplayName(favorite),
                    )} — ${esc(systemName(favorite.systemId))}</option>`,
                )
                .join('')}</select>
            </label>
            <p class="small muted" id="fav-note" aria-live="polite"></p>
          </div>
          <div class="wide field">
            <span>Talkgroups (<span id="tg-count">0</span> chosen)</span>
            <div class="row mt-8">
              <div class="search-field grow">
                <input type="search" id="search-tg-filter" placeholder="Search talkgroups" aria-label="Search talkgroups">
              </div>
              <button type="button" class="ghost small" id="clear-tgs">Clear</button>
            </div>
            <div class="check-list mt-8" id="search-tg-list"></div>
          </div>
          <label class="field">Start
            <input type="datetime-local" id="search-start">
          </label>
          <label class="field">End
            <input type="datetime-local" id="search-end">
          </label>
          <label class="field wide">Keyword (optional)
            <input type="search" id="search-keyword" placeholder="Words to find in transcripts">
          </label>
        </div>
        <div class="row mt-12">
          <button type="button" class="primary" id="search-run">Search</button>
          <button type="button" class="ghost" id="clear-times">Clear times</button>
        </div>
      </div>
      <div id="search-status" class="status-line" role="status"></div>
      <div id="search-summary" class="result-head"></div>
      <div id="search-results" class="list"></div>
      <div id="search-footer"></div>
    </section>`;

    const systemSelect = $('#search-system', root);
    const favoriteSelect = $('#search-favorite', root);
    const favoriteNote = $('#fav-note', root);
    const tgList = $('#search-tg-list', root);
    const tgFilterInput = $('#search-tg-filter', root);
    const tgCount = $('#tg-count', root);
    const startInput = $('#search-start', root);
    const endInput = $('#search-end', root);
    const keywordInput = $('#search-keyword', root);
    const status = $('#search-status', root);
    const summary = $('#search-summary', root);
    const resultsEl = $('#search-results', root);
    const footer = $('#search-footer', root);
    const runButton = $('#search-run', root);

    systemSelect.value = systemId;
    startInput.value = start;
    endInput.value = end;
    keywordInput.value = keyword;
    tgFilterInput.value = tgFilter;

    if (!systemId) {
      resultsEl.innerHTML = `<div class="empty"><p>No systems loaded. Add one in Settings.</p></div>`;
      runButton.disabled = true;
    }

    function invalidate() {
      request++;
      results = [];
      reached = false;
      rangeStart = null;
      nextBefore = null;
      activeSystemId = null;
      activeTalkgroups = '';
      activeAliases = {};
      activeKeyword = keyword.trim().toLowerCase();
      progress = '';
      error = '';
      busy = false;
      loadingMore = false;
      draw();
    }

    function resetSelected() {
      selected = new Set();
      selectedNames = new Map();
    }

    function drawTgs() {
      const query = tgFilter.trim().toLowerCase();
      const filtered = talkgroups.filter(
        (tg) =>
          !query ||
          String(tg.name || '').toLowerCase().includes(query) ||
          String(tg.description || '').toLowerCase().includes(query),
      );
      tgList.innerHTML = filtered.length
        ? filtered
            .map((tg) => {
              const id = Number(tg.id);
              return `<label class="check-row">
                <input type="checkbox" data-search-tg="${id}" ${selected.has(id) ? 'checked' : ''}>
                <span class="check-main">
                  <span class="check-name">${esc(tg.name)}</span>
                  <span class="check-desc">${esc(
                    (tg.description || '').trim() || 'No description',
                  )}</span>
                </span>
              </label>`;
            })
            .join('')
        : '<p class="muted small">No talkgroups match that search.</p>';
      tgCount.textContent = String(selected.size);
    }

    async function loadTalkgroups() {
      if (!systemId) {
        talkgroups = [];
        drawTgs();
        return;
      }
      tgList.innerHTML = '<div class="spinner" role="status" aria-label="Loading talkgroups"></div>';
      try {
        talkgroups = await getTalkgroups(systemId);
      } catch (loadError) {
        talkgroups = [];
        tgList.innerHTML = `<p class="form-error">${esc(loadError.message || "Couldn't load talkgroups.")}</p>`;
        return;
      }
      if (token.cancelled) return;
      drawTgs();
    }

    function visibleResults() {
      const matches = activeKeyword
        ? results.filter((call) =>
            transcriptOf(call).toLowerCase().includes(activeKeyword),
          )
        : results.slice();
      const time = (call) => call.startTime || 0;
      matches.sort((a, b) => {
        const byTime =
          sortOrder === 'newest'
            ? time(b) - time(a)
            : time(a) - time(b);
        if (byTime !== 0) return byTime;
        return sortOrder === 'newest'
          ? String(b.id).localeCompare(String(a.id))
          : String(a.id).localeCompare(String(b.id));
      });
      return matches;
    }

    function draw() {
      const visible = visibleResults();
      const statusParts = [];
      if (busy) {
        statusParts.push('<span class="spinner inline" aria-hidden="true"></span> Searching…');
      }
      if (progress) statusParts.push(esc(progress));
      if (!busy && error) statusParts.push(`<span class="form-error">${esc(error)}</span>`);
      status.innerHTML = statusParts.join('<br>');

      summary.innerHTML = '';
      if (results.length > 0 || busy) {
        const count = visible.length;
        summary.innerHTML = `<span class="small">${count} ${count === 1 ? 'call' : 'calls'}${
          activeKeyword ? ` matching “${esc(activeKeyword)}”` : ''
        }</span>
        <span class="spacer"></span>
        <label class="small muted">Sort
          <select class="sort" id="search-sort">
            <option value="newest">Newest first</option>
            <option value="oldest">Oldest first</option>
          </select>
        </label>`;
        const sort = $('#search-sort', summary);
        sort.value = sortOrder;
        sort.addEventListener('change', () => {
          sortOrder = sort.value;
          draw();
        });
      }

      if (visible.length === 0) {
        if (!busy && !error && results.length === 0 && reached) {
          resultsEl.innerHTML = '<div class="empty"><p>No calls found in that range.</p></div>';
        } else if (!busy && error && results.length === 0) {
          resultsEl.innerHTML = `<div class="empty"><p>Couldn't search calls.</p><button type="button" id="search-retry">Try Again</button></div>`;
        } else if (!busy && results.length > 0) {
          resultsEl.innerHTML = `<p class="muted small">No calls match “${esc(activeKeyword)}”.</p>`;
        } else if (!busy && results.length === 0) {
          resultsEl.innerHTML = '';
        }
      } else {
        resultsEl.innerHTML = visible
          .map((call) =>
            callCardHtml(call, {
              talkgroupName:
                selectedNames.get(Number(call.talkgroup)) ||
                `Talkgroup ${call.talkgroup}`,
              playing: state.playingId === String(call.id),
              transcribing: transcribing.has(String(call.id)),
              aliases: activeAliases,
              systemId,
              clickable: true,
            }),
          )
          .join('');
      }

      footer.innerHTML = '';
      if (!busy && !loadingMore && results.length > 0 && !reached) {
        footer.innerHTML = `<div class="list-footer">
          <button type="button" id="search-older">Search Older Calls</button>
        </div>`;
      } else if (!busy && results.length > 0 && reached) {
        footer.innerHTML = '<div class="list-footer">End of the selected range.</div>';
      }
      if (loadingMore) {
        footer.innerHTML = '<div class="list-footer"><span><span class="spinner inline" aria-hidden="true"></span> Searching older calls…</span></div>';
      }
      runButton.disabled = busy || loadingMore || !systemId;
    }

    function searchRange() {
      const now = Date.now();
      if (!start && !end) {
        const endSeconds = Math.floor(now / 1000);
        return { start: endSeconds - 24 * 60 * 60, end: endSeconds };
      }
      const endAt = end ? new Date(end) : new Date(now);
      const startAt = start ? new Date(start) : new Date(endAt.getTime() - 86400000);
      if (
        !Number.isFinite(endAt.getTime()) ||
        !Number.isFinite(startAt.getTime()) ||
        startAt.getTime() > endAt.getTime()
      ) {
        throw new Error('The start time must be before the end time.');
      }
      const startSeconds = Math.floor(startAt.getTime() / 1000);
      const endSeconds = end
        ? Math.floor(endAt.getTime() / 1000) + 60
        : Math.floor(endAt.getTime() / 1000);
      if (startSeconds >= endSeconds) {
        throw new Error('That time range is empty.');
      }
      return { start: startSeconds, end: endSeconds };
    }

    async function fetchPage(myRequest, before, after) {
      const data = await api(
        `/api/clearcut/calls?system=${encodeURIComponent(activeSystemId)}` +
          `&talkgroup=${activeTalkgroups}` +
          `&before_ts=${before}&after_ts=${after}`,
      );
      if (myRequest !== request) return [];
      return Array.isArray(data) ? data : [];
    }

    async function loadPages(myRequest) {
      let cursor = nextBefore;
      let pages = 0;
      while (
        !token.cancelled &&
        myRequest === request &&
        pages < 12 &&
        cursor > rangeStart &&
        !reached
      ) {
        pages++;
        let calls;
        try {
          calls = await fetchPage(myRequest, cursor, rangeStart);
        } catch (fetchError) {
          if (myRequest === request) {
            error = "Couldn't search calls.";
            busy = false;
            loadingMore = false;
          }
          return;
        }
        if (token.cancelled || myRequest !== request) return;
        if (calls.length === 0) {
          reached = true;
          break;
        }
        const times = calls
          .map((call) => call.startTime)
          .filter((value) => Number.isFinite(value));
        const oldest = times.length ? Math.min(...times) : null;
        results = mergeCalls(results, calls);
        nextBefore = oldest === null ? cursor : oldest;
        if (oldest === null || oldest <= rangeStart) reached = true;
        if (oldest !== null) {
          progress = `Searched back to ${formatTimestamp(oldest)}`;
        }
        draw();
        if (reached) break;
        if (oldest === null || oldest >= cursor) {
          reached = true;
          break;
        }
        cursor = oldest;
      }
    }

    async function runSearch() {
      if (!systemId) {
        error = 'Choose a system and at least one talkgroup.';
        draw();
        return;
      }
      if (selected.size === 0) {
        error = 'Choose at least one talkgroup.';
        draw();
        return;
      }
      let range;
      try {
        range = searchRange();
      } catch (rangeError) {
        error = rangeError.message;
        draw();
        return;
      }
      const myRequest = ++request;
      busy = true;
      loadingMore = false;
      error = '';
      progress = '';
      results = [];
      reached = false;
      rangeStart = range.start;
      nextBefore = range.end;
      activeSystemId = systemId;
      activeTalkgroups = [...selected].join(',');
      activeKeyword = keyword.trim().toLowerCase();
      draw();
      getAliases(activeSystemId, true)
        .then((aliases) => {
          if (token.cancelled || myRequest !== request) return;
          activeAliases = aliases;
          draw();
        })
        .catch(() => {});
      await loadPages(myRequest);
      if (token.cancelled || myRequest !== request) return;
      busy = false;
      draw();
    }

    async function loadMore() {
      if (busy || loadingMore || reached) return;
      const myRequest = request;
      loadingMore = true;
      busy = true;
      draw();
      await loadPages(myRequest);
      if (token.cancelled || myRequest !== request) return;
      busy = false;
      loadingMore = false;
      draw();
    }

    systemSelect.addEventListener('change', () => {
      systemId = systemSelect.value;
      resetSelected();
      talkgroups = [];
      favoriteSelect.value = '';
      favoriteNote.textContent = '';
      invalidate();
      loadTalkgroups();
    });

    favoriteSelect.addEventListener('change', async () => {
      const selectedValue = favoriteSelect.value;
      if (selectedValue === '') {
        favoriteNote.textContent = '';
        return;
      }
      const favorite = favorites()[Number(selectedValue)];
      if (!favorite) {
        favoriteSelect.value = '';
        favoriteNote.textContent = '';
        return;
      }
      const changedSystem = favorite.systemId !== systemId;
      systemId = favorite.systemId;
      systemSelect.value = systemId;
      resetSelected();
      for (const tg of favorite.talkgroups) {
        selected.add(Number(tg.id));
        selectedNames.set(Number(tg.id), tg.name);
      }
      if (changedSystem) talkgroups = [];
      invalidate();
      if (changedSystem || talkgroups.length === 0) {
        await loadTalkgroups();
      } else {
        drawTgs();
      }
      if (token.cancelled) return;
      drawTgs();
      const count = favorite.talkgroups.length;
      favoriteNote.textContent =
        `Loaded ${count} talkgroup${count === 1 ? '' : 's'} from ` +
        `${systemName(systemId)}.`;
    });

    tgFilterInput.addEventListener('input', () => {
      tgFilter = tgFilterInput.value.trim();
      drawTgs();
    });

    tgList.addEventListener('change', (event) => {
      const checkbox = event.target.closest('[data-search-tg]');
      if (!checkbox) return;
      const id = Number(checkbox.dataset.searchTg);
      if (checkbox.checked) {
        selected.add(id);
        const tg = talkgroups.find((item) => Number(item.id) === id);
        selectedNames.set(id, tg ? tg.name : `Talkgroup ${id}`);
      } else {
        selected.delete(id);
        selectedNames.delete(id);
      }
      favoriteSelect.value = '';
      favoriteNote.textContent = '';
      tgCount.textContent = String(selected.size);
      invalidate();
    });

    $('#clear-tgs', root).addEventListener('click', () => {
      resetSelected();
      favoriteSelect.value = '';
      favoriteNote.textContent = '';
      drawTgs();
      invalidate();
    });

    startInput.addEventListener('change', () => {
      start = startInput.value;
      invalidate();
    });
    endInput.addEventListener('change', () => {
      end = endInput.value;
      invalidate();
    });
    keywordInput.addEventListener('input', () => {
      keyword = keywordInput.value;
      activeKeyword = keyword.trim().toLowerCase();
      draw();
    });

    $('#clear-times', root).addEventListener('click', () => {
      start = '';
      end = '';
      startInput.value = '';
      endInput.value = '';
      invalidate();
    });

    runButton.addEventListener('click', runSearch);

    function openSearchCallInTimeline(call) {
      if (!call) return;
      const targetSystem = activeSystemId || systemId;
      const tgId = Number(call.talkgroup);
      const tgParam =
        Number.isInteger(tgId) && tgId > 0
          ? String(tgId)
          : activeTalkgroups || String(selected.values().next().value ?? '');
      if (!SYSTEM_ID.test(targetSystem || '') || !tgParam) return;
      rememberSearchForReturn();
      const params = new URLSearchParams({
        system: targetSystem,
        tg: tgParam,
      });
      if (call.id != null) params.set('call', String(call.id));
      if (call.startTime != null) params.set('ts', String(call.startTime));
      go(`#/listen?${params.toString()}`);
    }

    function rememberSearchForReturn() {
      searchReturn = {
        systemId,
        selected: [...selected],
        selectedNames: [...selectedNames],
        keyword,
        start,
        end,
        results: results.slice(),
        reached,
        rangeStart,
        nextBefore,
        activeSystemId,
        activeTalkgroups,
        activeAliases: { ...activeAliases },
        activeKeyword,
        progress,
        error,
        sortOrder,
        tgFilter,
        scrollY: window.scrollY,
      };
    }

    resultsEl.addEventListener('click', async (event) => {
      if (event.target.closest('#search-retry')) {
        runSearch();
        return;
      }
      const action = event.target.closest('[data-call-action]');
      if (action) {
        const card = action.closest('[data-call-id]');
        if (!card) return;
        const call = results.find(
          (item) => String(item.id) === card.dataset.callId,
        );
        if (!call) return;
        if (action.dataset.callAction === 'play') {
          playCall(call);
          draw();
        } else if (action.dataset.callAction === 'menu') {
          showCallActions(
            call,
            activeSystemId || systemId,
            (target) => openSearchCallInTimeline(target),
          );
        } else if (action.dataset.callAction === 'transcribe') {
          await transcribeCall(call, activeSystemId || systemId, {
            transcribing,
            rerender: draw,
            reload: runSearch,
          });
        }
        return;
      }
      if (event.target.closest('button, a')) return;
      const card = event.target.closest('[data-call-id]');
      if (!card) return;
      const call = results.find(
        (item) => String(item.id) === card.dataset.callId,
      );
      if (!call) return;
      openSearchCallInTimeline(call);
    });

    footer.addEventListener('click', (event) => {
      if (event.target.closest('#search-older')) loadMore();
    });

    await loadTalkgroups();
    draw();
    if (restoreScrollY > 0) {
      requestAnimationFrame(() => window.scrollTo(0, restoreScrollY));
    }
  }

  // ---------------------------------------------------------------- Startup

  function applyStartPage() {
    if (location.hash) return false;
    const page = state.startPage;
    if (page.kind === 'favorites') {
      location.replace('#/favorites');
      return true;
    }
    if (page.kind === 'system' && page.systemId) {
      location.replace(`#/system/${encodeURIComponent(page.systemId)}`);
      return true;
    }
    if (
      page.kind === 'talkgroups' &&
      page.systemId &&
      page.talkgroups?.length
    ) {
      location.replace(
        listenHash(page.systemId, page.talkgroups.map((tg) => tg.id)),
      );
      return true;
    }
    return false;
  }

  async function onAccountButton() {
    if (state.user) {
      openAccountModal();
    } else {
      openAuth('login');
    }
  }

  async function boot() {
    registerServiceWorker().catch(() => {});
    $('#account-button').addEventListener('click', onAccountButton);
    $('#menu-button').addEventListener('click', () => {
      setMenu(!$('#nav').classList.contains('open'));
    });
    $('#nav').addEventListener('click', () => setMenu(false));
    window.addEventListener('hashchange', render);
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible') {
        refreshAccountFavoritesFromServer();
      }
    });
    await Promise.all([refreshMe(), ensureSystems()]);
    renderAccountButton();
    const changed = applyStartPage();
    if (!changed) render();
    sendPendingCorrections().catch(() => {});
  }

  boot().catch((error) => {
    console.error(error);
    const view = $('#view');
    view.innerHTML = `<section class="page"><div class="empty">
      <p>Could not start the app.</p>
      <button type="button" id="reload-app">Reload</button>
    </div></section>`;
    $('#reload-app', view).addEventListener('click', () => location.reload());
  });
})();
