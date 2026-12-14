import 'dart:typed_data';

Uint8List _unavailable() => throw UnsupportedError('Browser recording');

Future<Uint8List> readRecordedBlob(String url) async => _unavailable();

void discardRecordedBlob(String url) => _unavailable();
