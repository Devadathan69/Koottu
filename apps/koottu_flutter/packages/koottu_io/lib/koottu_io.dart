import 'dart:convert';
import 'package:dio/dio.dart';
import 'dart:typed_data';
import 'local_records.dart';
import 'connection_native.dart'
    if (dart.library.js_interop) 'connection_web.dart';

export 'local_records.dart' show LocalRecords;

final _dio = Dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 45),
    validateStatus: (s) => s != null,
  ),
);

Future<(int, Map<String, dynamic>)> send(
  String method,
  String url,
  Map<String, String> headers, {
  Map<String, dynamic>? json,
  Uint8List? bytes,
}) async {
  final result = await _dio.request<String>(
    url,
    data: bytes ?? json,
    options: Options(
      method: method,
      headers: headers,
      responseType: ResponseType.plain,
    ),
  );
  final type = result.headers
      .value('content-type')
      ?.split(';')
      .first
      .trim()
      .toLowerCase();
  if (result.statusCode == 200 &&
      (type == 'text/plain' || type == 'text/csv')) {
    return (
      200,
      {
        'data': {'text': result.data ?? ''},
      },
    );
  }
  final raw = result.data?.trim() ?? '';
  final status = result.statusCode ?? 503;
  // A reverse proxy may return HTML or plain text for 429/5xx. Keep the
  // status so the queue backs off instead of treating the device as offline.
  try {
    final decoded = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return (status, decoded);
  } on FormatException {
    // Treat a malformed success response as a missing upstream receipt.
  }
  return (status >= 400 ? status : 502, {'code': 'request_failed'});
}

final localRecords = LocalRecords(connection());
final readLocal = localRecords.read;
final writeLocal = localRecords.write;
final forgetSession = localRecords.forgetSession;
final recordsWithPrefix = localRecords.valuesFor;
final insertLocalOnce = localRecords.insertOnce;
final replaceLocal = localRecords.replace;
