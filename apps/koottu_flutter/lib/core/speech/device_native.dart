import 'package:flutter/services.dart';

const _voice = MethodChannel('in.koottu/device_voice');
Future<bool> deviceSpeak(String text, String language) async {
  try {
    return await _voice.invokeMethod<bool>('speak', {
          'text': text,
          'language': language,
        }) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<void> stopDeviceSpeech() async {
  try {
    await _voice.invokeMethod<void>('stop');
  } on MissingPluginException {
    /* No device engine. */
  }
}
