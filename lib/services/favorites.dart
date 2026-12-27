/// Helpers for showing a favorite with an optional custom name.
String favoriteTalkgroupNames(Map<String, dynamic> favorite) {
  final talkgroups = favorite['talkgroups'];
  if (talkgroups is! List) return '';
  return talkgroups
      .map((tg) => tg is Map && tg['name'] is String
          ? tg['name'] as String
          : 'Talkgroup ${tg is Map ? tg['id'] : ''}')
      .join(', ');
}

String? favoriteCustomName(Map<String, dynamic> favorite) {
  final name = favorite['name'];
  if (name is! String) return null;
  final trimmed = name.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String favoriteDisplayName(Map<String, dynamic> favorite) =>
    favoriteCustomName(favorite) ?? favoriteTalkgroupNames(favorite);
