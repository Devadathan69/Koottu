import 'dart:js_interop';

@JS('koottuDeviceVoice.speak')
external JSPromise<JSBoolean> _speak(JSString text, JSString language);
@JS('koottuDeviceVoice.stop')
external void _stop();
Future<bool> deviceSpeak(String text, String language) async =>
    (await _speak(text.toJS, language.toJS).toDart).toDart;
Future<void> stopDeviceSpeech() async => _stop();
