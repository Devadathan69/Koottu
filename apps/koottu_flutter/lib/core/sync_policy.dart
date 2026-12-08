import 'dart:convert';

// Bind a cached identity to the session in secure storage. The server verifies signatures and permissions.
String? sessionSubject(String access) {
  try {
    final parts = access.split('.');
    if (parts.length != 3) return null;
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    return claims['sub'] as String?;
  } catch (_) {
    return null;
  }
}

bool canSyncItem(
  Map<String, dynamic> item,
  DateTime now, {
  required bool retryFailed,
}) {
  bool due(String field) {
    final value = DateTime.tryParse(item[field]?.toString() ?? '');
    return value == null || !value.isAfter(now);
  }

  return switch (item['state']) {
    'queued' => retryFailed || due('retry_at'),
    'uploading' => due('lease_until'),
    'failed' => retryFailed,
    _ => false,
  };
}
