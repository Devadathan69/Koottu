import 'package:koottu_io/koottu_io.dart' as io;

const pilotOrigin = 'https://koottu.devadathan.cv';
const previousPilotOrigin = 'https://koottu-staging.devadathan.cv';
const pilotOrigins = {pilotOrigin, previousPilotOrigin};

/// Pin a single API for this launch before making any session requests.
/// The only request used for the decision is a public, read-only probe.
class PilotOrigin {
  PilotOrigin(
    String configured, {
    required bool nativeAndroid,
    Future<bool> Function(String) probe = io.reachable,
  }) : enabled = nativeAndroid && configured == pilotOrigin,
       _probe = probe,
       _origin = configured;

  final bool enabled;
  final Future<bool> Function(String) _probe;
  String _origin;
  String get value => _origin;

  late final Future<void> ready = _select();

  Future<void> _select() async {
    if (enabled && !await _probe('$pilotOrigin/health')) {
      _origin = previousPilotOrigin;
    }
  }
}
