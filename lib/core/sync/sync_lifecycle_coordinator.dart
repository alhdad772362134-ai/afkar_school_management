import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import 'sync_queue_repository.dart';
import 'sync_worker.dart';

/// A small, testable boundary around device network connectivity.
abstract interface class SyncConnectivity {
  Future<bool> get isOnline;

  Stream<bool> get onConnectivityChanged;
}

/// Production connectivity monitor backed by connectivity_plus.
///
/// A network interface being available does not guarantee internet access.
/// Remote adapter errors remain responsible for handling captive portals,
/// DNS failures, and unreachable servers.
class ConnectivityPlusSyncMonitor implements SyncConnectivity {
  ConnectivityPlusSyncMonitor({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  @override
  Future<bool> get isOnline async =>
      _hasNetwork(await _connectivity.checkConnectivity());

  @override
  Stream<bool> get onConnectivityChanged =>
      _connectivity.onConnectivityChanged.map(_hasNetwork).distinct();

  bool _hasNetwork(List<ConnectivityResult> results) =>
      results.any((result) => result != ConnectivityResult.none);
}

/// Starts sync only while the app is resumed and a network interface is
/// available. It never owns or closes the worker/database.
class SyncLifecycleCoordinator with WidgetsBindingObserver {
  SyncLifecycleCoordinator({
    required this.worker,
    required this.connectivity,
    this.onError,
    Timer Function(Duration, void Function())? timerFactory,
  }) : _timerFactory = timerFactory ?? Timer.new;

  final SyncWorker worker;
  final SyncConnectivity connectivity;
  final void Function(Object error, StackTrace stackTrace)? onError;
  final Timer Function(Duration, void Function()) _timerFactory;
  Timer? _retryTimer;

  StreamSubscription<bool>? _connectivitySubscription;
  Future<void>? _startFuture;
  bool _ready = false;
  bool _isOnline = false;
  bool _isResumed = true;
  bool _receivedConnectivityEvent = false;
  bool _disposed = false;

  Future<void> start() => _startFuture ??= _start();

  Future<void> _start() async {
    WidgetsBinding.instance.addObserver(this);
    try {
      await worker.initialize();
    } catch (error, stackTrace) {
      _reportError(error, stackTrace);
      WidgetsBinding.instance.removeObserver(this);
      return;
    }

    // dispose() may run while initialize() is awaiting database recovery.
    // Do not attach a new observer or subscription after disposal.
    if (_disposed) {
      WidgetsBinding.instance.removeObserver(this);
      return;
    }

    _connectivitySubscription = connectivity.onConnectivityChanged.listen(
      _handleConnectivityChange,
      onError: (Object error, StackTrace stackTrace) {
        _reportError(error, stackTrace);
        _isOnline = false;
      },
    );

    try {
      final initialStatus = await connectivity.isOnline;
      if (!_receivedConnectivityEvent) _isOnline = initialStatus;
    } catch (error, stackTrace) {
      _isOnline = false;
      _reportError(error, stackTrace);
    }

    if (_disposed) return;
    _ready = true;
    _requestSyncIfAllowed();
  }

  void _handleConnectivityChange(bool isOnline) {
    if (_disposed) return;
    _receivedConnectivityEvent = true;
    _isOnline = isOnline;
    if (!isOnline) _cancelRetryWakeUp();
    _requestSyncIfAllowed();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isResumed = state == AppLifecycleState.resumed;
    if (!_isResumed) _cancelRetryWakeUp();
    _requestSyncIfAllowed();
  }

  void _requestSyncIfAllowed() {
    if (!_ready || _disposed || !_isOnline || !_isResumed) return;
    _cancelRetryWakeUp();
    unawaited(_runSync());
  }

  Future<void> _runSync() async {
    try {
      await worker.syncPending();
    } catch (error, stackTrace) {
      _reportError(error, stackTrace);
    } finally {
      await _scheduleNextRetryWakeUp();
    }
  }

  /// Schedules an in-process wake-up for the earliest durable retry deadline.
  /// The database timestamp remains authoritative after process restarts.
  Future<void> _scheduleNextRetryWakeUp() async {
    if (_disposed || !_ready || !_isOnline || !_isResumed) return;
    try {
      final nextAttemptAt = await worker.queue.nextRetryAt();
      if (nextAttemptAt == null ||
          _disposed ||
          !_ready ||
          !_isOnline ||
          !_isResumed) {
        return;
      }
      _cancelRetryWakeUp();
      final delay = nextAttemptAt.difference(DateTime.now().toUtc());
      _retryTimer = _timerFactory(delay.isNegative ? Duration.zero : delay, () {
        _retryTimer = null;
        _requestSyncIfAllowed();
      });
    } catch (error, stackTrace) {
      _reportError(error, stackTrace);
    }
  }

  void _cancelRetryWakeUp() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _reportError(Object error, StackTrace stackTrace) {
    if (onError != null) {
      onError!(error, stackTrace);
    } else {
      debugPrint('Sync lifecycle error: $error');
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _cancelRetryWakeUp();
    WidgetsBinding.instance.removeObserver(this);
    await _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
  }
}

/// Supply a concrete remote adapter only after its idempotency contract and
/// server-side deduplication behavior have been implemented and reviewed.
final remoteSyncAdapterProvider = Provider<RemoteSyncAdapter?>((ref) => null);

final syncConnectivityProvider = Provider<SyncConnectivity>(
  (ref) => ConnectivityPlusSyncMonitor(),
);

final syncWorkerProvider = Provider<SyncWorker?>((ref) {
  final adapter = ref.watch(remoteSyncAdapterProvider);
  if (adapter == null) return null;

  return SyncWorker(
    queue: SyncQueueRepository(ref.watch(appDatabaseProvider)),
    adapter: adapter,
  );
});

/// This provider is intentionally inert until a remote adapter is supplied.
/// The app can watch it safely without initiating any hosted network requests.
final syncLifecycleCoordinatorProvider = Provider<SyncLifecycleCoordinator?>((
  ref,
) {
  final worker = ref.watch(syncWorkerProvider);
  if (worker == null) return null;

  final coordinator = SyncLifecycleCoordinator(
    worker: worker,
    connectivity: ref.watch(syncConnectivityProvider),
  );
  unawaited(coordinator.start());
  ref.onDispose(() => unawaited(coordinator.dispose()));
  return coordinator;
});
