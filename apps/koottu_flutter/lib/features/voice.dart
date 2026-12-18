import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:record/record.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/speech/device.dart';
import '../core/speech/recorded_blob.dart'
    if (dart.library.js_interop) '../core/speech/recorded_blob_web.dart';
import '../core/theme.dart';
import '../shared/ui.dart';

class ReadAloud extends ConsumerStatefulWidget {
  final String text, label;
  const ReadAloud(this.text, {this.label = 'listen', super.key});
  @override
  ConsumerState<ReadAloud> createState() => _ReadAloudState();
}

class _ReadAloudState extends ConsumerState<ReadAloud> {
  AudioPlayer? player;
  int playback = 0;
  bool usingDeviceVoice = false;
  bool playing = false;
  String? err;
  @override
  void dispose() {
    playback++;
    if (usingDeviceVoice) unawaited(stopDeviceSpeech());
    unawaited(player?.dispose());
    super.dispose();
  }

  Future<void> toggle() async {
    if (playing) {
      final stopped = ++playback;
      try {
        if (usingDeviceVoice) await stopDeviceSpeech();
        await player?.stop();
      } catch (e) {
        if (mounted && playback == stopped) {
          setState(() => err = humanError(context, e));
        }
      } finally {
        if (mounted && playback == stopped) {
          setState(() {
            usingDeviceVoice = false;
            playing = false;
          });
        }
      }
      return;
    }
    final current = ++playback;
    final session = ref.read(sessionProvider);
    final identity = session.generation;
    final text = widget.text;
    final language = session.language;
    bool active() =>
        mounted && playback == current && session.generation == identity;
    setState(() {
      playing = true;
      err = null;
    });
    try {
      final data = await session.request(
        'POST',
        '/speech/speak',
        body: {'language': language, 'text': text},
      );
      if (!active()) return;
      final audio = player ??= AudioPlayer();
      await audio.setAudioSource(
        AudioSource.uri(
          Uri.dataFromBytes(base64Decode(data['audio']), mimeType: 'audio/wav'),
        ),
      );
      if (active()) await audio.play();
    } catch (e) {
      if (!active()) return;
      usingDeviceVoice = true;
      bool spoken;
      try {
        spoken = await deviceSpeak(text, language);
      } catch (_) {
        spoken = false;
      }
      if (active()) {
        setState(
          () => err = spoken
              ? tr(context, 'deviceSpeech')
              : humanError(context, e),
        );
      }
    } finally {
      if (mounted && playback == current) {
        setState(() {
          playing = false;
          usingDeviceVoice = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext c) => StackList([
    OutlinedButton.icon(
      onPressed: toggle,
      icon: Icon(playing ? Icons.stop : Icons.volume_up_outlined),
      label: Text(tr(c, playing ? 'stop' : widget.label)),
    ),
    if (err != null) Notice(err!),
  ]);
}

class VoiceCapture extends ConsumerStatefulWidget {
  final String draftKey;
  final FutureOr<void> Function(String, String) result;
  final Widget Function(Widget microphone, List<Widget> status, bool capturing)?
  inline;
  const VoiceCapture(this.draftKey, this.result, {super.key, this.inline});
  @override
  ConsumerState<VoiceCapture> createState() => _VoiceCaptureState();
}

class _VoiceCaptureState extends ConsumerState<VoiceCapture> {
  final recorder = AudioRecorder();
  Timer? timer;
  StreamSubscription<Uint8List>? capture;
  Completer<void>? completed;
  BytesBuilder collected = BytesBuilder();
  Uint8List? audio;
  bool recording = false, busy = false, preparing = false;
  late final Session session;
  late final int generation;
  int attempt = 0;
  int seconds = 0;
  String? err;
  String recordingId = uuid.v4();
  String? recordingLanguage;
  bool get active => mounted && generation == session.generation;
  bool get browserReply => kIsWeb && widget.inline != null;
  String get audioDraft => 'audio:${widget.draftKey}';

  @override
  void initState() {
    super.initState();
    session = ref.read(sessionProvider);
    generation = session.generation;
    session
        .draft(audioDraft)
        .then((v) {
          if (active &&
              attempt == 0 &&
              !preparing &&
              !recording &&
              v['bytes'] != null) {
            setState(() {
              audio = base64Decode(v['bytes']);
              recordingId = v['key'] ?? recordingId;
              recordingLanguage = v['language'] as String?;
            });
          }
        })
        .catchError((Object e) {
          if (active) setState(() => err = humanError(context, e));
        });
  }

  @override
  void dispose() {
    timer?.cancel();
    capture?.cancel();
    recorder.dispose();
    super.dispose();
  }

  Future<void> start() async {
    if (!active || preparing || busy || recording) return;
    final current = ++attempt;
    final language = session.language;
    bool starting() => active && attempt == current;
    setState(() {
      preparing = true;
      err = null;
    });
    try {
      if (!await recorder.hasPermission()) {
        throw const ApiIssue('microphone_denied', 403);
      }
      if (!starting()) return;
      final config = RecordConfig(
        encoder: browserReply ? AudioEncoder.wav : AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      );
      if (browserReply) {
        // The web plugin's streaming start can stall on device errors. Capture
        // a browser WAV and use the same scoped upload and transcription queue.
        await recorder.start(config, path: 'reply.wav');
      } else {
        collected = BytesBuilder();
        final finished = completed = Completer<void>();
        final stream = await recorder.startStream(config);
        capture = stream.listen(collected.add, onDone: finished.complete);
      }
      if (!starting()) {
        if (mounted) await recorder.cancel();
        return;
      }
      setState(() {
        recording = true;
        recordingLanguage = language;
        seconds = 0;
        err = null;
      });
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (active) setState(() => seconds++);
        if (seconds >= 60) stop(false);
      });
    } catch (e) {
      if (starting()) {
        setState(
          () => err = widget.inline == null
              ? humanError(context, e)
              : tr(context, 'microphone_denied'),
        );
      }
    } finally {
      if (starting()) setState(() => preparing = false);
    }
  }

  Future<void> stop(bool cancel) async {
    timer?.cancel();
    if (!active || !recording) return;
    final current = attempt;
    bool stopping() => active && attempt == current;
    setState(() {
      recording = false;
      preparing = true;
    });
    try {
      final location = await recorder.stop();
      if (browserReply) {
        if (location == null) {
          throw const ApiIssue('speech_unclear_use_text', 422);
        }
        if (cancel || !stopping()) {
          discardRecordedBlob(location);
          return;
        }
        final bytes = await readRecordedBlob(location);
        if (!stopping()) return;
        audio = bytes;
      } else {
        await completed?.future.timeout(const Duration(seconds: 3));
        await capture?.cancel();
        if (cancel || !stopping()) return;
        audio = _wav(collected.takeBytes());
      }
      recordingId = uuid.v4();
      await session.saveDraft(audioDraft, {
        'bytes': base64Encode(audio!),
        'key': recordingId,
        'language': recordingLanguage,
      });
      if (stopping() && widget.inline != null) {
        setState(() => preparing = false);
        await transcribe();
      }
    } catch (e) {
      if (stopping()) setState(() => err = humanError(context, e));
    } finally {
      if (stopping()) setState(() => preparing = false);
    }
  }

  Uint8List _wav(Uint8List pcm) {
    final header = ByteData(44);
    void chars(int at, String text) {
      for (var i = 0; i < text.length; i++) {
        header.setUint8(at + i, text.codeUnitAt(i));
      }
    }

    chars(0, 'RIFF');
    header.setUint32(4, pcm.length + 36, Endian.little);
    chars(8, 'WAVE');
    chars(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, 16000, Endian.little);
    header.setUint32(28, 32000, Endian.little);
    header.setUint16(32, 2, Endian.little);
    header.setUint16(34, 16, Endian.little);
    chars(36, 'data');
    header.setUint32(40, pcm.length, Endian.little);
    return Uint8List.fromList([...header.buffer.asUint8List(), ...pcm]);
  }

  Future<void> discard() async {
    if (!active) return;
    attempt++;
    setState(() {
      audio = null;
      recordingLanguage = null;
      busy = false;
      preparing = false;
      err = null;
    });
    try {
      await session.clearDraft(audioDraft);
    } catch (e) {
      if (active) setState(() => err = humanError(context, e));
    }
  }

  Future<void> transcribe() async {
    if (!active || busy || audio == null) return;
    final current = ++attempt;
    bool applying() => active && attempt == current;
    setState(() {
      busy = true;
      err = null;
    });
    try {
      var saved = await session.draft(audioDraft);
      if (!applying()) return;
      if (saved['key'] != null && saved['key'] != recordingId) return;
      if (saved['key'] == null) {
        await session.saveDraft(audioDraft, {
          'bytes': base64Encode(audio!),
          'key': recordingId,
          'language': recordingLanguage,
        });
      }
      if (!applying()) return;
      if (saved['transcript'] == null) {
        await session.enqueueVoice(
          audioDraft,
          recordingId,
          recordedIn: recordingLanguage,
        );
        if (!applying()) return;
        // A manual tap on "Review or retry" must retry a failed recording,
        // just like the per-question microphone.
        await session.synchronize(retryFailed: true);
        if (!applying()) return;
        saved = await session.draft(audioDraft);
      }
      if (!applying() || saved['key'] != recordingId) return;
      if (saved['transcript'] != null) {
        await widget.result(saved['transcript'], saved['media']);
        if (applying() && widget.inline != null) await discard();
      } else {
        final job = await session.queued(recordingId);
        if (applying()) {
          setState(() => err = tr(context, job?['reason'] ?? 'pendingVoice'));
        }
      }
    } catch (e) {
      if (applying()) setState(() => err = humanError(context, e));
    } finally {
      if (applying()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    final inline = widget.inline;
    final elapsed = tr(c, 'recording').replaceAll('{seconds}', '$seconds');
    if (inline != null) {
      return inline(
        IconButton(
          tooltip: tr(c, recording ? 'stop' : 'recordVoice'),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          onPressed: busy || preparing
              ? null
              : recording
              ? () => stop(false)
              : start,
          icon: Icon(
            recording ? Icons.stop : Icons.mic_none,
            color: KoottuColors.voice,
          ),
        ),
        [
          if (recording || preparing || busy || audio != null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (recording) Text(elapsed),
                if (busy) Text(tr(c, 'intakeTranscribing')),
                if (!busy && preparing) Text(tr(c, 'intakePreparingVoice')),
                if (!busy && !preparing && !recording && audio != null)
                  TextButton(
                    onPressed: transcribe,
                    child: Text(tr(c, 'intakeRetryVoice')),
                  ),
                TextButton(
                  onPressed: recording ? () => stop(true) : discard,
                  child: Text(tr(c, 'cancel')),
                ),
              ],
            ),
          if (err != null)
            Text(err!, style: const TextStyle(color: KoottuColors.error)),
        ],
        recording || busy || preparing,
      );
    }
    return Panel(
      StackList([
        if (recording) Text(elapsed),
        ActionButton(
          recording ? 'stop' : 'recordVoice',
          recording ? Icons.stop : Icons.mic_none,
          busy || preparing
              ? null
              : recording
              ? () => stop(false)
              : start,
          color: KoottuColors.voice,
        ),
        if (recording)
          TextButton(onPressed: () => stop(true), child: Text(tr(c, 'cancel'))),
        if (audio != null && !recording)
          OutlinedButton.icon(
            onPressed: busy ? null : transcribe,
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(tr(c, 'pendingVoiceRetry')),
          ),
        if (busy) const LinearProgressIndicator(),
        if (err != null) Notice(err!),
      ]),
      color: KoottuColors.lavender,
    );
  }
}
