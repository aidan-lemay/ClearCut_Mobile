/// Helpers for the call data returned by the API and the live stream.
library;

/// System IDs go straight into API URLs, so only plain characters are
/// allowed. The relay applies the same rule.
bool isValidSystemId(String id) =>
    RegExp(r'^[A-Za-z0-9._-]{1,100}$').hasMatch(id);

const _audioBaseUrl = 'https://audio.clearcutradio.app/';

/// Returns a copy of [call] with `transcript` flattened to plain text.
///
/// The API sends a transcript as an object, or null if there isn't one.
Map<String, dynamic> normalizeCall(Map<String, dynamic> call) {
  final transcript = call['transcript'];
  final text = transcript is Map ? transcript['text'] : transcript;
  return {...call, 'transcript': text is String ? text : ''};
}

/// Merges [incoming] calls into [existing], newest first.
///
/// A call already in the list is updated rather than duplicated, and keeps its
/// transcript if the incoming copy doesn't have one. Calls named in an incoming
/// call's `replacesCallIds` are dropped.
List<Map<String, dynamic>> mergeCalls(
  List<Map<String, dynamic>> existing,
  Iterable<Map<String, dynamic>> incoming,
) {
  final byId = {for (final call in existing) call['id']: call};

  for (final raw in incoming) {
    final call = normalizeCall(raw);
    final previous = byId[call['id']];
    if (previous != null && (call['transcript'] as String).isEmpty) {
      call['transcript'] = previous['transcript'];
    }
    byId[call['id']] = call;
  }

  for (final call in incoming) {
    final replaced = call['replacesCallIds'];
    if (replaced is List) replaced.forEach(byId.remove);
  }

  return byId.values.toList()
    ..sort((a, b) {
      final byTime =
          (b['startTime'] as int? ?? 0).compareTo(a['startTime'] as int? ?? 0);
      return byTime != 0
          ? byTime
          : b['id'].toString().compareTo(a['id'].toString());
    });
}

/// The radio aliases and IDs heard during a call, one label per line.
///
/// `sourceList` is not guaranteed to be sorted, and may repeat a radio or omit
/// its ID. Radios with neither an alias nor a usable ID are left out.
List<String> callSourceLabels(
  Map<String, dynamic> call, {
  Map<String, String> aliases = const {},
}) {
  final raw = call['sourceList'];
  if (raw is! List) return const [];

  final sources = <_CallSource>[];
  var order = 0;
  for (final item in raw) {
    if (item is! Map) continue;
    final id = _callSourceId(item['source']);
    final rawAlias = item['otaAlias'];
    final alias = rawAlias is String && rawAlias.trim().isNotEmpty
        ? rawAlias.trim()
        : null;
    if (id == null && alias == null) continue;
    sources.add(_CallSource(
      id: id,
      alias: alias,
      position: _callSourcePosition(item['position']),
      order: order++,
    ));
  }

  sources.sort((a, b) {
    final aPosition = a.position;
    final bPosition = b.position;
    if (aPosition == null && bPosition == null) return a.order - b.order;
    if (aPosition == null) return 1;
    if (bPosition == null) return -1;
    final byPosition = aPosition.compareTo(bPosition);
    return byPosition != 0 ? byPosition : a.order - b.order;
  });

  final byKey = <String, _CallSource>{};
  for (final source in sources) {
    final key = source.id != null ? 'id:${source.id}' : 'alias:${source.alias}';
    final existing = byKey[key];
    if (existing == null) {
      byKey[key] = source;
    } else if (existing.alias == null && source.alias != null) {
      // Keep the first position, but fill in an alias seen on a later entry.
      existing.alias = source.alias;
    }
  }

  return [for (final source in byKey.values) _callSourceLabel(source, aliases)];
}

String _callSourceLabel(_CallSource source, Map<String, String> aliases) {
  final manual =
      source.id == null ? '' : (aliases[source.id] ?? '').trim();
  final names = <String>[];
  if (manual.isNotEmpty) names.add(manual);
  if (source.alias != null && source.alias != manual) {
    names.add(source.alias!);
  }
  final prefix = names.join(' - ');
  if (source.id != null) {
    return prefix.isEmpty ? 'ID ${source.id}' : '$prefix (ID ${source.id})';
  }
  return prefix;
}

class _CallSource {
  final String? id;
  String? alias;
  final double? position;
  final int order;

  _CallSource({
    required this.id,
    required this.alias,
    required this.position,
    required this.order,
  });
}

String? _callSourceId(Object? value) {
  final number = value is num
      ? value.toInt()
      : value is String
          ? int.tryParse(value.trim())
          : null;
  return number != null && number > 0 ? '$number' : null;
}

double? _callSourcePosition(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

/// Builds the playable URL for a call's `audioFile`. The audio host serves
/// files from its root, so the path's leading `audio/` has to be removed.
String audioUrlFor(String audioFile) {
  final path =
      audioFile.startsWith('audio/') ? audioFile.substring(6) : audioFile;
  return '$_audioBaseUrl$path';
}

/// Formats epoch seconds as local time, e.g. `11/2/2026 09:05:03`.
String formatTimestamp(int timestamp) {
  final time = DateTime.fromMillisecondsSinceEpoch(timestamp * 1000);
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return '${time.month}/${time.day}/${time.year} '
      '${twoDigits(time.hour)}:${twoDigits(time.minute)}:${twoDigits(time.second)}';
}

/// Formats a call's length. Times are whole seconds, so a short call can have
/// the same start and end. Returns an empty string if either time is missing.
String formatDuration(int? startTime, int? endTime) {
  if (startTime == null || endTime == null) return '';
  final seconds = endTime - startTime;
  return seconds < 1 ? '<1 Sec' : '$seconds Sec';
}
