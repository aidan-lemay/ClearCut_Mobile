/// Notification rules, as sent by the app, and how calls are matched to them.
library;

import 'sources.dart';

enum RuleMode {
  /// Every call, and again with its transcript when one arrives.
  all,

  /// Every transcript.
  transcripts,

  /// Transcripts containing one of the rule's keywords.
  keywords,
}

final _systemIdPattern = RegExp(r'^[A-Za-z0-9._-]{1,100}$');

const maxRulesPerDevice = 50;
const maxTalkgroupsPerRule = 1000;
const maxKeywordsPerRule = 50;
const maxSourcesPerRule = 100;
const maxSourceAliasLength = 100;

final _sourceIdPattern = RegExp(r'^[1-9]\d{0,19}$');

/// A radio to filter on. [id] is the source ID, [alias] is an OTA alias from
/// the call or a manual alias resolved by the editor.
class RuleSource {
  final String? id;
  final String? alias;

  const RuleSource({this.id, this.alias});

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    if (alias != null) 'alias': alias,
  };
}

/// Each system is a separate Clearcut connection, so this keeps one phone
/// from opening dozens.
const maxSystemsPerDevice = 10;

class Rule {
  final String id;
  final String name;
  final bool enabled;
  final String systemId;

  /// Talkgroup ID to name. Upload events carry only the ID, so names come
  /// from here.
  final Map<int, String> talkgroups;
  final RuleMode mode;
  final List<String> keywords;
  final bool keywordRegex;
  final List<RuleSource> sources;
  final List<RegExp> _patterns;

  Rule({
    required this.id,
    required this.name,
    required this.enabled,
    required this.systemId,
    required this.talkgroups,
    required this.mode,
    required this.keywords,
    this.keywordRegex = false,
    this.sources = const [],
  }) : _patterns = [
         for (final keyword in keywords)
           keywordRegex
               ? regexKeywordPattern(keyword)
               : keywordPattern(keyword),
       ];

  /// Parses and checks a rule from the app. Throws [FormatException] with a
  /// message the app can show.
  factory Rule.fromJson(Object? json) {
    if (json is! Map) throw FormatException('A rule must be an object.');
    String text(String field, int maxLength) {
      final value = json[field];
      if (value is! String || value.length > maxLength) {
        throw FormatException(
          'Rule $field must be text of at most '
          '$maxLength characters.',
        );
      }
      return value;
    }

    final id = text('id', 100);
    final name = text('name', 100);
    final systemId = text('systemId', 100);
    if (!_systemIdPattern.hasMatch(systemId)) {
      throw FormatException('Rule "$name" has an invalid system ID.');
    }

    final enabled = json['enabled'];
    if (enabled is! bool) {
      throw FormatException('Rule "$name" needs enabled set to true or false.');
    }

    final mode = RuleMode.values.asNameMap()[json['mode']];
    if (mode == null) {
      throw FormatException('Rule "$name" has an unknown mode.');
    }

    final rawTalkgroups = json['talkgroups'];
    if (rawTalkgroups is! List ||
        rawTalkgroups.isEmpty ||
        rawTalkgroups.length > maxTalkgroupsPerRule) {
      throw FormatException(
        'Rule "$name" needs 1 to $maxTalkgroupsPerRule '
        'talkgroups.',
      );
    }
    final talkgroups = <int, String>{};
    for (final tg in rawTalkgroups) {
      if (tg is! Map || tg['id'] is! int) {
        throw FormatException('Rule "$name" has an invalid talkgroup.');
      }
      final tgName = tg['name'];
      talkgroups[tg['id']] = tgName is String && tgName.length <= 200
          ? tgName
          : 'Talkgroup ${tg['id']}';
    }

    final rawRegex = json['keywordRegex'] ?? false;
    if (rawRegex is! bool) {
      throw FormatException(
        'Rule "$name" needs keywordRegex set to true or false.',
      );
    }
    final keywordRegex = rawRegex;

    final rawKeywords = json['keywords'] ?? [];
    if (rawKeywords is! List || rawKeywords.length > maxKeywordsPerRule) {
      throw FormatException(
        'Rule "$name" can have at most '
        '$maxKeywordsPerRule keywords.',
      );
    }
    final keywords = <String>[];
    for (final keyword in rawKeywords) {
      if (keyword is! String || keyword.length > 100) {
        throw FormatException('Rule "$name" has an invalid keyword.');
      }
      final trimmed = keyword.trim();
      if (keywordRegex) {
        if (trimmed.isEmpty) continue;
        try {
          regexKeywordPattern(trimmed);
        } on FormatException {
          throw FormatException(
            'Rule "$name" has an invalid regular expression "$trimmed".',
          );
        }
        keywords.add(trimmed);
      } else if (trimmed.replaceAll('*', '').isNotEmpty) {
        keywords.add(trimmed);
      }
    }
    if (mode == RuleMode.keywords && keywords.isEmpty) {
      throw FormatException('Rule "$name" needs at least one keyword.');
    }

    final rawSources = json['sources'] ?? [];
    if (rawSources is! List || rawSources.length > maxSourcesPerRule) {
      throw FormatException(
        'Rule "$name" can have at most $maxSourcesPerRule radio sources.',
      );
    }
    final sources = <RuleSource>[];
    final seenSources = <String>{};
    for (final raw in rawSources) {
      if (raw is! Map) {
        throw FormatException('Rule "$name" has an invalid radio source.');
      }
      String? sourceId;
      final rawId = raw['id'];
      if (rawId != null && rawId != '') {
        if (rawId is int && rawId > 0) {
          sourceId = '$rawId';
        } else if (rawId is String && _sourceIdPattern.hasMatch(rawId.trim())) {
          sourceId = rawId.trim();
        } else {
          throw FormatException('Rule "$name" has an invalid radio ID.');
        }
      }
      String? alias;
      final rawAlias = raw['alias'];
      if (rawAlias != null) {
        if (rawAlias is! String || rawAlias.length > maxSourceAliasLength) {
          throw FormatException('Rule "$name" has an invalid radio alias.');
        }
        final trimmed = rawAlias.trim();
        if (trimmed.isNotEmpty) alias = trimmed;
      }
      if (sourceId == null && alias == null) continue;
      final key = '${sourceId ?? ''}|${(alias ?? '').toLowerCase()}';
      if (!seenSources.add(key)) continue;
      sources.add(RuleSource(id: sourceId, alias: alias));
    }

    return Rule(
      id: id,
      name: name,
      enabled: enabled,
      systemId: systemId,
      talkgroups: talkgroups,
      mode: mode,
      keywords: keywords,
      keywordRegex: keywordRegex,
      sources: sources,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'systemId': systemId,
    'talkgroups': [
      for (final entry in talkgroups.entries)
        {'id': entry.key, 'name': entry.value},
    ],
    'mode': mode.name,
    'keywords': keywords,
    'keywordRegex': keywordRegex,
    'sources': [for (final source in sources) source.toJson()],
  };

  bool watches(String system, int talkgroup) =>
      enabled && system == systemId && talkgroups.containsKey(talkgroup);

  /// Whether this rule's radio filter accepts [callSources]. A rule with no
  /// sources accepts any radio.
  bool matchesSources(List<CallSource> callSources) {
    if (sources.isEmpty) return true;
    for (final wanted in sources) {
      for (final actual in callSources) {
        if (wanted.id != null && actual.id == wanted.id) return true;
        if (wanted.alias != null &&
            actual.alias != null &&
            wanted.alias!.toLowerCase() == actual.alias!.toLowerCase()) {
          return true;
        }
      }
    }
    return false;
  }

  /// The keywords found in [text], in the rule's order.
  List<String> matchingKeywords(String text) => [
    for (var i = 0; i < keywords.length; i++)
      if (_patterns[i].hasMatch(text)) keywords[i],
  ];
}

/// Compiles a keyword as a case-insensitive, Unicode regular expression.
RegExp regexKeywordPattern(String keyword) =>
    RegExp(keyword, caseSensitive: false, unicode: true);

/// Matches [keyword] as whole words, ignoring case, so "fire" matches
/// "Fire!" but not "firearm". A trailing `*` matches any ending instead, so
/// "fire*" matches both. Runs of spaces in a phrase match any whitespace.
RegExp keywordPattern(String keyword) {
  var core = keyword.trim();
  final prefix = core.endsWith('*');
  core = core.replaceAll('*', '').trim();
  final escaped = core.split(RegExp(r'\s+')).map(RegExp.escape).join(r'\s+');
  final end = prefix ? '' : r'(?![\p{L}\p{N}])';
  return RegExp(
    '(?<![\\p{L}\\p{N}])$escaped$end',
    caseSensitive: false,
    unicode: true,
  );
}
