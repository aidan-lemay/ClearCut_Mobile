'use strict';

const SYSTEM_ID = /^[A-Za-z0-9._-]{1,100}$/;
const MAX_FAVORITES = 200;
const MAX_TALKGROUPS = 100;
const MAX_NAME = 200;

/** A validation problem with the favorites payload. */
class FavoritesError extends Error {}

function favoriteKey(systemId, talkgroups) {
  const ids = [...new Set(talkgroups.map((tg) => tg.id))].sort((a, b) => a - b);
  return `${systemId}:${ids.join(',')}`;
}

/**
  * Checks and normalizes a favorites list. Only the fields the web app needs
  * are kept (`systemId`, optional custom `name`, and each talkgroup's
  * `id`/`name`), which also matches what the mobile app's import accepts.
  */
function normalizeFavorites(value) {
  if (!Array.isArray(value)) {
    throw new FavoritesError('Favorites must be a list.');
  }
  if (value.length > MAX_FAVORITES) {
    throw new FavoritesError(`Keep at most ${MAX_FAVORITES} favorites.`);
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
      throw new FavoritesError('One of the favorites is damaged.');
    }
    if (favorite.talkgroups.length > MAX_TALKGROUPS) {
      throw new FavoritesError(
        `Keep at most ${MAX_TALKGROUPS} talkgroups in a favorite.`,
      );
    }
    const ids = new Set();
    const talkgroups = [];
    for (const tg of favorite.talkgroups) {
      if (!tg || typeof tg !== 'object' || !Number.isInteger(tg.id)) {
        throw new FavoritesError('One of the favorites is damaged.');
      }
      if (ids.has(tg.id)) continue;
      ids.add(tg.id);
      const name =
        typeof tg.name === 'string' && tg.name.trim()
          ? tg.name.trim().slice(0, MAX_NAME)
          : `Talkgroup ${tg.id}`;
      talkgroups.push({ id: tg.id, name });
    }
    if (talkgroups.length === 0) {
      throw new FavoritesError('One of the favorites is damaged.');
    }
    let name = null;
    if (favorite.name !== undefined && favorite.name !== null) {
      if (typeof favorite.name !== 'string') {
        throw new FavoritesError('One of the favorites is damaged.');
      }
      const trimmed = favorite.name.trim().slice(0, MAX_NAME);
      if (trimmed) name = trimmed;
    }
    const key = favoriteKey(favorite.systemId, talkgroups);
    if (seen.has(key)) continue;
    seen.add(key);
    favorites.push({
      systemId: favorite.systemId,
      ...(name ? { name } : {}),
      talkgroups,
    });
  }
  return favorites;
}

module.exports = {
  SYSTEM_ID,
  FavoritesError,
  normalizeFavorites,
  favoriteKey,
};
