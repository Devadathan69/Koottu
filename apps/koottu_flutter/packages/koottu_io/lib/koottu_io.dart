import 'dart:convert';
import 'package:dio/dio.dart';
import 'dart:typed_data';
import 'local_records.dart';
import 'connection_native.dart'
    if (dart.library.js_interop) 'connection_web.dart';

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
  final decoded = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw);
  return (result.statusCode ?? 503, Map<String, dynamic>.from(decoded as Map));
}

final _db = LocalRecords(connection());
final readLocal = _db.read;
final writeLocal = _db.write;
final forgetSession = _db.forgetSession;
final recordsWithPrefix = _db.valuesFor;
final insertLocalOnce = _db.insertOnce;
final replaceLocal = _db.replace;
