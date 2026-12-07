import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/pages/favorites_page.dart';
import 'package:clearcut_mobile/services/audio_files.dart';
import 'package:clearcut_mobile/services/transcript_corrections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:audioplayers/audioplayers.dart';
import 'package:provider/provider.dart';
import 'dart:async';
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
  _ListenerPageState createState() => _ListenerPageState();
}

class _ListenerPageState extends State<ListenerPage>
    with WidgetsBindingObserver {
  List<Map<String, dynamic>> callData = [];
  bool isLoading = true;
  bool isLoadingMore = false;
  bool hasMoreCalls = true;
  bool loadFailed = false;
  bool loadMoreFailed = false;
  bool showFavorites = false;
  String transcriptQuery = '';
  Set<String> transcribingCalls = {};
  String? playingCallId;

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

  // Set when the user drags the list, which stops the search for the
  // highlighted call: they've taken over.
  bool _userScrolled = false;

  final _highlightKey = GlobalKey();

  final _scrollController = ScrollController();
  final _searchController = TextEditingController();
  late final SSEService _sseService;
  AudioPlayer? _audioPlayer;
  StreamSubscription<void>? _playerCompleteSubscription;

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

    _revealing = widget.highlightCallId != null;
    fetchLatestCalls().then((_) => _revealHighlightedCall());
    _sseService.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sseService.stop();
    _scrollController.dispose();
    _searchController.dispose();
    _playerCompleteSubscription?.cancel();
    _audioPlayer?.dispose();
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
      _showMessage("Couldn't load more calls.");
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
    final highlight = widget.highlightCallId;
    if (highlight == null) return false;
    final replaced = call['replacesCallIds'];
    return call['id'] == highlight ||
        (replaced is List && replaced.contains(highlight));
  }

  /// Loads older calls until the highlighted one is in the list, then
  /// scrolls to it. Gives up once the list is older than the call, or after
  /// [_revealPageLimit] pages, and stops quietly if the user scrolls.
  Future<void> _revealHighlightedCall() async {
    if (!_revealing) return;
    try {
      final startTime = widget.highlightStartTime;
      var pages = 0;
      while (mounted && !_userScrolled && !callData.any(_isHighlighted)) {
        if (callData.isEmpty) return; // Nothing loaded, or the load failed.
        final oldest = callData.last['startTime'] as int?;
        final isPastIt =
            startTime != null && oldest != null && oldest < startTime;
        if (isPastIt || !hasMoreCalls || pages >= _revealPageLimit) {
          _showMessage("Couldn't find the call from that notification.");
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
      if (position.pixels >= position.maxScrollExtent) return;
      _scrollController.jumpTo(math.min(
          position.pixels + position.viewportDimension,
          position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  Future<void> _refreshCalls() async {
    final succeeded = await fetchLatestCalls();
    if (!succeeded) _showMessage("Couldn't refresh calls.");
  }

  void _handleStreamEvent(Map<String, dynamic> event) {
    if (!mounted) return;

    final upload = event['upload'];
    final transcript = event['transcript'];

    if (upload is Map<String, dynamic>) {
      setState(() {
        callData = mergeCalls(callData, [upload]);
      });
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

  Future<void> requestTranscription(String callId) async {
    setState(() {
      transcribingCalls.add(callId);
    });

    try {
      final response = await http
          .post(
            Uri.parse(
                'https://clearcutradio.app/api/v1/calls/transcribe?id=$callId'),
          )
          .timeout(transcribeTimeout);

      if (response.statusCode != 200) {
        throw http.ClientException(
            'Transcribe returned ${response.statusCode}');
      }
      // The transcript normally arrives over the stream, but pick it up here
      // in case the stream was reconnecting when it was sent.
      await fetchLatestCalls();
    } catch (error) {
      print('Error requesting transcription: $error');
      _showMessage("Couldn't transcribe that call.");
    } finally {
      if (mounted) {
        setState(() {
          transcribingCalls.remove(callId);
        });
      }
    }
  }

  AudioPlayer _ensureAudioPlayer() {
    var player = _audioPlayer;
    if (player == null) {
      player = _audioPlayer = AudioPlayer();
      _playerCompleteSubscription = player.onPlayerComplete.listen((_) {
        if (mounted) {
          setState(() {
            playingCallId = null;
          });
        }
      });
    }
    return player;
  }

  /// Plays a call, or stops it if it's the one already playing. Tapping a
  /// different call switches straight to it.
  Future<void> togglePlayback(Map<String, dynamic> call) async {
    final callId = call['id'] as String?;
    final audioFile = call['audioFile'] as String?;
    if (callId == null || audioFile == null) return;

    final player = _ensureAudioPlayer();
    final isStopping = playingCallId == callId;

    setState(() {
      playingCallId = isStopping ? null : callId;
    });

    try {
      if (isStopping) {
        await player.stop();
      } else {
        await player.play(UrlSource(audioUrlFor(audioFile)));
      }
    } catch (error) {
      print('Error playing/stopping audio: $error');
      if (mounted && playingCallId == callId) {
        setState(() {
          playingCallId = null;
        });
      }
      _showMessage("Couldn't play that call.");
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    // Clears queued messages too, so a result isn't stuck behind a progress
    // message such as "Downloading audio...".
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// The actions a long press on a call offers.
  Future<void> _showCallActions(Map<String, dynamic> call) async {
    final audioFile = call['audioFile'] as String?;
    final action = await showModalBottomSheet<void Function()>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(Icons.link),
              title: Text('Copy Audio Link'),
              enabled: audioFile != null,
              onTap: () =>
                  Navigator.of(context).pop(() => _copyAudioLink(call)),
            ),
            ListTile(
              leading: Icon(Icons.download),
              title: Text('Download Audio'),
              enabled: audioFile != null,
              onTap: () =>
                  Navigator.of(context).pop(() => _downloadAudio(call)),
            ),
            ListTile(
              leading: Icon(Icons.edit_note),
              title: Text('Correct Transcript'),
              enabled: call['id'] is String,
              onTap: () =>
                  Navigator.of(context).pop(() => _correctTranscript(call)),
            ),
          ],
        ),
      ),
    );
    // Run once the sheet has closed, so messages and dialogs show over the page.
    if (mounted) action?.call();
  }

  Future<void> _copyAudioLink(Map<String, dynamic> call) async {
    final audioFile = call['audioFile'] as String;
    await Clipboard.setData(ClipboardData(text: audioUrlFor(audioFile)));
    _showMessage('Audio link copied.');
  }

  Future<void> _downloadAudio(Map<String, dynamic> call) async {
    final audioFile = call['audioFile'] as String;
    final fileName = audioFileName(audioFile);
    _showMessage('Downloading audio...');
    final Uint8List bytes;
    try {
      final response = await http
          .get(Uri.parse(audioUrlFor(audioFile)))
          .timeout(audioDownloadTimeout);
      if (response.statusCode != 200) {
        throw http.ClientException('Audio returned ${response.statusCode}');
      }
      bytes = response.bodyBytes;
    } catch (error) {
      print('Error downloading audio: $error');
      _showMessage("Couldn't download that call's audio.");
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      final saved = await widget.audioFiles
          .save(fileName, bytes, audioMimeType(fileName));
      if (saved) _showMessage('Audio saved.');
    } catch (error) {
      print('Error saving audio: $error');
      _showMessage("Couldn't save the audio.");
    }
  }

  Future<void> _correctTranscript(Map<String, dynamic> call) async {
    final original = call['transcript'] as String;
    final corrected = await showDialog<String>(
      context: context,
      builder: (context) => _CorrectTranscriptDialog(original: original),
    );
    if (corrected == null || !mounted) return;
    try {
      final outcome = await TranscriptCorrections.submit(TranscriptCorrection(
        callId: call['id'] as String,
        systemId: widget.currentSystem,
        talkgroupId: call['talkgroup'] as int?,
        audioFile: call['audioFile'] as String? ?? '',
        original: original,
        corrected: corrected,
      ));
      _showMessage(outcome.isSent
          ? 'Correction submitted'
          : outcome.isQueued
              ? 'Correction saved. It will be sent when the server can be '
                  'reached.'
              : "Correction not accepted: ${outcome.rejection}");
    } catch (error) {
      print('Error saving correction: $error');
      _showMessage("Couldn't save the correction.");
    }
  }

  Widget _buildCallCard(Map<String, dynamic> call) {
    final transcriptText = call['transcript'] as String;
    final callId = call['id'] as String?;
    final isTranscribing = transcribingCalls.contains(callId);

    final talkgroupName = widget.selectedTalkgroups.firstWhere(
      (tg) => tg['id'] == call['talkgroup'],
      orElse: () => {'name': 'Unknown Talkgroup'},
    )['name'];

    final startTime = call['startTime'] as int?;
    final duration = formatDuration(startTime, call['endTime'] as int?);
    final details = [
      if (startTime != null) formatTimestamp(startTime),
      if (duration.isNotEmpty) duration,
    ].join(' | ');

    final isHighlighted = _isHighlighted(call);

    final card = Card(
      key: isHighlighted ? ValueKey('highlighted-call') : null,
      margin: EdgeInsets.symmetric(vertical: 8),
      shape: isHighlighted
          ? RoundedRectangleBorder(
              side: BorderSide(
                  color: Theme.of(context).colorScheme.primary, width: 2),
              borderRadius: BorderRadius.circular(12),
            )
          : null,
      // TalkBack reads this as "double-tap and hold to show call actions".
      child: Semantics(
        onLongPressHint: 'show call actions',
        child: ListTile(
          onLongPress: () => _showCallActions(call),
          title: Text(
            talkgroupName,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              transcriptText.isNotEmpty
                  ? Text(transcriptText, style: TextStyle(fontSize: 14))
                  : TextButton(
                      onPressed: callId != null && !isTranscribing
                          ? () => requestTranscription(callId)
                          : null, // Disable while transcribing
                      child: Text(isTranscribing
                          ? 'Transcribing...'
                          : 'Transcribe Call'),
                    ),
              SizedBox(height: 10),
              Text(
                details,
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: playingCallId != null && playingCallId == callId
                    ? 'Stop call'
                    : 'Play call',
                icon: Icon(playingCallId != null && playingCallId == callId
                    ? Icons.stop
                    : Icons.play_arrow),
                onPressed: () => togglePlayback(call),
              ),
              IconButton(
                tooltip: 'More actions',
                icon: Icon(Icons.more_vert),
                onPressed: () => _showCallActions(call),
              ),
            ],
          ),
        ),
      ),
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
        title: Text(showFavorites ? "Favorites" : "Stream"),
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
                  Text(
                    "Selected Talkgroups: ${widget.selectedTalkgroups.map((tg) => tg['name']).join(', ')}",
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 16),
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
                  SizedBox(height: 16),
                  Text(
                    'Long-press a call for more actions.',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  SizedBox(height: 8),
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
                            _showMessage('Added to favorites!');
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

/// Edits a call's transcript. Pops the corrected text, or null if cancelled.
class _CorrectTranscriptDialog extends StatefulWidget {
  final String original;

  const _CorrectTranscriptDialog({required this.original});

  @override
  State<_CorrectTranscriptDialog> createState() =>
      _CorrectTranscriptDialogState();
}

class _CorrectTranscriptDialogState extends State<_CorrectTranscriptDialog> {
  late final _text = TextEditingController(text: widget.original);

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _corrected => _text.text.trim();

  bool get _canSubmit =>
      _corrected.isNotEmpty && _corrected != widget.original.trim();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Correct Transcript'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.original.isEmpty
                ? 'This call has no transcript. Write what was said, as '
                    'closely as you can.'
                : 'Fix any words the transcript got wrong. Corrections are '
                    'used to make transcripts more accurate.'),
            SizedBox(height: 16),
            TextField(
              controller: _text,
              autofocus: true,
              minLines: 3,
              maxLines: 8,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Transcript',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Cancel'),
        ),
        TextButton(
          onPressed:
              _canSubmit ? () => Navigator.of(context).pop(_corrected) : null,
          child: Text('Submit'),
        ),
      ],
    );
  }
}
