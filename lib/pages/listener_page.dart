import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/pages/call_card.dart';
import 'package:clearcut_mobile/pages/favorites_page.dart';
import 'package:clearcut_mobile/services/aliases.dart';
import 'package:clearcut_mobile/services/api.dart';
import 'package:clearcut_mobile/services/audio_files.dart';
import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:math' as math;
import '../services/call_utils.dart';
import '../services/sse_service.dart';

class ListenerPage extends StatefulWidget {
  final List<dynamic> selectedTalkgroups;
  final String currentSystem;

  /// A call to mark, such as the one a notification was about. If it's older
  /// than the newest page of calls, older pages are loaded until it's found,
  /// and the list scrolls to it.
  final String? highlightCallId;

  /// When [highlightCallId] started, in epoch seconds, so the search for it
  /// can stop once the list is older than that. Optional.
  final int? highlightStartTime;

  /// Where downloaded call audio is saved.
  final AudioFiles audioFiles;

  ListenerPage({
    required this.selectedTalkgroups,
    required this.currentSystem,
    this.highlightCallId,
    this.highlightStartTime,
    this.audioFiles = const DeviceAudioFiles(),
  });

  @override
  State<ListenerPage> createState() => _ListenerPageState();
}

class _ListenerPageState extends State<ListenerPage>
    with WidgetsBindingObserver, CallActionsMixin {
  List<Map<String, dynamic>> callData = [];
  bool isLoading = true;
  bool isLoadingMore = false;
  bool hasMoreCalls = true;
  bool loadFailed = false;
  bool loadMoreFailed = false;
  bool showFavorites = false;
  String transcriptQuery = '';
  Map<String, String> _aliases = const {};

  /// Whether calls arriving on the live stream play as they come in.
  bool autoPlay = false;

  /// Whether the selected talkgroups, search, and auto-play controls are hidden.
  bool _controlsCollapsed = false;

  // Set once the user changes the switch, so a slow preference read can't
  // overwrite their choice.
  bool _autoPlayTouched = false;

  static const _autoPlayKey = 'autoPlayNewCalls';
  static const _controlsCollapsedKey = 'listenerControlsCollapsed';

  // The API has no search, so searching means paging back through history and
  // filtering here. This caps how many pages a search fetches by itself.
  static const _searchPageLimit = 12;
  int _searchPagesLeft = _searchPageLimit;

  // How close to the end of the list, in pixels, to start loading older calls.
  static const _loadMoreThreshold = 800.0;

  // How many older pages to load looking for the highlighted call, for a
  // notification without a start time, or one for a call that's gone.
  static const _revealPageLimit = 20;

  // While true, older calls are loaded by the search for the highlighted
  // call rather than by scrolling.
  bool _revealing = false;

  /// The call currently highlighted and scrolled to. A notification opens
  /// with one set; "Open in Timeline" and tapping a call change it.
  String? _focusedCallId;
  int? _focusedStartTime;

  // Set when the user drags the list, which stops the search for the
  // highlighted call: they've taken over.
  bool _userScrolled = false;

  final _highlightKey = GlobalKey();

  final _scrollController = ScrollController();
  final _searchController = TextEditingController();
  late final SSEService _sseService;

  String get _callsUrl {
    final talkgroupIds =
        widget.selectedTalkgroups.map((tg) => tg['id']).join(',');
    return 'https://clearcutradio.app/api/v1/calls?system=${widget.currentSystem}&talkgroup=$talkgroupIds';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_loadMoreIfNeeded);

    _sseService = SSEService(
      systemName: widget.currentSystem,
      talkgroupIds: widget.selectedTalkgroups.map((tg) => tg['id']).toList(),
      onEvent: _handleStreamEvent,
      onReconnected: fetchLatestCalls,
    );

    _focusedCallId = widget.highlightCallId;
    _focusedStartTime = widget.highlightStartTime;
    _revealing = _focusedCallId != null;
    fetchLatestCalls().then((_) => _revealHighlightedCall());
    _loadAutoPlay();
    _loadControlsCollapsed();
    _loadAliases();
    _sseService.start();
  }

  Future<void> _loadAliases() async {
    final cached = await SystemAliases.cached(widget.currentSystem);
    if (mounted && cached.isNotEmpty) {
      setState(() => _aliases = cached);
    }
    final fresh = await SystemAliases.refresh(widget.currentSystem);
    if (mounted && fresh != null) {
      setState(() => _aliases = fresh);
    }
  }

  Future<void> _loadAutoPlay() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getBool(_autoPlayKey) ?? false;
      if (mounted && !_autoPlayTouched && stored != autoPlay) {
        setState(() => autoPlay = stored);
      }
    } catch (error) {
      print('Error loading auto-play setting: $error');
    }
  }

  Future<void> _setAutoPlay(bool value) async {
    _autoPlayTouched = true;
    setState(() => autoPlay = value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_autoPlayKey, value);
    } catch (error) {
      print('Error saving auto-play setting: $error');
    }
  }

  Future<void> _loadControlsCollapsed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getBool(_controlsCollapsedKey) ?? false;
      if (mounted && stored != _controlsCollapsed) {
        setState(() => _controlsCollapsed = stored);
      }
    } catch (error) {
      print('Error loading listener controls setting: $error');
    }
  }

  Future<void> _setControlsCollapsed(bool value) async {
    setState(() => _controlsCollapsed = value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_controlsCollapsedKey, value);
    } catch (error) {
      print('Error saving listener controls setting: $error');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sseService.stop();
    _scrollController.dispose();
    _searchController.dispose();
    disposeCallActions();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Also re-fetches calls, via onReconnected, once the stream is back up.
      _sseService.reconnectNow();
    }
  }

  Future<List<Map<String, dynamic>>> _getCalls(String url) async {
    final response = await http.get(Uri.parse(url)).timeout(apiTimeout);
    if (response.statusCode != 200) {
      throw http.ClientException('Calls returned ${response.statusCode}');
    }
    return (json.decode(response.body) as List).cast<Map<String, dynamic>>();
  }

  /// Merges the newest page of calls into the list, keeping any older pages
  /// already loaded. Returns false if the request failed.
  Future<bool> fetchLatestCalls() async {
    // Noted now, as live calls can arrive while this request is in flight.
    final newestKnown =
        callData.isEmpty ? null : callData.first['startTime'] as int?;

    try {
      final latest = await _getCalls(_callsUrl);
      if (!mounted) return false;

      // After a long gap the newest page may not reach back to what's loaded.
      // Older pages are found from the end of the list, so keeping them would
      // leave calls missing in the middle; start again from the newest instead.
      final oldestLatest =
          latest.isEmpty ? null : latest.last['startTime'] as int?;
      final hasGap = newestKnown != null &&
          oldestLatest != null &&
          oldestLatest > newestKnown;

      setState(() {
        if (hasGap) {
          callData = [];
          hasMoreCalls = true;
        }
        callData = mergeCalls(callData, latest);
        isLoading = false;
        loadFailed = false;
      });
      return true;
    } catch (error) {
      print('Error fetching calls: $error');
      if (mounted) {
        setState(() {
          isLoading = false;
          loadFailed = callData.isEmpty;
        });
      }
      return false;
    }
  }

  /// Returns false if no calls were fetched.
  Future<bool> fetchMoreCalls() async {
    if (isLoadingMore || callData.isEmpty) return false;

    setState(() {
      isLoadingMore = true;
      loadMoreFailed = false;
    });

    try {
      final lastTimestamp = callData.last['startTime'];
      final older = await _getCalls('$_callsUrl&before_ts=$lastTimestamp');
      if (!mounted) return false;
      setState(() {
        final previousCount = callData.length;
        callData = mergeCalls(callData, older);
        hasMoreCalls = callData.length > previousCount;
      });
      return true;
    } catch (error) {
      print('Error fetching more calls: $error');
      if (mounted) {
        setState(() {
          loadMoreFailed = true;
        });
      }
      showMessage("Couldn't load more calls.");
      return false;
    } finally {
      if (mounted) {
        setState(() {
          isLoadingMore = false;
        });
      }
    }
  }

  /// Fetches older calls when the list is nearly scrolled to the end, or when
  /// it's too short to scroll at all. After a failure, this waits for a tap.
  void _loadMoreIfNeeded() {
    if (!mounted ||
        _revealing ||
        isLoading ||
        isLoadingMore ||
        loadFailed ||
        loadMoreFailed ||
        showFavorites ||
        !hasMoreCalls ||
        callData.isEmpty ||
        !_scrollController.hasClients ||
        _scrollController.position.extentAfter > _loadMoreThreshold) {
      return;
    }

    if (transcriptQuery.isNotEmpty) {
      if (_searchPagesLeft <= 0) return;
      _searchPagesLeft--;
    }
    fetchMoreCalls();
  }

  bool _isHighlighted(Map<String, dynamic> call) {
    final highlight = _focusedCallId;
    if (highlight == null) return false;
    final id = call['id']?.toString();
    final replaced = call['replacesCallIds'];
    return id == highlight ||
        (replaced is List &&
            replaced.any((replacement) => replacement.toString() == highlight));
  }

  /// Highlights [call] and brings it into view in the current stream.
  Future<void> _focusCall(Map<String, dynamic> call) async {
    final id = call['id']?.toString().trim();
    if (id == null || id.isEmpty) return;
    if (transcriptQuery.isNotEmpty) _searchController.clear();
    setState(() {
      // Leave any transcript search so the call is shown with the rest of
      // the stream for context.
      transcriptQuery = '';
      _searchPagesLeft = _searchPageLimit;
      _focusedCallId = id;
      _focusedStartTime = call['startTime'] as int?;
      _userScrolled = false;
    });
    await _scrollToHighlightedCall();
  }

  @override
  bool get canOpenInTimeline => true;

  @override
  void openCallInTimeline(Map<String, dynamic> call) {
    _focusCall(call);
  }

  /// Loads older calls until the highlighted one is in the list, then
  /// scrolls to it. Gives up once the list is older than the call, or after
  /// [_revealPageLimit] pages, and stops quietly if the user scrolls.
  Future<void> _revealHighlightedCall() async {
    if (!_revealing) return;
    try {
      final startTime = _focusedStartTime;
      var pages = 0;
      while (mounted && !_userScrolled && !callData.any(_isHighlighted)) {
        if (callData.isEmpty) return; // Nothing loaded, or the load failed.
        final oldest = callData.last['startTime'] as int?;
        final isPastIt =
            startTime != null && oldest != null && oldest < startTime;
        if (isPastIt || !hasMoreCalls || pages >= _revealPageLimit) {
          showMessage("Couldn't find the call from that notification.");
          return;
        }
        pages++;
        if (!await fetchMoreCalls()) return;
      }
      if (mounted && !_userScrolled) await _scrollToHighlightedCall();
    } finally {
      if (mounted) setState(() => _revealing = false);
    }
  }

  /// The list only builds the cards near the screen, so this steps down it a
  /// screen at a time until the highlighted card is built, then brings it
  /// into view.
  Future<void> _scrollToHighlightedCall() async {
    await WidgetsBinding.instance.endOfFrame;
    var restarted = false;
    for (var step = 0; step < 500 && mounted && !_userScrolled; step++) {
      final card = _highlightKey.currentContext;
      if (card != null) {
        if (!card.mounted) return;
        await Scrollable.ensureVisible(
          card,
          alignment: 0.2,
          duration: Duration(milliseconds: 300),
          curve: Curves.easeInOut,
        );
        return;
      }
      if (!_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.pixels >= position.maxScrollExtent) {
        if (!restarted && position.pixels > 0) {
          restarted = true;
          _scrollController.jumpTo(0);
          await WidgetsBinding.instance.endOfFrame;
          continue;
        }
        return;
      }
      _scrollController.jumpTo(math.min(
          position.pixels + position.viewportDimension,
          position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  Future<void> _refreshCalls() async {
    final succeeded = await fetchLatestCalls();
    if (!succeeded) showMessage("Couldn't refresh calls.");
  }

  void _handleStreamEvent(Map<String, dynamic> event) {
    if (!mounted) return;

    final upload = event['upload'];
    final transcript = event['transcript'];

    if (upload is Map<String, dynamic>) {
      final call = normalizeCall(upload);
      setState(() {
        callData = mergeCalls(callData, [call]);
      });
      // Play the newest call unless it's already playing. This only runs for
      // live arrivals, not the calls fetched when the page opens.
      if (autoPlay &&
          !showFavorites &&
          call['audioFile'] is String &&
          playingCallId != call['id']) {
        togglePlayback(call);
      }
    } else if (transcript is Map<String, dynamic>) {
      final index =
          callData.indexWhere((call) => call['id'] == transcript['callId']);
      if (index != -1) {
        setState(() {
          callData[index]['transcript'] = transcript['text'] ?? '';
        });
      }
    }
  }

  @override
  String get callSystemId => widget.currentSystem;

  @override
  AudioFiles get callAudioFiles => widget.audioFiles;

  @override
  Future<void> onTranscribed(String callId) async {
    await fetchLatestCalls();
  }

  Widget _buildCallCard(Map<String, dynamic> call) {
    final talkgroupName = widget.selectedTalkgroups.firstWhere(
      (tg) => tg['id'] == call['talkgroup'],
      orElse: () => {'name': 'Unknown Talkgroup'},
    )['name'];
    final isHighlighted = _isHighlighted(call);
    final callId = call['id'] as String?;

    final card = CallCard(
      call: call,
      talkgroupName: talkgroupName,
      aliases: _aliases,
      highlighted: isHighlighted,
      isPlaying: callId != null && playingCallId == callId,
      isTranscribing: callId != null && transcribingCalls.contains(callId),
      onPlay: () => togglePlayback(call),
      onTranscribe: () {
        if (callId != null) transcribeCall(callId);
      },
      onTap: () => _focusCall(call),
      onLongPress: () => showCallActions(call),
    );
    // Found by the scroll to the call a notification was about.
    return isHighlighted ? KeyedSubtree(key: _highlightKey, child: card) : card;
  }

  Widget _buildListFooter() {
    Widget? status;
    Widget? button;

    if (isLoadingMore) {
      status = SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
      if (_revealing) {
        button = Text('Finding the call from your notification...',
            textAlign: TextAlign.center);
      }
    } else if (callData.isEmpty) {
      status = Text('No calls found.');
    } else if (!hasMoreCalls) {
      status = Text('No older calls.');
    } else if (transcriptQuery.isNotEmpty && _searchPagesLeft <= 0) {
      status = Text(
        'Searched back to ${formatTimestamp(callData.last['startTime'])}',
        textAlign: TextAlign.center,
      );
      button = ElevatedButton(
        onPressed: () {
          setState(() {
            _searchPagesLeft = _searchPageLimit;
          });
        },
        child: Text('Search Further Back'),
      );
    } else {
      button = ElevatedButton(
        onPressed: fetchMoreCalls,
        child: Text('Load More Calls'),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16.0),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (status != null) status,
            if (status != null && button != null) SizedBox(height: 8),
            if (button != null) button,
          ],
        ),
      ),
    );
  }

  Widget _buildCallList() {
    if (isLoading) {
      return Center(child: CircularProgressIndicator());
    }

    if (loadFailed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("Couldn't load calls."),
            SizedBox(height: 8),
            ElevatedButton(
              onPressed: () {
                setState(() {
                  isLoading = true;
                  loadFailed = false;
                });
                fetchLatestCalls();
              },
              child: Text('Retry'),
            ),
          ],
        ),
      );
    }

    final query = transcriptQuery.toLowerCase();
    final visibleCalls = callData
        .where((call) =>
            (call['transcript'] as String).toLowerCase().contains(query))
        .toList();

    final list = RefreshIndicator(
      onRefresh: _refreshCalls,
      child: ListView.builder(
        controller: _scrollController,
        physics: AlwaysScrollableScrollPhysics(),
        itemCount: visibleCalls.length + 1, // Add 1 for the footer
        itemBuilder: (context, index) {
          return index == visibleCalls.length
              ? _buildListFooter()
              : _buildCallCard(visibleCalls[index]);
        },
      ),
    );
    // A drag means the user has taken over from the search for the call a
    // notification was about.
    return NotificationListener<ScrollStartNotification>(
      onNotification: (notification) {
        if (notification.dragDetails != null) _userScrolled = true;
        return false;
      },
      child: list,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isFavorite = context
        .watch<MyAppState>()
        .isFavorite(widget.currentSystem, widget.selectedTalkgroups);

    // Checked after every build, since a search or a short page can leave the
    // list without enough calls to scroll.
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadMoreIfNeeded());

    return Scaffold(
      appBar: AppBar(
        title: showFavorites
            ? Text("Favorites")
            : InkWell(
                key: Key('listener-header-toggle'),
                onTap: () => _setControlsCollapsed(!_controlsCollapsed),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text("Stream"),
                    SizedBox(width: 4),
                    Icon(
                      _controlsCollapsed
                          ? Icons.expand_more
                          : Icons.expand_less,
                      size: 20,
                    ),
                  ],
                ),
              ),
        actions: [
          FavoritesToggleButton(
            isShowingFavorites: showFavorites,
            onPressed: () {
              setState(() {
                showFavorites = !showFavorites; // Toggle view
              });
            },
          ),
        ],
      ),
      body: showFavorites
          // Opening a favorite replaces this page, so its stream and audio stop.
          ? FavoritesPage(replacePageOnOpen: true)
          : Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!_controlsCollapsed) ...[
                    Text(
                      "Selected Talkgroups: ${widget.selectedTalkgroups.map((tg) => tg['name']).join(', ')}",
                      style:
                          TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: 8),
                    TextField(
                      decoration: InputDecoration(
                        labelText: 'Search Calls',
                        hintText: 'Enter keyword',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.search),
                      ),
                      controller: _searchController,
                      onChanged: (value) {
                        setState(() {
                          transcriptQuery = value;
                          _searchPagesLeft = _searchPageLimit;
                        });
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('Auto-play new calls as they arrive'),
                      value: autoPlay,
                      onChanged: _setAutoPlay,
                    ),
                  ],
                  Expanded(child: _buildCallList()),
                  if (!isFavorite)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 15),
                        child: ElevatedButton(
                          onPressed: () {
                            context.read<MyAppState>().addFavorite(
                                widget.currentSystem,
                                widget.selectedTalkgroups);
                            showMessage('Added to favorites!');
                          },
                          child: Text('Add to Favorites'),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
