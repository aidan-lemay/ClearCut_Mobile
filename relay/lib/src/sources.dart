import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// The Clearcut API that has call details, including their radio sources.
/// Live stream upload/transcript events do not include `sourceList`.
const _clearcutBase = 'https://clearcutradio.app';
const _sourceTimeout = Duration(seconds: 10);
final _sourceIdPattern = RegExp(r'^[1-9]\d{0,19}$');

/// One radio that transmitted in a call. Either field can be missing.
class CallSource {
  final String? id;
  final String? alias;

  const CallSource({this.id, this.alias});
}

String? _sourceId(Object? value) {
  if (value is int && value > 0) return '$value';
  if (value is String) {
    final trimmed = value.trim();
    if (_sourceIdPattern.hasMatch(trimmed)) return trimmed;
  }
  return null;
}

/// Pulls the IDs and OTA aliases out of a calls API response's `sourceList`.
List<CallSource> callSourcesFromJson(Object? sourceList) {
  if (sourceList is! List) return const [];
  final sources = <CallSource>[];
  final seen = <String>{};
  for (final item in sourceList) {
    if (item is! Map) continue;
    final id = _sourceId(item['source']);
    final rawAlias = item['otaAlias'];
    final alias = rawAlias is String && rawAlias.trim().isNotEmpty
        ? rawAlias.trim()
        : null;
    if (id == null && alias == null) continue;
    final key = '${id ?? ''}|${(alias ?? '').toLowerCase()}';
    if (!seen.add(key)) continue;
    sources.add(CallSource(id: id, alias: alias));
  }
  return sources;
}

/// Looks up one call in Clearcut's calls API and returns its radio sources.
/// Returns null if the call isn't there yet or the request fails.
Future<List<CallSource>?> fetchCallSources(
  String systemId,
  int talkgroupId,
  String callId,
  int? startTime,
) async {
  try {
    final query = <String, String>{
      'system': systemId,
      'talkgroup': '$talkgroupId',
      if (startTime != null) 'after_ts': '${startTime - 1}',
      if (startTime != null) 'before_ts': '${startTime + 2}',
    };
    final url = Uri.parse(
      '$_clearcutBase/api/v1/calls',
    ).replace(queryParameters: query);
    final response = await http.get(url).timeout(_sourceTimeout);
    if (response.statusCode != 200) return null;
    final body = jsonDecode(response.body);
    if (body is! List) return null;
    for (final call in body) {
      if (call is Map && '${call['id']}' == callId) {
        return callSourcesFromJson(call['sourceList']);
      }
    }
    return null;
  } catch (error) {
    print('Could not look up sources for call $callId: $error');
    return null;
  }
}
