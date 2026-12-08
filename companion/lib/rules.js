'use strict';

const crypto = require('node:crypto');

const SYSTEM_ID = /^[A-Za-z0-9._-]{1,100}$/;
const RULE_ID = /^[A-Za-z0-9._:-]{8,100}$/;
const MAX_RULES = 50;
const MAX_SYSTEMS = 10;
const MAX_TALKGROUPS = 1000;
const MAX_KEYWORDS = 50;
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
    if (
      trimmed.replaceAll('*', '').trim().length > 0 &&
      !keywords.includes(trimmed)
    ) {
      keywords.push(trimmed);
    }
  }
  if (mode === 'keywords' && keywords.length === 0) {
    throw new RuleError(`Rule "${name}" needs at least one keyword.`);
  }

  return {
    id,
    name,
    enabled: value.enabled,
    systemId,
    talkgroups,
    mode,
    keywords,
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
  return rule.keywords.filter((keyword) => keywordPattern(keyword).test(content));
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
  watches,
  cap,
  MAX_TEXT,
};
