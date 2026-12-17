import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';

enum NetworkState { online, slow, offline }

/// Pure-Dart real internet reachability & latency monitor (zero extra packages).
/// Checks actual DNS reachability + round-trip latency so Wi-Fi with no internet
/// and slow mobile data are both accurately detected.
class NetworkMonitorService {
  NetworkMonitorService._();

  static final ValueNotifier<NetworkState> state =
      ValueNotifier<NetworkState>(NetworkState.online);

  static Timer? _timer;
  static bool _isChecking = false;

  static const Duration _pollInterval = Duration(seconds: 6);
  static const Duration _lookupTimeout = Duration(seconds: 4);
  static const int _slowThresholdMs = 2500;

  static void startMonitoring() {
    if (_timer != null) return;
    checkNow();
    _timer = Timer.periodic(_pollInterval, (_) => checkNow());
  }

  static void stopMonitoring() {
    _timer?.cancel();
    _timer = null;
  }

  static Future<NetworkState> checkNow() async {
    if (_isChecking) return state.value;
    _isChecking = true;

    NetworkState result = NetworkState.offline;
    try {
      final sw = Stopwatch()..start();
      final lookup = await InternetAddress.lookup('dns.google')
          .timeout(_lookupTimeout);
      sw.stop();

      if (lookup.isNotEmpty && lookup.first.rawAddress.isNotEmpty) {
        result = sw.elapsedMilliseconds > _slowThresholdMs
            ? NetworkState.slow
            : NetworkState.online;
      } else {
        result = NetworkState.offline;
      }
    } catch (_) {
      // Secondary fallback host in case primary DNS lookup was throttled
      try {
        final sw = Stopwatch()..start();
        final lookup = await InternetAddress.lookup('cloudflare.com')
            .timeout(const Duration(seconds: 3));
        sw.stop();
        if (lookup.isNotEmpty && lookup.first.rawAddress.isNotEmpty) {
          result = sw.elapsedMilliseconds > _slowThresholdMs
              ? NetworkState.slow
              : NetworkState.online;
        }
      } catch (_) {
        result = NetworkState.offline;
      }
    } finally {
      _isChecking = false;
    }

    if (state.value != result) {
      state.value = result;
    }
    return result;
  }
}
