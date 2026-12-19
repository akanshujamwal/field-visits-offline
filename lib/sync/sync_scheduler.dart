import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';

import '../core/app_log.dart';
import '../data/visit_repository.dart';
import 'sync_engine.dart';

/// Decides *when* to sync. The engine decides *how*.
///
/// Triggers: app start, a new visit saved, network back, app back in the
/// foreground, a safety-net timer, and a one-shot timer set for the next
/// backed-off retry.
///
/// Every trigger goes through [requestSync], which never throws, so a failure
/// in a timer or stream callback can't become an uncaught error.
class SyncScheduler with WidgetsBindingObserver {
  SyncScheduler({
    required SyncEngine engine,
    required VisitRepository repository,
    Connectivity? connectivity,
    this.heartbeat = const Duration(seconds: 30),
  })  : _syncEngine = engine,
        _repo = repository,
        _connectivity = connectivity ?? Connectivity();

  final SyncEngine _syncEngine;
  final VisitRepository _repo;
  final Connectivity _connectivity;
  final Duration heartbeat;

  /// Shortest gap between retry-timer runs, so nothing can spin in a loop.
  static const minRetryGap = Duration(seconds: 1);

  /// Whether the phone has a network interface. Not proof the server is
  /// reachable, which is why failures are still handled by retries.
  final ValueNotifier<bool> online = ValueNotifier(true);

  StreamSubscription<List<ConnectivityResult>>? _connSub;
  Timer? _heartbeat;
  Timer? _retryTimer;
  bool _started = false;
  bool _disposed = false;

  /// Starts all triggers. Never throws: if the connectivity plugin fails the
  /// app assumes it is online and lets upload failures drive the retries.
  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);

    try {
      online.value = _isOnline(await _connectivity.checkConnectivity());
    } catch (e, st) {
      AppLog.error('Could not read connectivity; assuming online', e, st);
    }
    _connSub = _connectivity.onConnectivityChanged.listen(
      (results) {
        if (_disposed) return;
        final wasOnline = online.value;
        online.value = _isOnline(results);
        if (online.value && !wasOnline) requestSync(force: true);
      },
      onError: (Object e, StackTrace st) =>
          AppLog.error('Connectivity stream error', e, st),
    );

    _heartbeat = Timer.periodic(heartbeat, (_) => requestSync());
    unawaited(requestSync());
  }

  /// Runs a sync now, then arms a timer for the next due retry.
  /// [force] skips backoff; see [SyncEngine.syncOnce]. Never throws.
  Future<void> requestSync({bool force = false}) async {
    if (_disposed) return;
    try {
      await _syncEngine.syncOnce(force: force);
      await _armRetryTimer();
    } catch (e, st) {
      AppLog.error('Sync request failed', e, st);
    }
  }

  Future<void> _armRetryTimer() async {
    if (_disposed) return;
    final next = await _repo.nextRetryAt();
    _retryTimer?.cancel();
    if (next == null || _disposed) return;
    var wait = next.difference(DateTime.now());
    if (wait < minRetryGap) wait = minRetryGap;
    // A retry time that is very far ahead means the clock moved; the
    // heartbeat covers it, so don't hold a timer for days.
    if (wait > VisitRepository.staleRetryHorizon) return;
    _retryTimer = Timer(wait, requestSync);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) requestSync(force: true);
  }

  bool _isOnline(List<ConnectivityResult> results) =>
      results.any((r) => r != ConnectivityResult.none);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _connSub?.cancel();
    _heartbeat?.cancel();
    _retryTimer?.cancel();
    online.dispose();
  }
}
