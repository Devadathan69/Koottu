import '../core/speech/device.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:record/record.dart';
import '../core/language.dart';
import '../core/session.dart';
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
  final void Function(String, String) result;
  const VoiceCapture(this.draftKey, this.result, {super.key});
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
  bool recording = false, busy = false;
  int seconds = 0;
  String? err;
  String recordingId = uuid.v4();
  @override
  void initState() {
    super.initState();
    ref.read(sessionProvider).draft('audio:${widget.draftKey}').then((v) {
      if (mounted && v['bytes'] != null) {
        setState(() {
          audio = base64Decode(v['bytes']);
          recordingId = v['key'] ?? recordingId;
        });
      }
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
    try {
      if (!await recorder.hasPermission()) {
        throw const ApiIssue('microphone_denied', 403);
      }
      collected = BytesBuilder();
      completed = Completer<void>();
      final stream = await recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
        ),
      );
      capture = stream.listen(
        collected.add,
        onDone: () {
          if (!completed!.isCompleted) completed!.complete();
        },
      );
      if (!mounted) return;
      setState(() {
        recording = true;
        seconds = 0;
        err = null;
      });
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => seconds++);
        if (seconds >= 60) stop(false);
      });
    } catch (e) {
      if (mounted) setState(() => err = humanError(context, e));
    }
  }

  Future<void> stop(bool cancel) async {
    timer?.cancel();
    if (!recording) return;
    setState(() => recording = false);
    try {
      await recorder.stop();
      await completed?.future.timeout(const Duration(seconds: 3));
      await capture?.cancel();
      if (cancel) return;
      final pcm = collected.takeBytes(), header = ByteData(44);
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
      recordingId = uuid.v4();
      audio = Uint8List.fromList([...header.buffer.asUint8List(), ...pcm]);
      await ref.read(sessionProvider).saveDraft('audio:${widget.draftKey}', {
        'bytes': base64Encode(audio!),
        'key': recordingId,
      });
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => err = humanError(context, e));
    }
  }

  Future<void> transcribe() async {
    setState(() {
      busy = true;
      err = null;
    });
    try {
      final s = ref.read(sessionProvider), name = 'audio:${widget.draftKey}';
      var saved = await s.draft(name);
      if (saved['key'] == null) {
        await s.saveDraft(name, {...saved, 'key': recordingId});
      }
      await s.enqueueVoice(name, recordingId);
      await s.synchronize();
      saved = await s.draft(name);
      if (!mounted) return;
      if (saved['transcript'] != null) {
        widget.result(saved['transcript'], saved['media']);
      } else {
        final job = await s.queued(recordingId);
        if (mounted) {
          setState(() => err = tr(context, job?['reason'] ?? 'pendingVoice'));
        }
      }
    } catch (e) {
      if (mounted) setState(() => err = humanError(context, e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Panel(
    StackList([
      if (recording) Text('${tr(c, "recording")} · ${seconds}s'),
      ActionButton(
        recording ? 'stop' : 'recordVoice',
        recording ? Icons.stop : Icons.mic_none,
        busy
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
