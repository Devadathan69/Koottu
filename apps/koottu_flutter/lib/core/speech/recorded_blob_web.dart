import 'dart:js_interop';
import 'dart:typed_data';

@JS('fetch')
external JSPromise<_BlobResponse> _fetch(JSString url);

extension type _BlobResponse(JSObject _) implements JSObject {
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

@JS('URL.revokeObjectURL')
external void _revoke(JSString url);

Future<Uint8List> readRecordedBlob(String url) async {
  try {
    final response = await _fetch(url.toJS).toDart;
    return (await response.arrayBuffer().toDart).toDart.asUint8List();
  } finally {
    discardRecordedBlob(url);
  }
}

void discardRecordedBlob(String url) => _revoke(url.toJS);
