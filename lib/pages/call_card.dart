import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:clearcut_mobile/services/api.dart';
import 'package:clearcut_mobile/services/audio_files.dart';
import 'package:clearcut_mobile/services/call_utils.dart';
import 'package:clearcut_mobile/services/transcript_corrections.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// A call as shown in the live stream and in search results.
class CallCard extends StatelessWidget {
  final Map<String, dynamic> call;
  final String talkgroupName;
  final Map<String, String> aliases;
  final bool highlighted;
  final bool isPlaying;
  final bool isTranscribing;
  final VoidCallback onPlay;
  final VoidCallback onTranscribe;
  final VoidCallback onLongPress;
  final VoidCallback? onTap;

  const CallCard({
    super.key,
    required this.call,
    required this.talkgroupName,
    this.aliases = const {},
    this.highlighted = false,
    this.isPlaying = false,
    this.isTranscribing = false,
    required this.onPlay,
    required this.onTranscribe,
    required this.onLongPress,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final transcriptText = call['transcript'] as String;
    final callId = call['id'] as String?;
    final startTime = call['startTime'] as int?;
    final duration = formatDuration(startTime, call['endTime'] as int?);
    final details = [
      if (startTime != null) formatTimestamp(startTime),
      if (duration.isNotEmpty) duration,
    ].join(' | ');
    final sourceLabels = callSourceLabels(call, aliases: aliases);

    return Card(
      key: highlighted ? ValueKey('highlighted-call') : null,
      margin: EdgeInsets.symmetric(vertical: 8),
      shape: highlighted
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
          onTap: onTap,
          onLongPress: onLongPress,
          title: Text(
            talkgroupName,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final label in sourceLabels)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ),
              if (sourceLabels.isNotEmpty) SizedBox(height: 6),
              transcriptText.isNotEmpty
                  ? Text(transcriptText, style: TextStyle(fontSize: 14))
                  : TextButton(
                      onPressed: callId != null && !isTranscribing
                          ? onTranscribe
                          : null,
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
          trailing: IconButton(
            tooltip: isPlaying ? 'Stop call' : 'Play call',
            icon: Icon(isPlaying ? Icons.stop : Icons.play_arrow),
            onPressed: onPlay,
          ),
        ),
      ),
    );
  }
}

/// Playback, transcription, and long-press actions shared by the pages that
/// show calls.
mixin CallActionsMixin<T extends StatefulWidget> on State<T> {
  /// The system the shown calls belong to, for transcript corrections.
  String get callSystemId;

  /// Where downloaded call audio is saved.
  AudioFiles get callAudioFiles;

  /// Whether this page can reveal a call in a timeline.
  bool get canOpenInTimeline => false;

  /// Reveals [call] in this page's timeline. Pages that offer the action
  /// override this.
  void openCallInTimeline(Map<String, dynamic> call) {}

  final transcribingCalls = <String>{};
  String? playingCallId;

  AudioPlayer? _audioPlayer;
  StreamSubscription<void>? _playerCompleteSubscription;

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
      showMessage("Couldn't play that call.");
    }
  }

  void showMessage(String message) {
    if (!mounted) return;
    // Clears queued messages too, so a result isn't stuck behind a progress
    // message such as "Downloading audio...".
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// The actions a long press on a call offers.
  Future<void> showCallActions(Map<String, dynamic> call) async {
    final audioFile = call['audioFile'] as String?;
    final action = await showModalBottomSheet<void Function()>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canOpenInTimeline)
              ListTile(
                key: Key('call-action-open-timeline'),
                leading: Icon(Icons.timeline),
                title: Text('Open in Timeline'),
                enabled: call['id'] != null &&
                    call['id'].toString().trim().isNotEmpty,
                onTap: () => Navigator.of(context)
                    .pop(() => openCallInTimeline(call)),
              ),
            ListTile(
              leading: Icon(Icons.tag),
              title: Text('Copy Call ID'),
              enabled: call['id'] != null &&
                  call['id'].toString().trim().isNotEmpty,
              onTap: () => Navigator.of(context).pop(() => _copyCallId(call)),
            ),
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

  Future<void> _copyCallId(Map<String, dynamic> call) async {
    final id = call['id']?.toString().trim() ?? '';
    if (id.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: id));
    showMessage('Call ID copied.');
  }

  Future<void> _copyAudioLink(Map<String, dynamic> call) async {
    final audioFile = call['audioFile'] as String;
    await Clipboard.setData(ClipboardData(text: audioUrlFor(audioFile)));
    showMessage('Audio link copied.');
  }

  Future<void> _downloadAudio(Map<String, dynamic> call) async {
    final audioFile = call['audioFile'] as String;
    final fileName = audioFileName(audioFile);
    showMessage('Downloading audio...');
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
      showMessage("Couldn't download that call's audio.");
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    try {
      final saved =
          await callAudioFiles.save(fileName, bytes, audioMimeType(fileName));
      if (saved) showMessage('Audio saved.');
    } catch (error) {
      print('Error saving audio: $error');
      showMessage("Couldn't save the audio.");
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
        systemId: callSystemId,
        talkgroupId: call['talkgroup'] as int?,
        audioFile: call['audioFile'] as String? ?? '',
        original: original,
        corrected: corrected,
      ));
      showMessage(outcome.isSent
          ? 'Correction submitted'
          : outcome.isQueued
              ? 'Correction saved. It will be sent when the server can be '
                  'reached.'
              : "Correction not accepted: ${outcome.rejection}");
    } catch (error) {
      print('Error saving correction: $error');
      showMessage("Couldn't save the correction.");
    }
  }

  /// Requests a transcript, then [onTranscribed] refreshes the shown calls.
  Future<void> transcribeCall(String callId) async {
    if (transcribingCalls.contains(callId)) return;
    setState(() => transcribingCalls.add(callId));
    try {
      final response = await http
          .post(Uri.parse(
              'https://clearcutradio.app/api/v1/calls/transcribe?id=$callId'))
          .timeout(transcribeTimeout);
      if (response.statusCode != 200) {
        throw http.ClientException(
            'Transcribe returned ${response.statusCode}');
      }
      if (!mounted) return;
      await onTranscribed(callId);
    } catch (error) {
      print('Error requesting transcription: $error');
      showMessage("Couldn't transcribe that call.");
    } finally {
      if (mounted) {
        setState(() {
          transcribingCalls.remove(callId);
        });
      }
    }
  }

  /// Called after the server accepted a transcription request.
  Future<void> onTranscribed(String callId) async {}

  void disposeCallActions() {
    _playerCompleteSubscription?.cancel();
    _audioPlayer?.dispose();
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

  String? get _lengthError => _corrected.length > maxCorrectionLength
      ? 'Corrections are limited to $maxCorrectionLength characters.'
      : null;

  bool get _canSubmit =>
      _corrected.isNotEmpty &&
      _lengthError == null &&
      _corrected != widget.original.trim();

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
              maxLength: maxCorrectionLength,
              maxLengthEnforcement: MaxLengthEnforcement.enforced,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: 'Transcript',
                errorText: _lengthError,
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
