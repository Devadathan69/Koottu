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
import 'digits.dart';
import 'language.dart' show Words;
import 'phone.dart';
import 'pilot_origin.dart';

export 'api_issue.dart';

typedef Json = Map<String, dynamic>;
final sessionProvider = ChangeNotifierProvider<Session>((ref) => Session());
const uuid = Uuid();
const developerDemo = bool.fromEnvironment("KOOTTU_DEVELOPER_DEMO");

// An upstream error page or malformed JSON envelope is a server failure.
// Preserve its retry policy instead of misclassifying it as a disconnected phone.
Json apiData(int status, Json response) {
  if (status >= 400) {
    final code = response['code'];
    throw ApiIssue(
      code is String && code.isNotEmpty ? code : 'request_failed',
      status,
    );
  }
  final data = response['data'];
  if (data == null) return {};
  if (data is! Json) throw const ApiIssue('request_failed', 502);
  return data;
}

class Session extends ChangeNotifier {
  String? token;
  String? selectedGroup;
  Json? me;
  String language = 'en';
  // A language selected on this device, including before OTP sign-in, takes
  // precedence over a new profile's default and subsequent group refreshes.
  String? _deviceLanguage;

  void _resolveLanguage() {
    final code = _deviceLanguage ?? me?['profile']?['locale'];
    language = Words.languageNames.containsKey(code) ? code as String : 'en';
  }

  // Like the text scale, this is a preference for this device. It grants
  // no extra access and includes no account or group data.
  bool simpleMode = false;
  Future<void> setSimpleMode(bool on) async {
    if (simpleMode == on) return;
    try {
      await syncStore.write('simpleMode', on.toString());
    } catch (_) {
      throw const ApiIssue('persistent_storage_unavailable', 0);
    }
    simpleMode = on;
    notifyListeners();
  }

  bool ready = false, demo = false;
  String? offlineAt, startupError;
  // Concurrent loads can finish in any order. Keep freshness with the actual
  // response, outside the JSON which may be reused in an edit or a retry.
  final _offlineCopies = Expando<String>();
  String? cachedAt(Json response) => _offlineCopies[response];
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
    final res = await io.send(
      method,
      '$authUrl/auth/v1/$path',
      {
        'apikey': authKey,
        'Content-Type': 'application/json',
        if (bearer != null) 'Authorization': 'Bearer $bearer',
      },
      json: method == 'GET' ? null : body,
      followRedirects: !_api.enabled,
    );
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
    final initial = generation;
    if (!contact.contains('@')) {
      _requireSms();
      if (newPassword != null) throw const ApiIssue('phone_unavailable', 422);
      final phone = normalizeMobile(contact);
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
      'token': normalizeDigits(code.trim()),
      'type': newPassword != null ? 'recovery' : 'email',
    });
    _checkSession(initial);
    if (newPassword != null) {
      final access = result['access_token'];
      if (access is! String || access.isEmpty) {
        throw const ApiIssue('verification_required', 401);
      }
      await auth('PUT', 'user', {'password': newPassword}, bearer: access);
      _checkSession(initial);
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
    await syncStore.write('identity', jsonEncode(me));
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
      followRedirects: !_api.enabled,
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
  final _api = PilotOrigin(
    const String.fromEnvironment('API_BASE_URL'),
    nativeAndroid:
        !kIsWeb &&
        !developerDemo &&
        defaultTargetPlatform == TargetPlatform.android,
  );
  String get base {
    final value = _api.value;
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
      final originReady = _api.ready;
      final savedLanguage = await syncStore.read('language');
      _deviceLanguage = Words.languageNames.containsKey(savedLanguage)
          ? savedLanguage
          : null;
      _resolveLanguage();
      simpleMode = await syncStore.read('simpleMode') == 'true';
      // The identity and selected group must come from the same account and
      // the same successful /me response, even after an interrupted switch.
      selectedGroup = null;
      me = null;
      token = await vault.read(key: 'koottu.session');
      demo = developerDemo && await io.readLocal('demo') == 'true';
      final config = await io.readLocal('authConfig');
      if (config != null) {
        final saved = jsonDecode(config);
        authUrl = saved['url'];
        authKey = saved['key'];
      }
      await originReady;
      if (token != null) {
        final cached = await syncStore.read('identity');
        if (cached != null) {
          final record = jsonDecode(cached);
          final owner = sessionSubject(token!);
          if (owner != null && owner == record['profile']?['id']) {
            me = record;
            _resolveLanguage();
            selectedGroup = record['group']?['id'];
          }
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

  void _checkSession(int epoch) {
    if (generation != epoch) throw const ApiIssue('session_changed', 409);
  }

  Future<void> identity({bool renewSession = true}) async {
    final group = selectedGroup;
    try {
      await _loadIdentity(group, renewSession: renewSession);
    } on ApiIssue catch (e) {
      if (e.code != 'group_forbidden' ||
          group == null ||
          selectedGroup != group) {
        rethrow;
      }
      await clearGroup();
    }
  }

  int _identityRequest = 0;

  @protected
  Future<Json> fetchIdentity(String? group, {required bool renewSession}) =>
      _sendRequest('GET', '/me', group: group, renewSession: renewSession);

  Future<void> _loadIdentity(String? group, {bool renewSession = true}) async {
    final epoch = generation, attempt = ++_identityRequest;
    // Send the candidate only on this request. Ordinary reads, writes and
    // background sync continue in the current group until the switch commits.
    final result = await fetchIdentity(group, renewSession: renewSession);
    _checkSession(epoch);
    final resolved = result['group']?['id'] as String?;
    final subject = result['profile']?['id'];
    if (attempt != _identityRequest ||
        subject is! String ||
        subject.isEmpty ||
        (person.isNotEmpty && person != subject) ||
        (group != null && resolved != group)) {
      throw const ApiIssue('session_changed', 409);
    }
    if (!developerDemo && result['environment'] == 'demo') {
      throw const ApiIssue('field_server_required', 503);
    }
    // The existing JWT predates a phone change until Auth rotates it. Retain
    // only this UI hint for the same identity. It grants no permissions.
    final linked = me?['phone_linked'] == true && person == subject;
    if (selectedGroup != resolved || role != result['role']) {
      generation++;
      offlineAt = null;
    }
    selectedGroup = resolved;
    me = {...result, if (linked) 'phone_linked': true};
    _resolveLanguage();
    demo = developerDemo && result['environment'] == 'demo';
    final active = generation;
    await syncStore.write('identity', jsonEncode(me));
    _checkSession(active);
    notifyListeners();
  }

  Future<void> login(String email, String password) async {
    final initial = generation;
    await configuration();
    _checkSession(initial);
    if (developerDemo && demo) {
      final result = await request(
        'POST',
        '/auth/demo',
        body: {'email': email, 'password': password},
      );
      _checkSession(initial);
      await useSession(result);
    } else {
      final result = await auth('POST', 'token?grant_type=password', {
        'email': email,
        'password': password,
      });
      _checkSession(initial);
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
    // A confirmed leave or revocation must clear the local scope even when
    // the subsequent fetch of remaining memberships fails while offline.
    final previous = selectedGroup;
    final active = ++generation;
    selectedGroup = null;
    offlineAt = null;
    if (me != null) {
      me = {
        ...me!,
        'group': null,
        'role': 'buyer',
        'granted_role': 'buyer',
        'steps': [],
        'memberships': [
          for (final m in me?['memberships'] ?? [])
            if (m['group_id'] != previous) m,
        ],
      };
      await syncStore.write('identity', jsonEncode(me));
      _checkSession(active);
      notifyListeners();
    }
    await _loadIdentity(null);
  }

  List<String> get steps => List<String>.from(me?['steps'] ?? []);
  Future<void> selectGroup(String id) => _loadIdentity(id);

  String invitationCode(String input) {
    var code = input.trim();
    if (code.contains('://')) {
      final origin = Uri.parse(base).origin;
      // Both addresses refer to the same pilot. Other deployments must never
      // submit a pasted pilot invitation to a different API.
      final origins = pilotOrigins.contains(origin) ? pilotOrigins : {origin};
      for (final prefix in [
        for (final host in origins) ...[
          '$host/join#/invite/',
          '$host/#/invite/',
        ],
      ]) {
        if (code.startsWith(prefix)) {
          code = code.substring(prefix.length);
          break;
        }
      }
    }
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(code)) {
      throw const ApiIssue('invite_invalid', 422);
    }
    return code;
  }

  Future<void> respondToInvite(String input, String decision) async {
    final epoch = generation;
    final code = invitationCode(input);
    // Retrying a one-time invitation after a dropped acknowledgement must
    // retrieve the original receipt, including after restarting the app.
    final key = uuid.v5(
      Namespace.url.value,
      'koottu/invite/$person/$code/$decision',
    );
    final reply = await request(
      'POST',
      '/invites/respond',
      body: {'token': code, 'decision': decision},
      key: key,
    );
    _checkSession(epoch);
    if (decision == 'accept') await selectGroup(reply['group_id']);
  }

  Future<void> setLanguage(String code) async {
    if (!Words.languageNames.containsKey(code)) {
      throw ArgumentError.value(code, 'code', 'Unsupported language');
    }
    final active = generation;
    try {
      await syncStore.write('language', code);
    } catch (_) {
      throw const ApiIssue('persistent_storage_unavailable', 0);
    }
    _deviceLanguage = language = code;
    notifyListeners();
    if (token != null && active == generation && me?['needs_consent'] != true) {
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
  }) => _sendRequest(
    method,
    path,
    group: selectedGroup ?? me?['group']?['id'],
    body: body,
    key: key,
    bytes: bytes,
    mime: mime,
    renewSession: renewSession,
  );

  Future<Json> _sendRequest(
    String method,
    String path, {
    required String? group,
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
      'X-Group-ID': ?group,
      if (method != 'GET') 'Idempotency-Key': key ?? uuid.v4(),
    };
    try {
      if (_api.enabled) {
        await _api.ready;
        _checkSession(epoch);
      }
      final url = '$base/v1$path';
      var res = await io.send(
        method,
        url,
        headers,
        json: body,
        bytes: bytes,
        followRedirects: !_api.enabled,
      );
      if (epoch != generation) throw const ApiIssue('session_changed', 409);
      if (res.$1 == 401 && renewSession && bearer != null) {
        final renewed = !demo && (token != bearer || await refreshToken());
        if (epoch != generation) throw const ApiIssue('session_changed', 409);
        if (renewed) {
          headers['Authorization'] = 'Bearer $token';
          res = await io.send(
            method,
            url,
            headers,
            json: body,
            bytes: bytes,
            followRedirects: !_api.enabled,
          );
        }
        if (epoch != generation) throw const ApiIssue('session_changed', 409);
        if (res.$1 == 401) {
          await lockSession();
          throw const ApiIssue('session_expired', 401);
        }
      }
      return apiData(res.$1, res.$2);
    } on ApiIssue {
      rethrow;
    } catch (_) {
      _checkSession(epoch);
      throw const ApiIssue('connection_unavailable', 0);
    }
  }

  Future<Json> read(String path) async {
    final epoch = generation;
    // Sharing consent, evidence and revocation state must be checked live.
    if (path == '/capability-links' || path.endsWith('/experience')) {
      final data = await request('GET', path);
      _checkSession(epoch);
      offlineAt = null;
      return data;
    }
    final key = 'cache:$person:${me?['group']?['id']}:$path';
    try {
      final data = await request('GET', path);
      _checkSession(epoch);
      if (person.isNotEmpty &&
          !path.startsWith('/review') &&
          !path.startsWith('/assist')) {
        await syncStore.write(
          key,
          jsonEncode({
            'at': DateTime.now().toIso8601String(),
            'data': {...data}..remove('join_requests'),
          }),
        );
      }
      _checkSession(epoch);
      offlineAt = null;
      return data;
    } on ApiIssue catch (e) {
      if (e.status != 0 || token == null) rethrow;
      _checkSession(epoch);
      final saved = await syncStore.read(key);
      _checkSession(epoch);
      if (saved == null) rethrow;
      final cached = jsonDecode(saved);
      offlineAt = cached['at'];
      final copy = Map<String, dynamic>.from(cached['data']);
      _offlineCopies[copy] = offlineAt;
      return copy;
    }
  }

  String get _scope => '$person:${me?['group']?['id'] ?? ''}';
  Future<void> saveDraft(String name, Json data) =>
      syncStore.write('draft:$_scope:$name', jsonEncode(data));
  Future<Json> draft(String name) async {
    final epoch = generation;
    final value = await syncStore.read('draft:$_scope:$name');
    _checkSession(epoch);
    return Map<String, dynamic>.from(jsonDecode(value ?? '{}'));
  }

  Future<void> clearDraft(String name) => saveDraft(name, {});

  String get _queuePrefix => 'progress:$_scope:';
  @protected
  io.LocalRecords get syncStore => io.localRecords;

  Future<List<Json>> queue() async {
    final scope = _queuePrefix, epoch = generation;
    final rows = await syncStore.valuesFor(scope);
    if (epoch != generation || scope != _queuePrefix) return [];
    return [
      for (final raw in rows)
        decodeQueueItem(raw) ?? {'state': 'failed', 'reason': 'request_failed'},
    ];
  }

  Future<void> enqueueProgress(String batch, Json progress) =>
      syncStore.insertOnce(
        '$_queuePrefix${progress['event_id']}',
        jsonEncode({
          'id': progress['event_id'],
          'state': 'queued',
          'batch_id': batch,
          'progress': progress,
        }),
      );

  Future<void> enqueueDraft(String key, Json body) => syncStore.insertOnce(
    '$_queuePrefix$key',
    jsonEncode({'id': key, 'kind': 'draft', 'state': 'queued', 'body': body}),
  );
  Future<void> enqueueVoice(String name, String key, {String? recordedIn}) =>
      syncStore.insertOnce(
        '$_queuePrefix$key',
        jsonEncode({
          'id': key,
          'kind': 'audio',
          'state': 'queued',
          'draft': name,
          // A saved recording may be reviewed after switching languages.
          'language': Words.languageNames.containsKey(recordedIn)
              ? recordedIn
              : language,
          'speech_key': uuid.v4(),
        }),
      );
  Future<Json?> queued(String key) async {
    final scope = _queuePrefix, epoch = generation;
    final raw = await syncStore.read('$scope$key');
    if (epoch != generation || scope != _queuePrefix) {
      throw const ApiIssue('session_changed', 409);
    }
    if (raw == null) return null;
    final item = decodeQueueItem(raw);
    if (item == null) throw const ApiIssue('request_failed', 422);
    return item;
  }

  /// An explicitly rejected draft is safe to replace on review. An uncertain
  /// upload must retain its idempotency key until we receive its receipt.
  Future<bool> abandonRejectedDraft(String key, Json queuedItem) async {
    if (queuedItem['id'] != key ||
        queuedItem['kind'] != 'draft' ||
        queuedItem['state'] != 'failed' ||
        queuedItem['failure_status'] != 422) {
      return false;
    }
    final prefix = _queuePrefix, epoch = generation;
    final replacement = {...queuedItem, 'state': 'superseded'}
      ..remove('failure_status')
      ..remove('reason');
    final changed = await syncStore.replace(
      '$prefix$key',
      jsonEncode(queuedItem),
      jsonEncode(replacement),
    );
    if (prefix != _queuePrefix || epoch != generation) {
      throw const ApiIssue('session_changed', 409);
    }
    if (changed == 1) notifyListeners();
    return changed == 1;
  }

  bool _syncing = false;
  Completer<void>? _pendingSync;
  (int, String)? _pendingRetry;

  Future<void> synchronize({bool retryFailed = false}) async {
    // A pass reads a snapshot. A new recording or a "Sync now" tap during
    // that pass needs the next snapshot, not just the current pass's result.
    if (_syncing) {
      if (retryFailed) _pendingRetry = (generation, _queuePrefix);
      return (_pendingSync ??= Completer<void>()).future;
    }
    _syncing = true;
    try {
      await _drain(retryFailed);
    } finally {
      _syncing = false;
      final pending = _pendingSync;
      if (pending != null) {
        final retry = _pendingRetry == (generation, _queuePrefix);
        _pendingSync = null;
        _pendingRetry = null;
        pending.complete(synchronize(retryFailed: retry));
      }
    }
  }

  Future<void> _drain(bool retryFailed) async {
    if (token == null || person.isEmpty || me?['group']?['id'] == null) return;
    final prefix = _queuePrefix,
        draftPrefix = 'draft:$_scope:',
        epoch = generation;
    bool active() => prefix == _queuePrefix && generation == epoch;
    void checkActive() {
      if (!active()) throw const ApiIssue('session_changed', 409);
    }

    for (final previous in await syncStore.valuesFor(prefix)) {
      if (!active()) return;
      final item = decodeQueueItem(previous);
      if (item == null ||
          !canSyncItem(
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
      if (await syncStore.replace(localKey, previous, sending) != 1) continue;
      item.remove('failure_status');
      item.remove('retry_at');
      item.remove('attempt');
      item.remove('lease_until');
      // A restart or a background retry can finish while the queue is open.
      // Publish only persisted changes for the active owner and group.
      Future<void> finish() async {
        if (item['state'] == 'synced' || item['state'] == 'superseded') {
          item.remove('reason');
          item.remove('attempts');
        }
        final result = jsonEncode(item);
        final saved = await syncStore.replace(localKey, sending, result);
        // An open queue can read the intermediate uploading lease during
        // startup. Even if a second offline attempt restores identical bytes,
        // that screen still needs to redraw the persisted queued state.
        if (saved == 1 && active()) {
          notifyListeners();
        }
      }

      bool offline = false;
      try {
        checkActive();
        if (item['kind'] == 'draft') {
          final saved = await request(
            'POST',
            '/orders',
            body: Map<String, dynamic>.from(item['body']),
            key: item['id'],
          );
          checkActive();
          if (!_hasId(saved) ||
              saved['version'] is! int ||
              saved['version'] < 1) {
            throw const ApiIssue('request_failed', 502);
          }
          final draftKey = '${draftPrefix}order';
          final raw = await syncStore.read(draftKey);
          checkActive();
          if (raw != null) {
            final current = _decodeDraft(raw);
            if (current['key'] == item['id'] && current['order'] == null) {
              final updated = jsonEncode({
                ...current,
                'order': saved['id'],
                'version': saved['version'],
              });
              if (await syncStore.replace(draftKey, raw, updated) != 1) {
                // A concurrent edit won the race. Replay the same receipt
                // against the latest draft instead of overwriting that edit.
                throw const ApiIssue('request_failed', 503);
              }
            }
          }
          item['order'] = saved['id'];
        } else if (item['kind'] == 'audio') {
          final draftKey = '$draftPrefix${item['draft']}';
          final raw = await syncStore.read(draftKey);
          checkActive();
          final recording = raw == null ? null : _decodeDraft(raw);
          if (raw == null ||
              recording == null ||
              recording['key'] != item['id']) {
            item['state'] = 'superseded';
            await finish();
            continue;
          }
          if (recording['bytes'] is! String) {
            throw const FormatException('Invalid saved recording');
          }
          final file = await upload(
            base64Decode(recording['bytes']),
            'audio/wav',
            key: item['id'],
          );
          checkActive();
          if (await syncStore.read(draftKey) != raw) {
            item['state'] = 'superseded';
            await finish();
            continue;
          }
          checkActive();
          final result = await request(
            'POST',
            '/speech/transcribe',
            body: {'media_id': file['id'], 'language': item['language']},
            key: item['speech_key'],
          );
          checkActive();
          final transcript = result['transcript'];
          if (transcript is! String || transcript.trim().isEmpty) {
            throw const ApiIssue('speech_unavailable_use_text', 502);
          }
          final updated = jsonEncode({
            ...recording,
            'media': file['id'],
            'transcript': transcript,
          });
          if (await syncStore.replace(draftKey, raw, updated) != 1) {
            item['state'] = 'superseded';
            await finish();
            continue;
          }
        } else {
          final receipt = await request(
            'POST',
            '/sync/events',
            body: {'batch_id': item['batch_id'], 'progress': item['progress']},
            key: item['id'],
          );
          if (!_hasId(receipt) ||
              !const {
                'accepted_for_review',
                'duplicate',
              }.contains(receipt['status'])) {
            throw const ApiIssue('request_failed', 502);
          }
        }
        checkActive();
        item['state'] = 'synced';
      } on FormatException {
        // A damaged draft must not block other work behind it.
        item['state'] = 'failed';
        item['reason'] = 'request_failed';
      } on ApiIssue catch (e) {
        if (!active()) {
          // The original owner can retry using the existing idempotency key.
          await syncStore.replace(localKey, sending, previous);
          return;
        }
        offline = e.status == 0;
        final transient = e.status == 408 || e.status == 429 || e.status >= 500;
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
          item['failure_status'] = e.status;
        }
        item['reason'] = e.code;
      }
      await finish();
      if (offline) break;
    }
  }

  Json _decodeDraft(String raw) {
    final draft = jsonDecode(raw);
    if (draft is! Json) throw const FormatException('Invalid saved draft');
    return draft;
  }

  bool _hasId(Json result) => result['id'] is String && result['id'].isNotEmpty;

  Future<Json> upload(Uint8List bytes, String mime, {String? key}) async {
    final scope = _scope, epoch = generation;
    final file = await request(
      'POST',
      '/media/upload-intent',
      body: {'mime': mime, 'size': bytes.length},
      key: key,
    );
    if (scope != _scope || epoch != generation) {
      throw const ApiIssue('session_changed', 409);
    }
    if (!_hasId(file)) throw const ApiIssue('request_failed', 502);
    final receipt = await request(
      'PUT',
      '/media/${file['id']}/content',
      bytes: bytes,
      mime: mime,
    );
    if (scope != _scope || epoch != generation) {
      throw const ApiIssue('session_changed', 409);
    }
    if (receipt['id'] != file['id'] || receipt['status'] != 'uploaded') {
      throw const ApiIssue('request_failed', 502);
    }
    return file;
  }
}
