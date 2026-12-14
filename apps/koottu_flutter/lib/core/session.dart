import 'dart:async';
import 'notifications.dart';
import 'sync_policy.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:koottu_io/koottu_io.dart' as io;
import 'package:uuid/uuid.dart';
import 'api_issue.dart';
import 'phone.dart';

export 'api_issue.dart';

typedef Json = Map<String, dynamic>;
final sessionProvider = ChangeNotifierProvider<Session>((ref) => Session());
const uuid = Uuid();
const developerDemo = bool.fromEnvironment("KOOTTU_DEVELOPER_DEMO");

class Session extends ChangeNotifier {
  String? token;
  String? selectedGroup;
  Json? me;
  String language = 'en';
  bool ready = false, demo = false;
  String? offlineAt, startupError;
  bool sessionExpired = false;
  String expiredRole = 'leader';
  int generation = 0;
  bool phoneEnabled = false;
  String authUrl = const String.fromEnvironment('SUPABASE_URL');
  String authKey = const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
  Future<void> configuration() async {
    final cfg = await request('GET', '/config');
    if (cfg['demo'] == true && !developerDemo) {
      throw const ApiIssue('field_server_required', 503);
    }
    demo = developerDemo && cfg['demo'] == true;
    phoneEnabled = !demo && cfg['phone_enabled'] == true;
    if (!demo) {
      final url = cfg['supabase_url']?.toString() ?? '';
      final key = cfg['publishable_key']?.toString() ?? '';
      if (url.isNotEmpty && Uri.tryParse(url)?.scheme == 'https') authUrl = url;
      if (key.isNotEmpty) authKey = key;
      await io.writeLocal(
        'authConfig',
        jsonEncode({'url': authUrl, 'key': authKey}),
      );
    }
  }

  Future<Json> auth(
    String method,
    String path,
    Json body, {
    String? bearer,
  }) async {
    if (authKey.isEmpty || Uri.tryParse(authUrl)?.scheme != 'https') {
      throw const ApiIssue('live_auth_not_configured', 503);
    }
    final res = await io.send(method, '$authUrl/auth/v1/$path', {
      'apikey': authKey,
      'Content-Type': 'application/json',
      if (bearer != null) 'Authorization': 'Bearer $bearer',
    }, json: method == 'GET' ? null : body);
    if (res.$1 < 200 || res.$1 >= 300) {
      throw ApiIssue(
        res.$2['error_code']?.toString() ?? 'auth_request_failed',
        res.$1,
      );
    }
    return res.$2;
  }

  Future<void> sendCode(String contact, {bool recovery = false}) async {
    if (!contact.contains('@')) {
      final phone = normalizeMobile(contact);
      if (recovery) throw const ApiIssue('phone_unavailable', 422);
      await _mobileRequest(() async {
        await configuration();
        _requireSms();
        await auth('POST', 'otp', {
          'phone': phone,
          'channel': 'sms',
          'create_user': true,
        });
      });
      return;
    }
    await configuration();
    await auth('POST', recovery ? 'recover' : 'otp', {
      'email': contact.trim(),
      if (!recovery) 'create_user': true,
    });
  }

  Future<void> verifyCode(
    String contact,
    String code, {
    String? newPassword,
  }) async {
    if (!contact.contains('@')) {
      _requireSms();
      if (newPassword != null) throw const ApiIssue('phone_unavailable', 422);
      final phone = normalizeMobile(contact);
      final initial = generation;
      final response = await _mobileRequest(() async {
        final result = await auth('POST', 'verify', {
          'phone': phone,
          'token': smsCode(code),
          'type': 'sms',
        });
        final access = result['access_token'];
        final uid = access is String ? sessionSubject(access) : null;
        if (uid == null || !confirmedMobile(result['user'], uid, phone)) {
          throw const ApiIssue('sms_invalid_or_expired', 401);
        }
        return result;
      });
      if (initial != generation) throw const ApiIssue('session_changed', 409);
      await useSession(response);
      return;
    }
    final result = await auth('POST', 'verify', {
      'email': contact.trim(),
      'token': code.trim(),
      'type': newPassword != null ? 'recovery' : 'email',
    });
    if (newPassword != null) {
      await auth('PUT', 'user', {
        'password': newPassword,
      }, bearer: result['access_token']);
    }
    await useSession(result);
  }

  void _requireSms() {
    if (demo || !phoneEnabled) throw const ApiIssue('phone_unavailable', 422);
  }

  Future<T> _mobileRequest<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } catch (error) {
      throw smsIssue(error);
    }
  }

  /// Linking uses the signed-in user's Auth session. A phone sign-in on an
  /// unlinked number would create a different account with no memberships.
  Future<void> linkMobile(String input, {String? code}) async {
    _requireSms();
    final phone = normalizeMobile(input);
    final uid = person, bearer = token, initial = generation;
    if (uid.isEmpty || bearer == null || sessionSubject(bearer) != uid) {
      throw const ApiIssue('phone_reauthenticate', 401);
    }
    void stillSignedIn() {
      if (person != uid || generation != initial || bearer != token) {
        throw const ApiIssue('session_changed', 409);
      }
    }

    await _mobileRequest(() async {
      final current = await auth('GET', 'user', {}, bearer: bearer);
      stillSignedIn();
      if (current['id'] != uid || current['email_confirmed_at'] == null) {
        throw const ApiIssue('phone_reauthenticate', 401);
      }
      if (confirmedMobile(current, uid, phone)) {
        // A previous verification may have completed despite a lost response.
        await _showMobileLinked();
        return;
      }
      if (current['phone']?.toString().isNotEmpty == true) {
        throw const ApiIssue('phone_already_registered', 409);
      }
      if (code == null) {
        final pending = await auth('PUT', 'user', {
          'phone': phone,
        }, bearer: bearer);
        stillSignedIn();
        if (pending['id'] != uid) {
          throw const ApiIssue('phone_link_failed', 409);
        }
        return;
      }
      final result = await auth('POST', 'verify', {
        'phone': phone,
        'token': smsCode(code),
        'type': 'phone_change',
      }, bearer: bearer);
      stillSignedIn();
      // Never adopt the identity returned for a pending phone change. Check the
      // response and independently re-read the original authenticated account.
      if (!confirmedMobile(result['user'], uid, phone)) {
        throw const ApiIssue('phone_link_failed', 409);
      }
      final updated = await auth('GET', 'user', {}, bearer: bearer);
      stillSignedIn();
      if (!confirmedMobile(updated, uid, phone)) {
        throw const ApiIssue('phone_link_failed', 409);
      }
      await _showMobileLinked();
    });
  }

  Future<void> _showMobileLinked() async {
    me = {...me!, 'phone_linked': true};
    notifyListeners();
    await io.writeLocal('identity', jsonEncode(me));
  }

  Future<void> useSession(Json result) async {
    final access = result['access_token'];
    if (access is! String || access.isEmpty) {
      throw const ApiIssue('verification_required', 401);
    }
    await _locking;
    if (token != null) await signOut(discardWork: false);
    generation++;
    selectedGroup = null;
    me = null;
    token = access;
    try {
      await identity(renewSession: false);
      await vault.write(key: 'koottu.session', value: token);
      if (result['refresh_token'] is String) {
        await vault.write(
          key: 'koottu.refresh',
          value: result['refresh_token'],
        );
      }
      await io.writeLocal('demo', demo.toString());
      sessionExpired = false;
      notifyListeners();
    } catch (_) {
      await lockSession();
      rethrow;
    }
  }

  Future<bool>? _refreshing;
  Future<bool> refreshToken() =>
      _refreshing ??= _renew().whenComplete(() => _refreshing = null);
  Future<bool> _renew() async {
    if (demo) return false;
    final original = token;
    final refresh = await vault.read(key: 'koottu.refresh');
    if (refresh == null || original == null) return false;
    final auth = authUrl, key = authKey;
    final result = await io.send(
      'POST',
      '$auth/auth/v1/token?grant_type=refresh_token',
      {'apikey': key, 'Content-Type': 'application/json'},
      json: {'refresh_token': refresh},
    );
    if (original != token) return false;
    if ([400, 401, 403].contains(result.$1)) return false;
    if (result.$1 != 200) {
      throw ApiIssue('auth_temporarily_unavailable', result.$1);
    }
    token = result.$2['access_token'] as String;
    await vault.write(key: 'koottu.session', value: token);
    await vault.write(
      key: 'koottu.refresh',
      value: result.$2['refresh_token'] as String,
    );
    return true;
  }

  final vault = const FlutterSecureStorage();
  String get role => me?['role'] ?? '';
  String get person => me?['profile']?['id'] ?? '';
  String get base {
    const value = String.fromEnvironment('API_BASE_URL');
    if (value.isNotEmpty &&
        (developerDemo || Uri.tryParse(value)?.scheme == 'https')) {
      return value;
    }
    if (kIsWeb &&
        (developerDemo ||
            Uri.base.scheme == 'https' ||
            Uri.base.host == 'localhost' ||
            Uri.base.host == '127.0.0.1')) {
      return Uri.base.origin;
    }
    if (developerDemo) return 'http://10.0.2.2:8031';
    throw const ApiIssue('https_api_required', 503);
  }

  Future<void> start() async {
    startupError = null;
    try {
      language = await io.readLocal('language') ?? 'en';
      selectedGroup = await io.readLocal('selectedGroup');
      if (selectedGroup == '') selectedGroup = null;
      token = await vault.read(key: 'koottu.session');
      demo = developerDemo && await io.readLocal('demo') == 'true';
      final config = await io.readLocal('authConfig');
      if (config != null) {
        final saved = jsonDecode(config);
        authUrl = saved['url'];
        authKey = saved['key'];
      }
      if (token != null) {
        final cached = await io.readLocal('identity');
        if (cached != null) {
          final record = jsonDecode(cached);
          if (sessionSubject(token!) == record['profile']?['id']) me = record;
        }
        try {
          await identity();
        } on ApiIssue catch (e) {
          if (e.code == 'account_removal_pending') {
            await signOut();
          }
        }
      }
      try {
        await configuration();
        if (!demo &&
            token != null &&
            preferences['notify'] == true &&
            await vault.read(key: 'koottu.device') != null) {
          try {
            await configurePush(true);
          } catch (_) {
            /* The inbox remains available. */
          }
        }
        await io.writeLocal('demo', demo.toString());
      } on ApiIssue catch (_) {}
    } catch (_) {
      startupError = "persistent_storage_unavailable";
    } finally {
      ready = true;
      notifyListeners();
    }
  }

  Future<void> identity({bool renewSession = true}) async {
    final linkedUser = me?['phone_linked'] == true ? person : null;
    try {
      me = await request('GET', '/me', renewSession: renewSession);
    } on ApiIssue catch (e) {
      if (e.code == 'group_forbidden' && selectedGroup != null) {
        selectedGroup = null;
        await io.writeLocal('selectedGroup', '');
        me = await request('GET', '/me', renewSession: renewSession);
      } else {
        rethrow;
      }
    }
    // The existing JWT predates a phone change until Auth rotates it. Retain
    // only this UI hint for the same identity. It grants no permissions.
    if (linkedUser == person) me?['phone_linked'] = true;
    language = me?['profile']?['locale'] ?? language;
    if (!developerDemo && me?['environment'] == 'demo') {
      throw const ApiIssue('field_server_required', 503);
    }
    demo = developerDemo && me?['environment'] == 'demo';
    await io.writeLocal('identity', jsonEncode(me));
    notifyListeners();
  }

  Future<void> login(String email, String password) async {
    await configuration();
    if (developerDemo && demo) {
      final result = await request(
        'POST',
        '/auth/demo',
        body: {'email': email, 'password': password},
      );
      await useSession(result);
    } else {
      final result = await auth('POST', 'token?grant_type=password', {
        'email': email,
        'password': password,
      });
      await useSession(result);
    }
  }

  Json get preferences {
    final values = me?['profile']?['preferences'] ?? {};
    return {
      for (final key in ['timezone', 'quiet_start', 'quiet_end', 'notify'])
        if (values[key] != null) key: values[key],
    };
  }

  Future<void> clearGroup() async {
    if (selectedGroup != null) generation++;
    selectedGroup = null;
    await io.writeLocal('selectedGroup', '');
    await identity();
  }

  List<String> get steps => List<String>.from(me?['steps'] ?? []);
  Future<void> selectGroup(String id) async {
    if (selectedGroup != id) generation++;
    selectedGroup = id;
    await identity();
    await io.writeLocal('selectedGroup', id);
  }

  Future<void> setLanguage(String code) async {
    language = code;
    await io.writeLocal('language', code);
    notifyListeners();
    if (token != null) {
      await request('POST', '/me/preferences', body: {'locale': code});
    }
  }

  final notifications = DeviceNotifications();
  Future<void>? _retiringDevice;
  Future<void> _retirePreviousDevice() => _retiringDevice ??=
      _finishDeviceRetirement().whenComplete(() => _retiringDevice = null);

  Future<void> _finishDeviceRetirement() async {
    if (!DeviceNotifications.configured ||
        await vault.read(key: 'koottu.retireDevice') == null) {
      return;
    }
    await notifications.stop();
    await vault.delete(key: 'koottu.retireDevice');
  }

  Future<void> configurePush(bool enabled) async {
    if (demo) return;
    if (!DeviceNotifications.configured) {
      if (enabled) {
        throw const ApiIssue('notification_registration_unavailable', 503);
      }
      return;
    }
    if (enabled) {
      final owner = person;
      void checkOwner() {
        if (owner.isEmpty || person != owner || token == null) {
          throw const ApiIssue('session_changed', 409);
        }
      }

      await _retirePreviousDevice();
      Future<void> register(String value) async {
        final old = await vault.read(key: 'koottu.device');
        checkOwner();
        if (old != null && old != value) {
          await request('POST', '/devices/unregister', body: {'token': old});
        }
        checkOwner();
        await request('POST', '/devices/register', body: {'token': value});
        checkOwner();
        await vault.write(key: 'koottu.device', value: value);
      }

      try {
        await notifications.enable(register);
      } on ApiIssue catch (e) {
        if (e.code != 'device_already_registered') rethrow;
        // A previous account can still own this installation's old FCM token.
        // Obtain a fresh provider token without claiming the previous one.
        await notifications.stop();
        checkOwner();
        await notifications.enable(register);
      }
    } else {
      final value = await vault.read(key: 'koottu.device');
      if (value == null) return;
      await vault.write(key: 'koottu.retireDevice', value: '1');
      try {
        if (token != null) {
          await request('POST', '/devices/unregister', body: {'token': value});
        }
      } finally {
        await vault.delete(key: 'koottu.device');
        await _retirePreviousDevice();
      }
    }
  }

  Future<void> signOut({bool discardWork = true}) async {
    final owner = person;
    try {
      await configurePush(false);
    } catch (_) {
      /* Always clear the local account on a shared phone. */
    }
    if (!demo && token != null) {
      try {
        await auth('POST', 'logout?scope=local', {}, bearer: token);
      } catch (_) {
        /* Local sign-out also works offline. */
      }
    }
    await lockSession(owner: owner, discardWork: discardWork, expired: false);
  }

  Future<void>? _locking;
  Future<void> lockSession({
    String? owner,
    bool discardWork = false,
    bool expired = true,
  }) => _locking ??= _lock(
    owner,
    discardWork,
    expired,
  ).whenComplete(() => _locking = null);

  Future<void> _lock(String? owner, bool discardWork, bool expired) async {
    final subject = owner ?? person;
    if (role.isNotEmpty) expiredRole = role;
    token = null;
    me = null;
    selectedGroup = null;
    offlineAt = null;
    generation++;
    sessionExpired = expired;
    notifyListeners();
    await notifications.detach();
    await vault.delete(key: 'koottu.session');
    await vault.delete(key: 'koottu.refresh');
    if (await vault.read(key: 'koottu.device') != null) {
      await vault.write(key: 'koottu.retireDevice', value: '1');
    }
    await vault.delete(key: 'koottu.device');
    await io.forgetSession(subject, discardWork: discardWork);
    try {
      await _retirePreviousDevice();
    } catch (_) {
      // Retry provider retirement before this installation registers again.
    }
  }

  Future<Json> request(
    String method,
    String path, {
    Json? body,
    String? key,
    Uint8List? bytes,
    String? mime,
    bool renewSession = true,
  }) async {
    final epoch = generation, bearer = token;
    final headers = {
      'Content-Type': mime ?? 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
      'X-Group-ID': ?selectedGroup,
      if (method != 'GET') 'Idempotency-Key': key ?? uuid.v4(),
    };
    try {
      var res = await io.send(
        method,
        '$base/v1$path',
        headers,
        json: body,
        bytes: bytes,
      );
      if (epoch != generation) throw const ApiIssue('session_changed', 409);
      if (res.$1 == 401 && renewSession && bearer != null) {
        final renewed = !demo && (token != bearer || await refreshToken());
        if (epoch != generation) throw const ApiIssue('session_changed', 409);
        if (renewed) {
          headers['Authorization'] = 'Bearer $token';
          res = await io.send(
            method,
            '$base/v1$path',
            headers,
            json: body,
            bytes: bytes,
          );
        }
        if (epoch != generation) throw const ApiIssue('session_changed', 409);
        if (res.$1 == 401) {
          await lockSession();
          throw const ApiIssue('session_expired', 401);
        }
      }
      if (res.$1 >= 400) {
        throw ApiIssue(res.$2['code'] ?? 'request_failed', res.$1);
      }
      return Map<String, dynamic>.from(res.$2['data'] ?? {});
    } on ApiIssue {
      rethrow;
    } catch (_) {
      throw const ApiIssue('connection_unavailable', 0);
    }
  }

  Future<Json> read(String path) async {
    // Sharing consent, evidence and revocation state must be checked live.
    if (path == '/capability-links' || path.endsWith('/experience')) {
      final data = await request('GET', path);
      offlineAt = null;
      return data;
    }
    final key = 'cache:$person:${me?['group']?['id']}:$path';
    try {
      final data = await request('GET', path);
      if (person.isNotEmpty &&
          !path.startsWith('/review') &&
          !path.startsWith('/assist')) {
        await io.writeLocal(
          key,
          jsonEncode({'at': DateTime.now().toIso8601String(), 'data': data}),
        );
      }
      offlineAt = null;
      return data;
    } on ApiIssue catch (e) {
      if (e.status != 0 || token == null) rethrow;
      final saved = await io.readLocal(key);
      if (saved == null) rethrow;
      final cached = jsonDecode(saved);
      offlineAt = cached['at'];
      return Map<String, dynamic>.from(cached['data']);
    }
  }

  String get _scope => '$person:${me?['group']?['id'] ?? ''}';
  Future<void> saveDraft(String name, Json data) =>
      io.writeLocal('draft:$_scope:$name', jsonEncode(data));
  Future<Json> draft(String name) async => Map<String, dynamic>.from(
    jsonDecode(await io.readLocal('draft:$_scope:$name') ?? '{}'),
  );
  Future<void> clearDraft(String name) => saveDraft(name, {});

  String get _queuePrefix => 'progress:$_scope:';
  Future<List<Json>> queue() async => [
    for (final raw in await io.recordsWithPrefix(_queuePrefix))
      Map<String, dynamic>.from(jsonDecode(raw)),
  ];
  Future<void> enqueueProgress(String batch, Json progress) =>
      io.insertLocalOnce(
        '$_queuePrefix${progress['event_id']}',
        jsonEncode({
          'id': progress['event_id'],
          'state': 'queued',
          'batch_id': batch,
          'progress': progress,
        }),
      );

  Future<void> enqueueDraft(String key, Json body) => io.insertLocalOnce(
    '$_queuePrefix$key',
    jsonEncode({'id': key, 'kind': 'draft', 'state': 'queued', 'body': body}),
  );
  Future<void> enqueueVoice(String name, String key) => io.insertLocalOnce(
    '$_queuePrefix$key',
    jsonEncode({
      'id': key,
      'kind': 'audio',
      'state': 'queued',
      'draft': name,
      'language': language,
      'speech_key': uuid.v4(),
    }),
  );
  Future<Json?> queued(String key) async {
    final raw = await io.readLocal('$_queuePrefix$key');
    return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw));
  }

  Future<void>? _syncing;
  Future<void> synchronize({bool retryFailed = false}) =>
      _syncing ??= _drain(retryFailed).whenComplete(() => _syncing = null);
  Future<void> _drain(bool retryFailed) async {
    if (person.isEmpty || me?['group'] == null) return;
    final prefix = _queuePrefix;
    for (final previous in await io.recordsWithPrefix(prefix)) {
      if (prefix != _queuePrefix) return;
      final item = Map<String, dynamic>.from(jsonDecode(previous));
      if (!canSyncItem(
        item,
        DateTime.now().toUtc(),
        retryFailed: retryFailed,
      )) {
        continue;
      }
      final localKey = '$prefix${item['id']}';
      final sending = jsonEncode({
        ...item,
        'state': 'uploading',
        'attempt': uuid.v4(),
        'lease_until': DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 3))
            .toIso8601String(),
      });
      if (await io.replaceLocal(localKey, previous, sending) != 1) continue;
      // A restart or a background retry can finish while the queue is open.
      // Publish only persisted changes for the active owner and group.
      Future<void> finish() async {
        final result = jsonEncode(item);
        final saved = await io.replaceLocal(localKey, sending, result);
        if (saved == 1 && result != previous && prefix == _queuePrefix) {
          notifyListeners();
        }
      }

      bool offline = false;
      try {
        if (item['kind'] == 'draft') {
          final saved = await request(
            'POST',
            '/orders',
            body: Map<String, dynamic>.from(item['body']),
            key: item['id'],
          );
          if (prefix != _queuePrefix) return;
          final draftState = await draft('order');
          if (draftState['key'] == item['id'] && draftState['order'] == null) {
            await saveDraft('order', {
              ...draftState,
              'order': saved['id'],
              'version': saved['version'],
            });
          }
          item['order'] = saved['id'];
        } else if (item['kind'] == 'audio') {
          final recording = await draft(item['draft']);
          if (recording['key'] != item['id'] || recording['bytes'] == null) {
            item['state'] = 'superseded';
              await finish();
            continue;
          }
          final file = await upload(
            base64Decode(recording['bytes']),
            'audio/wav',
            key: item['id'],
          );
          if (prefix != _queuePrefix) return;
          final result = await request(
            'POST',
            '/speech/transcribe',
            body: {'media_id': file['id'], 'language': item['language']},
            key: item['speech_key'],
          );
          if (prefix != _queuePrefix) return;
          final current = await draft(item['draft']);
          if (current['key'] == item['id']) {
            await saveDraft(item['draft'], {
              ...current,
              'media': file['id'],
              'transcript': result['transcript'],
            });
          }
        } else {
          await request(
            'POST',
            '/sync/events',
            body: {'batch_id': item['batch_id'], 'progress': item['progress']},
            key: item['id'],
          );
        }
        item['state'] = 'synced';
        item.remove('reason');
        item.remove('retry_at');
        item.remove('attempts');
      } on ApiIssue catch (e) {
        if (prefix != _queuePrefix) {
          // The original owner can retry using the existing idempotency key.
          await io.replaceLocal(localKey, sending, previous);
          return;
        }
        offline = e.status == 0;
        final transient = e.status == 429 || e.status >= 500;
        final previousAttempts = retryFailed && item['state'] == 'failed'
            ? 0
            : item['attempts'] as int? ?? 0;
        final attempts = offline ? previousAttempts : previousAttempts + 1;
        item['attempts'] = attempts;
        if (offline) {
          item['state'] = 'queued';
        } else if (e.status == 409) {
          item['state'] = 'conflict';
        } else if (transient && attempts < 5) {
          item['state'] = 'queued';
          item['retry_at'] = DateTime.now()
              .toUtc()
              .add(Duration(seconds: 10 * (1 << attempts)))
              .toIso8601String();
        } else {
          item['state'] = 'failed';
        }
        item['reason'] = e.code;
      }
      if (prefix != _queuePrefix) return;
      await finish();
      if (offline) break;
    }
  }

  Future<Json> upload(Uint8List bytes, String mime, {String? key}) async {
    final scope = _scope;
    final file = await request(
      'POST',
      '/media/upload-intent',
      body: {'mime': mime, 'size': bytes.length},
      key: key,
    );
    if (scope != _scope) throw const ApiIssue('session_changed', 409);
    await request(
      'PUT',
      '/media/${file['id']}/content',
      bytes: bytes,
      mime: mime,
    );
    return file;
  }
}
