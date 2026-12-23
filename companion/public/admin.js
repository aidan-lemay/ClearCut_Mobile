(() => {
  'use strict';

  const $ = (selector) => document.querySelector(selector);
  const loginPanel = $('#login-panel');
  const adminPanel = $('#admin-panel');
  const loginForm = $('#login-form');
  const passwordInput = $('#password');
  const loginError = $('#login-error');
  const logoutButton = $('#logout');
  const systemSelect = $('#system');
  const refreshButton = $('#refresh');
  const exportButton = $('#export');
  const importInput = $('#import');
  const statusLine = $('#status');
  const addForm = $('#add-form');
  const idInput = $('#alias-id');
  const nameInput = $('#alias-name');
  const rowsBody = $('#rows');
  const saveButton = $('#save');
  const revertButton = $('#revert');

  let systems = [];
  let systemId = '';
  let aliases = new Map();
  let savedAliases = new Map();
  let dirty = false;

  function setStatus(message, isError = false) {
    statusLine.textContent = message;
    statusLine.classList.toggle('error', isError);
  }

  function setLoginError(message) {
    loginError.textContent = message;
  }

  function showLogin() {
    loginPanel.hidden = false;
    adminPanel.hidden = true;
    logoutButton.hidden = true;
    passwordInput.focus();
  }

  function showAdmin() {
    loginPanel.hidden = true;
    adminPanel.hidden = false;
    logoutButton.hidden = false;
  }

  async function readError(response) {
    try {
      const body = await response.json();
      if (body && typeof body.error === 'string') return body.error;
    } catch {
      // Fall back to the status text.
    }
    return `Request failed (${response.status}).`;
  }

  async function api(path, options = {}) {
    const response = await fetch(path, {
      ...options,
      headers: {
        ...(options.body ? { 'Content-Type': 'application/json' } : {}),
        ...(options.headers || {}),
      },
    });
    if (response.status === 401) {
      showLogin();
      throw new Error('Sign in again.');
    }
    if (!response.ok) throw new Error(await readError(response));
    return response.json();
  }

  function markDirty() {
    dirty = true;
    saveButton.disabled = false;
    setStatus('Unsaved changes.');
  }

  function sortedAliases() {
    return [...aliases.entries()].sort((a, b) => Number(a[0]) - Number(b[0]));
  }

  function renderRows() {
    rowsBody.replaceChildren();
    const entries = sortedAliases();
    if (entries.length === 0) {
      const row = document.createElement('tr');
      const cell = document.createElement('td');
      cell.className = 'row-empty';
      cell.colSpan = 3;
      cell.textContent = 'No manual aliases for this system.';
      row.append(cell);
      rowsBody.append(row);
      return;
    }

    for (const [id, alias] of entries) {
      const row = document.createElement('tr');

      const idCell = document.createElement('td');
      idCell.textContent = id;

      const aliasCell = document.createElement('td');
      const input = document.createElement('input');
      input.type = 'text';
      input.maxLength = 80;
      input.value = alias;
      input.dataset.id = id;
      input.setAttribute('aria-label', `Alias for radio ID ${id}`);
      input.addEventListener('input', () => {
        const value = input.value.trim();
        if (value) aliases.set(id, value);
        else aliases.set(id, '');
        markDirty();
      });
      aliasCell.append(input);

      const actionCell = document.createElement('td');
      const remove = document.createElement('button');
      remove.type = 'button';
      remove.textContent = 'Delete';
      remove.addEventListener('click', () => {
        aliases.delete(id);
        renderRows();
        markDirty();
      });
      actionCell.append(remove);

      row.append(idCell, aliasCell, actionCell);
      rowsBody.append(row);
    }
  }

  function resetDirty() {
    savedAliases = new Map(aliases);
    dirty = false;
    saveButton.disabled = true;
  }

  function applyTable(data) {
    aliases = new Map(
      Object.entries(data && data.aliases && typeof data.aliases === 'object'
        ? data.aliases
        : {}),
    );
    resetDirty();
    renderRows();
    setStatus(
      data && data.updatedAt
        ? `Loaded ${aliases.size} aliases. Last updated ${new Date(data.updatedAt).toLocaleString()}.`
        : `Loaded ${aliases.size} aliases.`,
    );
  }

  async function loadAliases() {
    if (!systemId) return;
    setStatus('Loading aliases…');
    try {
      const data = await api(
        `/api/admin/aliases?system=${encodeURIComponent(systemId)}`,
      );
      applyTable(data);
    } catch (error) {
      setStatus(error.message || "Couldn't load aliases.", true);
    }
  }

  async function loadSystems() {
    setStatus('Loading systems…');
    try {
      const response = await fetch('/api/clearcut/systems', {
        cache: 'no-store',
      });
      if (!response.ok) throw new Error(await readError(response));
      const data = await response.json();
      systems = Array.isArray(data)
        ? data
            .filter((item) => item && typeof item.id === 'string')
            .map((item) => ({ id: item.id, name: item.name || item.id }))
        : [];
      systemSelect.replaceChildren();
      for (const system of systems) {
        const option = document.createElement('option');
        option.value = system.id;
        option.textContent = system.name;
        systemSelect.append(option);
      }
      if (systems.length === 0) {
        setStatus('No systems are available from Clearcut.', true);
        return;
      }
      systemId = systems[0].id;
      systemSelect.value = systemId;
      await loadAliases();
    } catch (error) {
      setStatus(error.message || "Couldn't load systems.", true);
    }
  }

  async function startAdmin() {
    showAdmin();
    await loadSystems();
  }

  loginForm.addEventListener('submit', async (event) => {
    event.preventDefault();
    setLoginError('');
    const button = loginForm.querySelector('button[type="submit"]');
    button.disabled = true;
    try {
      const response = await fetch('/api/admin/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ password: passwordInput.value }),
      });
      if (!response.ok) throw new Error(await readError(response));
      passwordInput.value = '';
      await startAdmin();
    } catch (error) {
      setLoginError(error.message || 'Sign in failed.');
    } finally {
      button.disabled = false;
    }
  });

  logoutButton.addEventListener('click', async () => {
    try {
      await fetch('/api/admin/logout', { method: 'POST' });
    } catch {
      // The client still signs out below.
    }
    aliases = new Map();
    savedAliases = new Map();
    dirty = false;
    showLogin();
  });

  systemSelect.addEventListener('change', async () => {
    const next = systemSelect.value;
    if (next === systemId) return;
    if (dirty && !window.confirm('Discard unsaved alias changes?')) {
      systemSelect.value = systemId;
      return;
    }
    systemId = next;
    await loadAliases();
  });

  refreshButton.addEventListener('click', async () => {
    if (dirty && !window.confirm('Discard unsaved alias changes?')) return;
    await loadAliases();
  });

  addForm.addEventListener('submit', (event) => {
    event.preventDefault();
    const id = idInput.value.trim();
    const alias = nameInput.value.trim();
    if (!/^[1-9]\d*$/.test(id)) {
      setStatus('Radio IDs must be positive numbers.', true);
      idInput.focus();
      return;
    }
    if (!alias) {
      setStatus('Enter a manual alias.', true);
      nameInput.focus();
      return;
    }
    aliases.set(id, alias);
    idInput.value = '';
    nameInput.value = '';
    renderRows();
    markDirty();
    setStatus(`Added ${alias} (ID ${id}).`);
    idInput.focus();
  });

  saveButton.addEventListener('click', async () => {
    if (!systemId) return;
    const clean = {};
    for (const [id, alias] of aliases.entries()) {
      const value = alias.trim();
      if (value) clean[id] = value;
    }
    saveButton.disabled = true;
    setStatus('Saving…');
    try {
      const data = await api(
        `/api/admin/aliases?system=${encodeURIComponent(systemId)}`,
        {
          method: 'PUT',
          body: JSON.stringify({ aliases: clean }),
        },
      );
      applyTable(data);
      setStatus(
        `Saved ${aliases.size} aliases. Last updated ${new Date(data.updatedAt).toLocaleString()}.`,
      );
    } catch (error) {
      saveButton.disabled = false;
      setStatus(error.message || "Couldn't save aliases.", true);
    }
  });

  revertButton.addEventListener('click', () => {
    if (!dirty) return;
    aliases = new Map(savedAliases);
    renderRows();
    resetDirty();
    setStatus('Reverted to the saved table.');
  });

  function parseCsvLine(line, delimiter) {
    const values = [];
    let value = '';
    let quoted = false;
    for (let index = 0; index < line.length; index += 1) {
      const char = line[index];
      if (quoted) {
        if (char === '"' && line[index + 1] === '"') {
          value += '"';
          index += 1;
        } else if (char === '"') {
          quoted = false;
        } else {
          value += char;
        }
      } else if (char === '"') {
        quoted = true;
      } else if (char === delimiter) {
        values.push(value);
        value = '';
      } else {
        value += char;
      }
    }
    values.push(value);
    return values;
  }

  function parseCsv(text) {
    const lines = text
      .replace(/^\uFEFF/, '')
      .split(/\r?\n/)
      .map((line) => line.trim())
      .filter((line) => line && !line.startsWith('#'));
    if (lines.length === 0) return [];
    const delimiter = lines[0].includes('\t') ? '\t' : ',';
    const first = parseCsvLine(lines[0], delimiter);
    const hasHeader = !/^[1-9]\d*$/.test((first[0] || '').trim());
    const result = [];
    for (const line of hasHeader ? lines.slice(1) : lines) {
      const cells = parseCsvLine(line, delimiter);
      const id = (cells[0] || '').trim();
      const alias = (cells[1] || '').trim();
      if (!id && !alias) continue;
      result.push([id, alias]);
    }
    return result;
  }

  function parseJson(text) {
    const data = JSON.parse(text);
    const result = [];
    if (Array.isArray(data)) {
      for (const item of data) {
        if (!item || typeof item !== 'object') continue;
        const id = item.id ?? item.source ?? item.radioId ?? item.unitId;
        const alias = item.alias ?? item.name ?? item.manualAlias;
        result.push([String(id ?? ''), String(alias ?? '')]);
      }
      return result;
    }
    if (!data || typeof data !== 'object') {
      throw new Error('The JSON must be an object or an array.');
    }
    const table =
      data.aliases && typeof data.aliases === 'object'
        ? data.aliases
        : data;
    for (const [id, alias] of Object.entries(table)) {
      if (typeof alias === 'string') result.push([id, alias]);
    }
    return result;
  }

  function parseImport(text, name) {
    const lower = name.toLowerCase();
    const looksJson = lower.endsWith('.json') || text.trim().startsWith('{') || text.trim().startsWith('[');
    return looksJson ? parseJson(text) : parseCsv(text);
  }

  importInput.addEventListener('change', async () => {
    const file = importInput.files && importInput.files[0];
    importInput.value = '';
    if (!file) return;
    try {
      const entries = parseImport(await file.text(), file.name);
      const imported = new Map();
      for (const [rawId, rawAlias] of entries) {
        const id = String(rawId).trim();
        const alias = String(rawAlias).trim();
        if (!/^[1-9]\d*$/.test(id) || !alias) continue;
        if (alias.length > 80) {
          throw new Error(`The alias for ID ${id} is longer than 80 characters.`);
        }
        imported.set(id, alias);
      }
      if (imported.size === 0) {
        throw new Error('No valid ID and alias pairs were found.');
      }
      if (
        !window.confirm(
          `Replace this system's table with ${imported.size} imported aliases?`,
        )
      ) {
        return;
      }
      aliases = imported;
      renderRows();
      markDirty();
      setStatus(`Imported ${aliases.size} aliases. Save the table to apply.`);
    } catch (error) {
      setStatus(error.message || "Couldn't import that file.", true);
    }
  });

  exportButton.addEventListener('click', () => {
    const escape = (value) => `"${String(value).replace(/"/g, '""')}"`;
    const lines = [['id', 'alias'].map(escape).join(',')];
    for (const [id, alias] of sortedAliases()) {
      if (alias.trim()) lines.push([id, alias].map(escape).join(','));
    }
    const blob = new Blob([`${lines.join('\n')}\n`], {
      type: 'text/csv;charset=utf-8',
    });
    const link = document.createElement('a');
    link.href = URL.createObjectURL(blob);
    link.download = `${systemId || 'system'}-aliases.csv`;
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(link.href), 10000);
  });

  (async () => {
    try {
      const response = await fetch('/api/admin/session', { cache: 'no-store' });
      if (response.ok) await startAdmin();
      else showLogin();
    } catch {
      showLogin();
    }
  })();
})();
