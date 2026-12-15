import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/pilot_origin.dart';
import 'package:koottu_io/koottu_io.dart' as io;

class _Loopback extends HttpOverrides {}

void main() {
  test('Only an Android pilot can switch once at cold start', () async {
    final calls = <String>[];
    final result = Completer<bool>();
    final pilot = PilotOrigin(
      pilotOrigin,
      nativeAndroid: true,
      probe: (url) {
        calls.add(url);
        return result.future;
      },
    );
    expect(pilot.value, pilotOrigin);
    final pending = Future.wait([pilot.ready, pilot.ready]);
    result.complete(false);
    await pending;
    expect(pilot.value, previousPilotOrigin);
    await pilot.ready;
    expect(calls, ['$pilotOrigin/health']);
    final restarted = PilotOrigin(
      pilotOrigin,
      nativeAndroid: true,
      probe: (_) async => true,
    );
    await restarted.ready;
    expect(restarted.value, pilotOrigin);
  });

  test('No probe or host change for other origins or web', () async {
    for (final (origin, android) in [
      (pilotOrigin, false),
      (previousPilotOrigin, true),
      ('https://example.invalid', true),
      ('$pilotOrigin.invalid', true),
      ('http://koottu.devadathan.cv', true),
    ]) {
      final api = PilotOrigin(
        origin,
        nativeAndroid: android,
        probe: (_) async => fail('unexpected probe'),
      );
      await api.ready;
      expect(api.enabled, isFalse);
      expect(api.value, origin);
    }
  });

  test(
    'Probe carries no credentials and never follows redirects or replays requests',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = 'http://127.0.0.1:${server.port}';
      final calls = <String>[];
      server.listen((req) async {
        calls.add('${req.method} ${req.uri.path}');
        if (req.uri.path == '/health') {
          expect(req.headers.value('Authorization'), isNull);
          expect(req.headers.value('X-Group-ID'), isNull);
          expect(req.headers.value('apikey'), isNull);
        }
        if (req.uri.path == '/maintenance') {
          req.response.statusCode = 503;
        } else if (req.uri.path != '/elsewhere') {
          req.response.statusCode = 303;
          req.response.headers.set('location', '$origin/elsewhere');
        }
        await req.response.close();
      });
      await HttpOverrides.runWithHttpOverrides(() async {
        expect(await io.reachable('$origin/health'), isTrue);
        expect(await io.reachable('$origin/maintenance'), isTrue);
        final response = await io.send(
          'POST',
          '$origin/offer',
          {},
          followRedirects: false,
        );
        expect(response.$1, 502);
        expect(calls, ['GET /health', 'GET /maintenance', 'POST /offer']);
        await server.close(force: true);
        expect(await io.reachable('$origin/health'), isFalse);
      }, _Loopback());
    },
  );
}
