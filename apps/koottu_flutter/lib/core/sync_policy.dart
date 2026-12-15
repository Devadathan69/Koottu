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

/// Invalid local records stay on disk. Neither a broken row nor its retry
/// metadata should prevent unrelated updates from being shown and sent.
Map<String, dynamic>? decodeQueueItem(String raw) {
  try {
    final item = jsonDecode(raw);
    if (item is! Map<String, dynamic> ||
        item['id'] is! String ||
        item['state'] is! String ||
        item['reason'] is! String? ||
        item['attempts'] is! int? ||
        (item['attempts'] ?? 0) < 0 ||
        (item['kind'] != null && item['progress'] != null)) {
      return null;
    }
    final valid = switch (item['kind']) {
      'draft' => item['body'] is Map<String, dynamic>,
      'audio' =>
        item['draft'] is String &&
            item['speech_key'] is String &&
            item['language'] is String,
      null =>
        item['batch_id'] is String &&
            item['progress'] is Map<String, dynamic> &&
            item['progress']['event_id'] == item['id'],
      _ => false,
    };
    return valid ? item : null;
  } on FormatException {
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
