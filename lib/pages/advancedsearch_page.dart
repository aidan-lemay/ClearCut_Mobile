import 'dart:convert';

import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/pages/call_card.dart';
import 'package:clearcut_mobile/pages/favorites_sheet.dart';
import 'package:clearcut_mobile/pages/listener_page.dart';
import 'package:clearcut_mobile/services/aliases.dart';
import 'package:clearcut_mobile/services/api.dart';
import 'package:clearcut_mobile/services/audio_files.dart';
import 'package:clearcut_mobile/services/call_utils.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

enum _SortOrder { newest, oldest }

/// The epoch-second range `[start, end)` to request for the picked times.
///
/// A picked end covers its whole minute: the API's `before_ts` is exclusive,
/// so the end is advanced by a minute. Without either time the range is the
/// last day; without a start it is the day before the end.
({int start, int end}) searchRange(
    DateTime? start, DateTime? end, DateTime now) {
  if (start == null && end == null) {
    final endSeconds = now.millisecondsSinceEpoch ~/ 1000;
    return (start: endSeconds - 24 * 60 * 60, end: endSeconds);
  }

  final endAt = end ?? now;
  final startAt = start ?? endAt.subtract(const Duration(days: 1));
  if (startAt.isAfter(endAt)) {
    throw ArgumentError('The start time is after the end time.');
  }

  final startSeconds = startAt.millisecondsSinceEpoch ~/ 1000;
  final endSeconds = end == null
      ? endAt.millisecondsSinceEpoch ~/ 1000
      : endAt.millisecondsSinceEpoch ~/ 1000 + 60;
  if (startSeconds >= endSeconds) {
    throw ArgumentError('The time range is empty.');
  }
  return (start: startSeconds, end: endSeconds);
}

class AdvancedSearch extends StatefulWidget {
  /// Where downloaded call audio is saved.
  final AudioFiles audioFiles;

  const AdvancedSearch({super.key, this.audioFiles = const DeviceAudioFiles()});

  @override
  State<AdvancedSearch> createState() => _AdvancedSearchState();
}

class _AdvancedSearchState extends State<AdvancedSearch> with CallActionsMixin {
  // The API returns at most a few hundred calls per request, so a search
  // fetches a bounded number of pages at a time, like the call list does.
  static const _pageLimit = 12;

  String? _systemId;
  String? _activeSystemId;
  final _selected = <int, Map<String, dynamic>>{};
  final _searchController = TextEditingController();
  final _keyword = TextEditingController();
  DateTime? _start;
  DateTime? _end;

  bool _loading = false;
  bool _loadingMore = false;
  bool _showParameters = true;
  _SortOrder _sortOrder = _SortOrder.newest;
  bool _reachedRangeStart = false;
  int? _rangeStart;
  int? _nextBefore;
  String _activeTalkgroups = '';
  String _activeKeyword = '';
  String? _progress;
  String? _error;
  final _results = <Map<String, dynamic>>[];

  /// Changes on every new search, so a late response from an old one is ignored.
  int _request = 0;

  List<Map<String, dynamic>> _talkgroups = [];
  bool _tgLoading = false;
  final _aliasesBySystem = <String, Map<String, String>>{};

  bool get _busy => _loading || _loadingMore;

  List<Map<String, dynamic>> get _visibleResults {
    final matches = _activeKeyword.isEmpty
        ? [..._results]
        : [
            for (final call in _results)
              if ((call['transcript'] as String).contains(_activeKeyword)) call
          ];
    int time(Map<String, dynamic> call) => call['startTime'] as int? ?? 0;
    matches.sort((a, b) {
      final byTime = _sortOrder == _SortOrder.newest
          ? time(b).compareTo(time(a))
          : time(a).compareTo(time(b));
      if (byTime != 0) return byTime;
      return _sortOrder == _SortOrder.newest
          ? '${b['id']}'.compareTo('${a['id']}')
          : '${a['id']}'.compareTo('${b['id']}');
    });
    return matches;
  }

  @override
  String get callSystemId => _activeSystemId ?? _systemId ?? '';

  @override
  AudioFiles get callAudioFiles => widget.audioFiles;

  @override
  Future<void> onTranscribed(String callId) async {
    await _search();
  }

  Future<void> _loadAliases(String systemId) async {
    final cached = await SystemAliases.cached(systemId);
    if (!mounted) return;
    setState(() => _aliasesBySystem[systemId] = cached);
    final fresh = await SystemAliases.refresh(systemId);
    if (mounted && fresh != null) {
      setState(() => _aliasesBySystem[systemId] = fresh);
    }
  }

  Future<void> _loadTalkgroups() async {
    final id = _systemId;
    if (id == null) return;
    setState(() => _tgLoading = true);
    try {
      final tgs = await context.read<MyAppState>().fetchTalkgroups(id);
      if (!mounted || _systemId != id) return;
      setState(() {
        _talkgroups = tgs.cast<Map<String, dynamic>>();
        _tgLoading = false;
      });
    } catch (_) {
      if (!mounted || _systemId != id) return;
      setState(() => _tgLoading = false);
    }
  }

  /// Clears results for the old query, and makes any pending request ignore
  /// its response.
  void _resetSearch() {
    _request++;
    _loading = false;
    _loadingMore = false;
    _reachedRangeStart = false;
    _rangeStart = null;
    _nextBefore = null;
    _activeKeyword = '';
    _progress = null;
    _error = null;
    _results.clear();
  }

  void _chooseSystem(Map<String, dynamic> system) {
    final id = system['id'] as String?;
    if (id == null || id == _systemId) return;
    setState(() {
      _systemId = id;
      _selected.clear();
      _talkgroups = [];
      _tgLoading = false;
      _resetSearch();
    });
    _loadTalkgroups();
  }

  Future<void> _pickFavorite(List<Map<String, dynamic>> favorites) async {
    final systemNames = <String, String>{
      for (final system in context.read<MyAppState>().allSystems)
        system['id'] as String: system['name'] as String
    };
    final favorite = await showFavoritesSheet(
      context,
      favorites: favorites,
      systemNames: systemNames,
    );
    if (favorite == null || !mounted) return;
    _chooseFavorite(favorite);
  }

  /// Selects a favorite's system and talkgroups, whichever system it's from.
  void _chooseFavorite(Map<String, dynamic> favorite) {
    final systemId = favorite['systemId'];
    final talkgroups = favorite['talkgroups'];
    if (systemId is! String || talkgroups is! List) return;
    setState(() {
      _systemId = systemId;
      _selected.clear();
      for (final tg in talkgroups) {
        if (tg is Map && tg['id'] is int) {
          _selected[tg['id'] as int] = {'id': tg['id'], 'name': tg['name']};
        }
      }
      _talkgroups = [];
      _tgLoading = false;
      _resetSearch();
    });
    _loadTalkgroups();
  }

  Future<void> _pickDate(bool isStart) async {
    final current = isStart ? _start : _end;
    final date = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (date == null || !mounted) return;

    final initialTime = current != null
        ? TimeOfDay.fromDateTime(current)
        : isStart
            ? const TimeOfDay(hour: 0, minute: 0)
            : const TimeOfDay(hour: 23, minute: 59);
    final time = await showTimePicker(
      context: context,
      initialTime: initialTime,
    );
    if (!mounted) return;

    final hour = time?.hour ?? initialTime.hour;
    final minute = time?.minute ?? initialTime.minute;
    setState(() {
      final picked = DateTime(date.year, date.month, date.day, hour, minute);
      if (isStart) {
        _start = picked;
      } else {
        _end = picked;
      }
      _resetSearch();
    });
  }

  Future<void> _search() async {
    if (_systemId == null || _selected.isEmpty) {
      setState(() => _error = 'Choose a system and at least one talkgroup.');
      return;
    }
    final ({int start, int end}) range;
    try {
      range = searchRange(_start, _end, DateTime.now());
    } on ArgumentError {
      setState(() => _error = 'The start time must be before the end time.');
      return;
    }

    final request = ++_request;
    setState(() {
      _showParameters = false;
      _loading = true;
      _loadingMore = false;
      _error = null;
      _progress = null;
      _reachedRangeStart = false;
      _rangeStart = range.start;
      _nextBefore = range.end;
      _activeSystemId = _systemId;
      _activeTalkgroups = _selected.keys.join(',');
      _activeKeyword = _keyword.text.trim().toLowerCase();
      _results.clear();
    });
    _loadAliases(_activeSystemId!);
    await _loadPages(request);
    if (!mounted || request != _request) return;
    setState(() => _loading = false);
  }

  Future<void> _loadMore() async {
    if (_busy || _reachedRangeStart) return;
    final request = ++_request;
    setState(() {
      _loadingMore = true;
      _error = null;
    });
    await _loadPages(request);
    if (!mounted || request != _request) return;
    setState(() => _loadingMore = false);
  }

  /// Fetches up to [_pageLimit] pages, from the newest end of the range back.
  Future<void> _loadPages(int request) async {
    final systemId = _systemId;
    final rangeStart = _rangeStart;
    final firstBefore = _nextBefore;
    if (systemId == null || rangeStart == null || firstBefore == null) return;
    var cursor = firstBefore;

    try {
      var pages = 0;
      while (mounted &&
          request == _request &&
          pages < _pageLimit &&
          cursor > rangeStart &&
          !_reachedRangeStart) {
        pages++;
        final calls = await _fetchPage(systemId, cursor, rangeStart);
        if (!mounted || request != _request) return;
        if (calls.isEmpty) {
          setState(() => _reachedRangeStart = true);
          break;
        }

        final oldest = calls
            .map((call) => call['startTime'] as int?)
            .whereType<int>()
            .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
        setState(() {
          _results.addAll(calls);
          _nextBefore = oldest ?? cursor;
          if (oldest == null || oldest <= rangeStart) {
            _reachedRangeStart = true;
          }
          if (oldest != null) {
            _progress = 'Searched back to ${formatTimestamp(oldest)}';
          }
        });
        if (_reachedRangeStart) break;
        if (oldest == null || oldest >= cursor) {
          // No start times, or the page didn't move back: stop rather than
          // asking for the same calls forever.
          setState(() => _reachedRangeStart = true);
          break;
        }
        cursor = oldest;
      }
    } catch (error) {
      print('Error searching calls: $error');
      if (mounted && request == _request) {
        setState(() => _error = "Couldn't search calls.");
      }
    }
  }

  Future<List<Map<String, dynamic>>> _fetchPage(
      String systemId, int before, int after) async {
    final uri = Uri.parse('https://clearcutradio.app/api/v1/calls').replace(
      queryParameters: {
        'system': systemId,
        'talkgroup': _activeTalkgroups,
        'before_ts': '$before',
        'after_ts': '$after',
      },
    );
    final response = await http.get(uri).timeout(apiTimeout);
    if (response.statusCode != 200) {
      throw http.ClientException('Calls returned ${response.statusCode}');
    }
    final list =
        (jsonDecode(response.body) as List).cast<Map<String, dynamic>>();
    return [for (final call in list) normalizeCall(call)];
  }

  @override
  void dispose() {
    disposeCallActions();
    _searchController.dispose();
    _keyword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<MyAppState>();
    final systems = [...appState.allSystems];
    if (_systemId != null && !systems.any((s) => s['id'] == _systemId)) {
      systems.add({'id': _systemId, 'name': _systemId});
    }
    final theme = Theme.of(context);
    final query = _searchController.text.trim().toLowerCase();
    final filteredTgs = _talkgroups.where((tg) {
      if (query.isEmpty) return true;
      return (tg['name'] as String? ?? '').toLowerCase().contains(query) ||
          (tg['description'] as String? ?? '').toLowerCase().contains(query);
    }).toList();
    final results = _visibleResults;

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildParametersHeader(systems),
                if (_showParameters) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: _systemId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'System',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final system in systems)
                        DropdownMenuItem(
                          value: system['id'] as String,
                          child: Text(system['name'] as String,
                              overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (id) {
                            if (id == null) return;
                            _chooseSystem(
                                systems.firstWhere((s) => s['id'] == id));
                          },
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _pickFavorite(
                              context.read<MyAppState>().favorites),
                      icon: Icon(Icons.favorite, size: 18),
                      label: Text('Choose from favorites'),
                    ),
                  ),
                  if (_systemId != null) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text('Talkgroups (${_selected.length} chosen)',
                              style: theme.textTheme.titleSmall),
                        ),
                        if (_selected.isNotEmpty)
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                      _selected.clear();
                                      _resetSearch();
                                    }),
                            child: Text('Clear'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _searchController,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Search talkgroups',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_tgLoading)
                      const Center(child: CircularProgressIndicator())
                    else
                      SizedBox(
                        height: 120,
                        child: ListView(
                          children: [
                            for (final tg in filteredTgs)
                              CheckboxListTile(
                                value: _selected.containsKey(tg['id']),
                                title: Text(tg['name'] as String),
                                onChanged: _busy
                                    ? null
                                    : (v) {
                                        setState(() {
                                          _resetSearch();
                                          if (v == true) {
                                            _selected[tg['id']] = {
                                              'id': tg['id'],
                                              'name': tg['name']
                                            };
                                          } else {
                                            _selected.remove(tg['id']);
                                          }
                                        });
                                      },
                              ),
                          ],
                        ),
                      ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed: () => _pickDate(true),
                          child: Text(
                              _start == null ? 'Start' : _formatBound(_start!)),
                        ),
                      ),
                      Expanded(
                        child: TextButton(
                          onPressed: () => _pickDate(false),
                          child:
                              Text(_end == null ? 'End' : _formatBound(_end!)),
                        ),
                      ),
                    ],
                  ),
                  TextField(
                    controller: _keyword,
                    onChanged: (_) {
                      if (_results.isNotEmpty || _error != null) {
                        setState(_resetSearch);
                      }
                    },
                    decoration: const InputDecoration(hintText: 'Keyword'),
                  ),
                  const SizedBox(height: 8),
                  ElevatedButton(
                    onPressed: _busy ? null : _search,
                    child: Text(_busy ? 'Searching...' : 'Search'),
                  ),
                ],
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          sliver: SliverToBoxAdapter(child: _buildStatus(theme)),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          sliver: SliverList.builder(
            itemCount: results.length,
            itemBuilder: (context, index) => _buildResult(results[index]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: SliverToBoxAdapter(child: _buildFooter()),
        ),
      ],
    );
  }

  String _formatBound(DateTime time) {
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Widget _buildParametersHeader(List<Map<String, dynamic>> systems) {
    final system = _systemId == null
        ? null
        : systems.firstWhere((s) => s['id'] == _systemId,
            orElse: () => {'name': _systemId});
    final summary = [
      if (system != null) system['name'] as String,
      if (_selected.isNotEmpty)
        '${_selected.length} talkgroup${_selected.length == 1 ? '' : 's'}',
    ].join(' · ');

    return InkWell(
      onTap: () => setState(() => _showParameters = !_showParameters),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Search parameters',
                      style: Theme.of(context).textTheme.titleSmall),
                  if (!_showParameters && summary.isNotEmpty)
                    Text(summary,
                        style:
                            const TextStyle(fontSize: 12, color: Colors.grey)),
                ],
              ),
            ),
            Icon(_showParameters ? Icons.expand_less : Icons.expand_more),
          ],
        ),
      ),
    );
  }

  Widget _buildSortButton() {
    final label =
        _sortOrder == _SortOrder.newest ? 'Newest first' : 'Oldest first';
    return PopupMenuButton<_SortOrder>(
      tooltip: 'Sort results',
      initialValue: _sortOrder,
      onSelected: (value) => setState(() => _sortOrder = value),
      itemBuilder: (context) => [
        PopupMenuItem(value: _SortOrder.newest, child: Text('Newest first')),
        PopupMenuItem(value: _SortOrder.oldest, child: Text('Oldest first')),
      ],
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sort, size: 18),
            const SizedBox(width: 4),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Widget _buildStatus(ThemeData theme) {
    final results = _visibleResults;
    final children = <Widget>[
      if (_busy)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: LinearProgressIndicator(),
        ),
      if (_progress != null)
        Text(_progress!,
            style: const TextStyle(fontSize: 12, color: Colors.grey)),
      if (!_busy && _error == null && _results.isEmpty && _reachedRangeStart)
        const Text('No calls found in that range.'),
      if (!_busy && _results.isNotEmpty)
        Row(
          children: [
            Expanded(
              child: Text(
                  '${results.length} ${results.length == 1 ? 'call' : 'calls'}'
                  '${_activeKeyword.isEmpty ? '' : ' matching "$_activeKeyword"'}'),
            ),
            _buildSortButton(),
          ],
        ),
      if (!_busy && _results.isNotEmpty && results.isEmpty)
        Text('No calls match "$_activeKeyword".'),
      if (!_busy && _results.isNotEmpty && _reachedRangeStart)
        const Text('End of the selected range.',
            style: TextStyle(fontSize: 12, color: Colors.grey)),
      if (_error != null)
        Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
      if (!_busy && _error != null && _results.isEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(onPressed: _search, child: const Text('Try Again')),
        ),
    ];
    if (children.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final child in children)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: child,
            ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    if (_busy || _results.isEmpty || _reachedRangeStart) {
      return const SizedBox.shrink();
    }
    return Center(
      child: ElevatedButton(
        onPressed: _loadMore,
        child: const Text('Search Older Calls'),
      ),
    );
  }

  void _openResultInTimeline(Map<String, dynamic> call) {
    final talkgroupId = call['talkgroup'] as int?;
    final callId = call['id']?.toString();
    final systemId = _activeSystemId;
    if (callId == null || callId.isEmpty || systemId == null) return;
    final selectedTalkgroup = talkgroupId == null
        ? (_selected.values.isEmpty ? null : _selected.values.first)
        : _selected[talkgroupId];
    if (selectedTalkgroup == null) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (context) => ListenerPage(
        selectedTalkgroups: [selectedTalkgroup],
        currentSystem: systemId,
        highlightCallId: callId,
        highlightStartTime: call['startTime'] as int?,
      ),
    ));
  }

  @override
  bool get canOpenInTimeline => true;

  @override
  void openCallInTimeline(Map<String, dynamic> call) => _openResultInTimeline(call);

  Widget _buildResult(Map<String, dynamic> call) {
    final talkgroupId = call['talkgroup'] as int?;
    final talkgroup = talkgroupId == null
        ? 'Unknown talkgroup'
        : (_selected[talkgroupId]?['name'] ?? 'Talkgroup $talkgroupId');
    final callId = call['id'] as String?;
    final systemId = _activeSystemId;

    return CallCard(
      call: call,
      talkgroupName: talkgroup,
      aliases: _aliasesBySystem[_activeSystemId] ?? const {},
      isPlaying: callId != null && playingCallId == callId,
      isTranscribing: callId != null && transcribingCalls.contains(callId),
      onPlay: () => togglePlayback(call),
      onTranscribe: () {
        if (callId != null) transcribeCall(callId);
      },
      onLongPress: () => showCallActions(call),
      onTap: callId != null && systemId != null
          ? () => _openResultInTimeline(call)
          : null,
    );
  }
}
