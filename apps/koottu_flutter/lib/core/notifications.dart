import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

class DeviceNotifications {
  static const project = String.fromEnvironment('FCM_PROJECT_ID');
  static const apiKey = String.fromEnvironment('FCM_API_KEY');
  static const appId = String.fromEnvironment('FCM_APP_ID');
  static const sender = String.fromEnvironment('FCM_SENDER_ID');
  static const vapidKey = String.fromEnvironment('FCM_WEB_VAPID_KEY');
  static bool get configured =>
      project.isNotEmpty &&
      apiKey.isNotEmpty &&
      appId.isNotEmpty &&
      sender.isNotEmpty &&
      (!kIsWeb || vapidKey.isNotEmpty);
  StreamSubscription<String>? _refresh;
  Future<FirebaseMessaging>? _starting;

  // Initial notification lookup and restoring the registered device may race.
  Future<FirebaseMessaging> _messaging() =>
      _starting ??= _initialize().whenComplete(() => _starting = null);

  Future<FirebaseMessaging> _initialize() async {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: apiKey,
          appId: appId,
          messagingSenderId: sender,
          projectId: project,
        ),
      );
    }
    return FirebaseMessaging.instance;
  }

  NotificationTaps? listenForTaps(void Function(Object?) open) {
    if (!configured ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    return NotificationTaps(
      FirebaseMessaging.onMessageOpenedApp,
      () async => (await _messaging()).getInitialMessage(),
      open,
    );
  }

  Future<String?> enable(Future<void> Function(String) register) async {
    if (!configured) return null;
    final client = await _messaging();
    final permissions = await client.requestPermission(
      alert: true,
      badge: true,
      sound: false,
    );
    if (![
      AuthorizationStatus.authorized,
      AuthorizationStatus.provisional,
    ].contains(permissions.authorizationStatus)) {
      throw const PushIssue('notification_permission_denied');
    }
    final token = await client.getToken(vapidKey: kIsWeb ? vapidKey : null);
    if (token == null) {
      throw const PushIssue('notification_registration_unavailable');
    }
    await register(token);
    await _refresh?.cancel();
    _refresh = client.onTokenRefresh.listen((value) async {
      try {
        await register(value);
      } catch (_) {
        /* The next sign-in attempts registration again. */
      }
    });
    return token;
  }

  Future<void> detach() async {
    await _refresh?.cancel();
    _refresh = null;
  }

  Future<void> stop() async {
    await detach();
    if (configured) {
      final client = await _messaging();
      await client.deleteToken();
    }
  }
}

/// The listener belongs to the app, not the device token. It cannot prompt
/// for permissions and does not capture the user signed in at startup.
class NotificationTaps {
  late final StreamSubscription<RemoteMessage> _opened;
  bool _ignoreInitial = false;

  NotificationTaps(
    Stream<RemoteMessage> opened,
    Future<RemoteMessage?> Function() initial,
    void Function(Object?) open,
  ) {
    _opened = opened.listen((message) {
      _ignoreInitial = true;
      open(message.data['task_id']);
    });
    unawaited(_launch(initial, open));
  }

  Future<void> _launch(
    Future<RemoteMessage?> Function() initial,
    void Function(Object?) open,
  ) async {
    final RemoteMessage? message;
    try {
      message = await initial();
    } catch (_) {
      // Firebase availability must not block app startup or manual inbox use.
      return;
    }
    if (!_ignoreInitial && message != null) open(message.data['task_id']);
  }

  void dispose() {
    _ignoreInitial = true;
    unawaited(_opened.cancel());
  }
}

class PushIssue implements Exception {
  final String code;
  const PushIssue(this.code);
}
