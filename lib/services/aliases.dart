import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Where manual alias tables come from. Override at build time with:
/// `--dart-define=ALIAS_BASE_URL=https://example.com`
const aliasBaseUrl = String.fromEnvironment(
  'ALIAS_BASE_URL',
  defaultValue: 'https://clearcut.k5doc.tech',
);

const _cachePrefix = 'systemAliases.v1.';
const _timeout = Duration(seconds: 8);

/// System-level manual aliases, keyed by Clearcut system ID.
class SystemAliases {
  static String get _base {
    final value = aliasBaseUrl.trim();
    return value.endsWith('/') ? value.substring(0, value.length - 1) : value;
  }

  static String _cacheKey(String systemId) => '$_cachePrefix$systemId';

  static Map<String, String> _parse(Object? value) {
    if (value is! Map) return const {};
    final aliases = <String, String>{};
    for (final entry in value.entries) {
      final id = '${entry.key}'.trim();
      final alias = entry.value is String ? (entry.value as String).trim() : '';
      if (RegExp(r'^[1-9]\d*$').hasMatch(id) && alias.isNotEmpty) {
        aliases[id] = alias;
      }
    }
    return aliases;
  }

  /// The last saved table, available immediately when offline.
  static Future<Map<String, String>> cached(String systemId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(_cacheKey(systemId));
      if (stored == null || stored.isEmpty) return const {};
      return _parse(jsonDecode(stored));
    } catch (_) {
      return const {};
    }
  }

  /// Fetches and caches the table. Returns null if the server is unreachable.
  static Future<Map<String, String>?> refresh(String systemId) async {
    try {
      final uri = Uri.parse('$_base/api/aliases').replace(
        queryParameters: {'system': systemId},
      );
      final response = await http.get(uri).timeout(_timeout);
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      if (body is! Map || body['aliases'] is! Map) return null;
      final aliases = _parse(body['aliases']);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey(systemId), jsonEncode(aliases));
      return aliases;
    } catch (error) {
      print('Error fetching aliases: $error');
      return null;
    }
  }
}
