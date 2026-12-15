import 'dart:async';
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

// No session headers or redirects. Any HTTP response proves the server was
// reached, including a maintenance response. Only transport errors or a
// timeout allow the caller to choose another trusted address.
Future<bool> reachable(String url) async {
  final cancel = CancelToken();
  try {
    await _dio
        .get<String>(
          url,
          cancelToken: cancel,
          options: Options(
            followRedirects: false,
            responseType: ResponseType.plain,
          ),
        )
        .timeout(const Duration(seconds: 2));
    return true;
  } on TimeoutException {
    cancel.cancel();
    return false;
  } on DioException catch (e) {
    return !const {
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
    }.contains(e.type);
  }
}

Future<(int, Map<String, dynamic>)> send(
  String method,
  String url,
  Map<String, String> headers, {
  Map<String, dynamic>? json,
  Uint8List? bytes,
  bool followRedirects = true,
}) async {
  final result = await _dio.request<String>(
    url,
    data: bytes ?? json,
    options: Options(
      method: method,
      headers: headers,
      followRedirects: followRedirects,
      responseType: ResponseType.plain,
    ),
  );
  final status = result.statusCode ?? 503;
  if (!followRedirects && status >= 300 && status < 400) {
    return (502, {'code': 'request_failed'});
  }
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
