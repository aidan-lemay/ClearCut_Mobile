'use strict';

const crypto = require('node:crypto');

const SYSTEM_ID = /^[A-Za-z0-9._-]{1,100}$/;
const RULE_ID = /^[A-Za-z0-9._:-]{8,100}$/;
const MAX_RULES = 50;
const MAX_SYSTEMS = 10;
const MAX_TALKGROUPS = 1000;
const MAX_KEYWORDS = 50;
const MAX_SOURCES = 100;
const MAX_SOURCE_ALIAS = 100;
const SOURCE_ID = /^[1-9]\d{0,19}$/;
const MAX_TEXT = 1200;

class RuleError extends Error {}

function text(value, field, maxLength) {
  if (typeof value !== 'string' || value.trim().length === 0) {
    throw new RuleError(`Rule ${field} must be text.`);
  }
  if (value.length > maxLength) {
    throw new RuleError(
      `Rule ${field} must be at most ${maxLength} characters.`,
    );
  }
  return value.trim();
}

function normalizeRule(value) {
  if (!value || typeof value !== 'object') {
    throw new RuleError('A rule must be an object.');
  }
  const id =
    typeof value.id === 'string' && RULE_ID.test(value.id)
      ? value.id
      : crypto.randomUUID();
  const name = text(value.name, 'name', 100);
  if (typeof value.enabled !== 'boolean') {
    throw new RuleError(`Rule "${name}" needs enabled set to true or false.`);
  }
  const systemId = value.systemId;
  if (typeof systemId !== 'string' || !SYSTEM_ID.test(systemId)) {
    throw new RuleError(`Rule "${name}" has an invalid system ID.`);
  }

  const mode = value.mode;
  if (!['all', 'transcripts', 'keywords'].includes(mode)) {
    throw new RuleError(`Rule "${name}" has an unknown mode.`);
  }

  const keywordRegex = value.keywordRegex ?? false;
  if (typeof keywordRegex !== 'boolean') {
    throw new RuleError(
      `Rule "${name}" needs keywordRegex set to true or false.`,
    );
  }

  if (
    !Array.isArray(value.talkgroups) ||
    value.talkgroups.length === 0 ||
    value.talkgroups.length > MAX_TALKGROUPS
  ) {
    throw new RuleError(
      `Rule "${name}" needs 1 to ${MAX_TALKGROUPS} talkgroups.`,
    );
  }
  const seen = new Set();
  const talkgroups = [];
  for (const talkgroup of value.talkgroups) {
    if (
      !talkgroup ||
      typeof talkgroup !== 'object' ||
      !Number.isInteger(talkgroup.id)
    ) {
      throw new RuleError(`Rule "${name}" has an invalid talkgroup.`);
    }
    if (seen.has(talkgroup.id)) continue;
    seen.add(talkgroup.id);
    talkgroups.push({
      id: talkgroup.id,
      name:
        typeof talkgroup.name === 'string' && talkgroup.name.trim()
          ? talkgroup.name.trim().slice(0, 200)
          : `Talkgroup ${talkgroup.id}`,
    });
  }

  const rawKeywords = value.keywords ?? [];
  if (!Array.isArray(rawKeywords) || rawKeywords.length > MAX_KEYWORDS) {
    throw new RuleError(
      `Rule "${name}" can have at most ${MAX_KEYWORDS} keywords.`,
    );
  }
  const keywords = [];
  for (const keyword of rawKeywords) {
    if (typeof keyword !== 'string' || keyword.length > 100) {
      throw new RuleError(`Rule "${name}" has an invalid keyword.`);
    }
    const trimmed = keyword.trim();
    if (keywordRegex) {
      if (!trimmed) continue;
      try {
        regexKeywordPattern(trimmed);
      } catch {
        throw new RuleError(
          `Rule "${name}" has an invalid regular expression "${trimmed}".`,
        );
      }
      if (!keywords.includes(trimmed)) keywords.push(trimmed);
    } else if (
      trimmed.replaceAll('*', '').trim().length > 0 &&
      !keywords.includes(trimmed)
    ) {
      keywords.push(trimmed);
    }
  }
  if (mode === 'keywords' && keywords.length === 0) {
    throw new RuleError(`Rule "${name}" needs at least one keyword.`);
  }

  const rawSources = value.sources ?? [];
  if (!Array.isArray(rawSources) || rawSources.length > MAX_SOURCES) {
    throw new RuleError(
      `Rule "${name}" can have at most ${MAX_SOURCES} radio sources.`,
    );
  }
  const sources = [];
  const seenSources = new Set();
  for (const raw of rawSources) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
      throw new RuleError(`Rule "${name}" has an invalid radio source.`);
    }
    let sourceId = null;
    if (raw.id !== undefined && raw.id !== null && raw.id !== '') {
      sourceId = normalizeSourceId(raw.id);
      if (sourceId === null) {
        throw new RuleError(`Rule "${name}" has an invalid radio ID.`);
      }
    }
    let alias = null;
    if (raw.alias !== undefined && raw.alias !== null) {
      if (typeof raw.alias !== 'string' || raw.alias.length > MAX_SOURCE_ALIAS) {
        throw new RuleError(`Rule "${name}" has an invalid radio alias.`);
      }
      alias = raw.alias.trim() || null;
    }
    if (sourceId === null && alias === null) continue;
    const key = `${sourceId || ''}|${(alias || '').toLowerCase()}`;
    if (seenSources.has(key)) continue;
    seenSources.add(key);
    sources.push({
      ...(sourceId !== null ? { id: sourceId } : {}),
      ...(alias !== null ? { alias } : {}),
    });
  }

  return {
    id,
    name,
    enabled: value.enabled,
    systemId,
    talkgroups,
    mode,
    keywords,
    keywordRegex,
    sources,
  };
}

function normalizeRules(value) {
  if (!Array.isArray(value)) throw new RuleError('Rules must be a list.');
  if (value.length > MAX_RULES) {
    throw new RuleError(`Keep at most ${MAX_RULES} rules.`);
  }
  const rules = value.map(normalizeRule);
  const ids = new Set();
  for (const rule of rules) {
    if (ids.has(rule.id)) {
      throw new RuleError('Two rules have the same ID.');
    }
    ids.add(rule.id);
  }
  const systems = new Set(rules.map((rule) => rule.systemId));
  if (systems.size > MAX_SYSTEMS) {
    throw new RuleError(
      `Rules can cover at most ${MAX_SYSTEMS} systems.`,
    );
  }
  return rules;
}

function normalizeSourceId(value) {
  if (typeof value === 'number' && Number.isInteger(value) && value > 0) {
    return String(value);
  }
  if (typeof value === 'string' && SOURCE_ID.test(value.trim())) {
    return value.trim();
  }
  return null;
}

function callSources(call) {
  if (!call || !Array.isArray(call.sourceList)) return [];
  const sources = [];
  const seen = new Set();
  for (const item of call.sourceList) {
    if (!item || typeof item !== 'object') continue;
    const id = normalizeSourceId(item.source);
    const alias =
      typeof item.otaAlias === 'string' && item.otaAlias.trim()
        ? item.otaAlias.trim()
        : null;
    if (id === null && alias === null) continue;
    const key = `${id || ''}|${(alias || '').toLowerCase()}`;
    if (seen.has(key)) continue;
    seen.add(key);
    sources.push({
      ...(id !== null ? { id } : {}),
      ...(alias !== null ? { alias } : {}),
    });
  }
  return sources;
}

function matchesSources(rule, sources) {
  if (!rule.sources || rule.sources.length === 0) return true;
  for (const wanted of rule.sources) {
    for (const actual of sources || []) {
      if (wanted.id && actual.id && wanted.id === actual.id) return true;
      if (
        wanted.alias &&
        actual.alias &&
        wanted.alias.toLowerCase() === actual.alias.toLowerCase()
      ) {
        return true;
      }
    }
  }
  return false;
}

function regexKeywordPattern(keyword) {
  return new RegExp(keyword, 'iu');
}

function keywordPattern(keyword) {
  let core = keyword.trim();
  const prefix = core.endsWith('*');
  core = core.replaceAll('*', '').trim();
  const escaped = core
    .split(/\s+/)
    .map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
    .join('\\s+');
  const end = prefix ? '' : '(?![\\p{L}\\p{N}])';
  return new RegExp(`(?<![\\p{L}\\p{N}])${escaped}${end}`, 'iu');
}

function matchingKeywords(rule, content) {
  const pattern = rule.keywordRegex ? regexKeywordPattern : keywordPattern;
  return rule.keywords.filter((keyword) => pattern(keyword).test(content));
}

function watches(rule, systemId, talkgroupId) {
  return (
    rule.enabled &&
    rule.systemId === systemId &&
    rule.talkgroups.some((talkgroup) => talkgroup.id === talkgroupId)
  );
}

function cap(value, length = MAX_TEXT) {
  return value.length > length ? `${value.slice(0, length - 1)}…` : value;
}

module.exports = {
  RuleError,
  normalizeRules,
  matchingKeywords,
  matchesSources,
  callSources,
  watches,
  cap,
  MAX_TEXT,
};
