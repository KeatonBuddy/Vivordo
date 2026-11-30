import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:vivordo_health/src/utils/day_key.dart';
import '../utils/foreground_transaction.dart';

enum WhoopBleStatus {
  unpaired,
  scanning,
  connecting,
  connected,
  disconnected,
  unavailable,
  error,
}

@immutable
class WhoopBleState {
  const WhoopBleState({
    required this.status,
    this.deviceName,
    this.bpm,
    this.lastReadingAt,
    this.message,
  });

  final WhoopBleStatus status;
  final String? deviceName;
  final int? bpm;
  final DateTime? lastReadingAt;
  final String? message;

  bool get isPaired => deviceName != null;
  bool get isConnected => status == WhoopBleStatus.connected;

  bool get hasFreshReading {
    final readingAt = lastReadingAt;
    return readingAt != null &&
        DateTime.now().difference(readingAt) <=
            WhoopBleHeartRateService.freshReadingWindow;
  }
}

@immutable
class WhoopBleDevice {
  const WhoopBleDevice({
    required this.id,
    required this.name,
    required this.rssi,
  });

  final String id;
  final String name;
  final int rssi;
}

/// Receives the standard Bluetooth Heart Rate Service broadcast from a
/// supported wearable, including WHOOP and Google Fitbit Air.
///
/// Live packets remain in memory for immediate UI updates. Firestore receives
/// one-minute aggregates every five minutes so continuous monitoring does not
/// create a write for every Bluetooth notification.
class WhoopBleHeartRateService {
  WhoopBleHeartRateService._();

  static final WhoopBleHeartRateService instance = WhoopBleHeartRateService._();

  /// Live Bluetooth heart rate is iPhone-only for now; Android hides it.
  static bool get isSupported => defaultTargetPlatform == TargetPlatform.iOS;

  static const freshReadingWindow = Duration(minutes: 5);
  static const _flushInterval = Duration(minutes: 5);
  static const _deviceIdKey = 'whoop_ble_device_id';
  static const _deviceNameKey = 'whoop_ble_device_name';
  static const _ownerUidKey = 'whoop_ble_owner_uid';
  static const _pausedKey = 'whoop_ble_paused';
  static final Uuid _heartRateService = Uuid.parse(
    '0000180d-0000-1000-8000-00805f9b34fb',
  );
  static final Uuid _heartRateMeasurement = Uuid.parse(
    '00002a37-0000-1000-8000-00805f9b34fb',
  );

  final FlutterReactiveBle _ble = FlutterReactiveBle();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final ValueNotifier<WhoopBleState> state = ValueNotifier(
    const WhoopBleState(status: WhoopBleStatus.unpaired),
  );
  final Map<DateTime, _MinuteBucket> _pendingBuckets = {};
  final Map<DateTime, _MinuteBucket> _sessionBuckets = {};
  final Map<DateTime, _MinuteBucket> _inFlightBuckets = {};
  String? _restoredQueueUid;
  Future<void> _queueWrites = Future<void>.value();

  Future<void> _persistPending() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return Future<void>.value();
    final encoded = jsonEncode({
      for (final entry in {..._inFlightBuckets, ..._pendingBuckets}.entries)
        entry.key.toIso8601String(): {
          'sum': (_sessionBuckets[entry.key] ?? entry.value).sum,
          'count': (_sessionBuckets[entry.key] ?? entry.value).count,
          'min': (_sessionBuckets[entry.key] ?? entry.value).minimum,
          'max': (_sessionBuckets[entry.key] ?? entry.value).maximum,
        },
    });
    final write = _queueWrites
        .catchError((Object _) {})
        .then((_) => _storage.write(key: 'ble_pending_$uid', value: encoded));
    _queueWrites = write;
    return write;
  }

  Future<void> _restorePending() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || uid == _restoredQueueUid) return;
    await _queueWrites.catchError((Object _) {});
    final raw = await _storage.read(key: 'ble_pending_$uid');
    if (FirebaseAuth.instance.currentUser?.uid != uid) return;
    if (raw != null) {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      for (final entry in decoded.entries) {
        final minute = DateTime.parse(entry.key);
        final values = entry.value as Map<String, dynamic>;
        final bucket = _MinuteBucket()
          ..sum = values['sum'] as int
          ..count = values['count'] as int
          ..minimum = values['min'] as int
          ..maximum = values['max'] as int;
        _pendingBuckets.putIfAbsent(minute, () => bucket.copy());
        _sessionBuckets.putIfAbsent(minute, () => bucket.copy());
      }
    }
    _restoredQueueUid = uid;
  }

  StreamSubscription<DiscoveredDevice>? _scanSubscription;
  Completer<void>? _scanStop;
  StreamSubscription<ConnectionStateUpdate>? _connectionSubscription;
  StreamSubscription<List<int>>? _measurementSubscription;
  Timer? _flushTimer;
  Timer? _reconnectTimer;
  Future<void>? _loadPairingFuture;
  Future<void>? _startFuture;
  Future<void>? _stopFuture;
  String? _deviceId;
  String? _deviceName;
  bool _shouldMonitor = false;

  /// Set by [pause]; keeps launches, resumes and screens from reconnecting
  /// until [resume].
  bool _paused = false;
  bool _isFlushing = false;
  int _connectionGeneration = 0;
  DateTime? _lastFlushAt;

  Future<void> _loadPairing() {
    return _loadPairingFuture ??= () async {
      final values = await Future.wait([
        _storage.read(key: _deviceIdKey),
        _storage.read(key: _deviceNameKey),
        _storage.read(key: _ownerUidKey),
        _storage.read(key: _pausedKey),
      ]);
      if (values[2] != FirebaseAuth.instance.currentUser?.uid) return;
      _deviceId = values[0];
      _deviceName = values[1];
      _paused = values[3] == 'true';
      if (_deviceId != null) {
        state.value = WhoopBleState(
          status: WhoopBleStatus.disconnected,
          deviceName: _displayName,
        );
      }
    }();
  }

  String get _displayName {
    final name = _deviceName?.trim();
    return name == null || name.isEmpty ? 'Heart-rate monitor' : name;
  }

  String get _sourceKey {
    final name = _displayName.toLowerCase();
    if (name.contains('fitbit')) return 'fitbit_ble';
    if (name.contains('whoop')) return 'whoop_ble';
    return 'wearable_ble';
  }

  /// Scans for [duration], or until [stopScan], and returns what it found,
  /// strongest signal first. [onFound] gets that list each time it changes.
  Future<List<WhoopBleDevice>> scanForDevices({
    Duration duration = const Duration(seconds: 8),
    void Function(List<WhoopBleDevice> devices)? onFound,
  }) async {
    await _loadPairing();
    _ensurePlatformSupport();
    stopScan();
    final stop = _scanStop = Completer<void>();
    final devices = <String, WhoopBleDevice>{};
    List<WhoopBleDevice> sorted() =>
        devices.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
    state.value = WhoopBleState(
      status: WhoopBleStatus.scanning,
      deviceName: _deviceId == null ? null : _displayName,
    );
    final subscription = _ble
        .scanForDevices(
          withServices: [_heartRateService],
          scanMode: ScanMode.lowLatency,
          requireLocationServicesEnabled: false,
        )
        .listen((device) {
          final name = device.name.trim().isEmpty
              ? 'Heart-rate monitor'
              : device.name.trim();
          devices[device.id] = WhoopBleDevice(
            id: device.id,
            name: name,
            rssi: device.rssi,
          );
          onFound?.call(sorted());
        });
    _scanSubscription = subscription;
    try {
      await Future.any([Future<void>.delayed(duration), stop.future]);
      return sorted();
    } finally {
      await subscription.cancel();
      // Unless a newer scan owns the fields and the scanning state now.
      if (identical(_scanStop, stop)) {
        _scanStop = null;
        _scanSubscription = null;
        if (state.value.status == WhoopBleStatus.scanning) {
          state.value = WhoopBleState(
            status: _deviceId == null
                ? WhoopBleStatus.unpaired
                : WhoopBleStatus.disconnected,
            deviceName: _deviceId == null ? null : _displayName,
          );
        }
      }
    }
  }

  /// Ends a running scan early; [scanForDevices] returns what it has so far.
  void stopScan() {
    final stop = _scanStop;
    if (stop != null && !stop.isCompleted) stop.complete();
  }

  Future<void> pairAndStart(WhoopBleDevice device) async {
    _ensurePlatformSupport();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      throw StateError('Sign in before pairing a heart-rate monitor.');
    }
    _deviceId = device.id;
    _deviceName = device.name;
    _paused = false;
    await Future.wait([
      _storage.write(key: _deviceIdKey, value: device.id),
      _storage.write(key: _deviceNameKey, value: device.name),
      _storage.write(key: _ownerUidKey, value: uid),
      _storage.delete(key: _pausedKey),
    ]);
    await startIfPaired();
  }

  /// Stops live monitoring, including a connection still being attempted,
  /// and keeps it stopped across launches until [resume].
  Future<void> pause() async {
    await _loadPairing();
    _paused = true;
    await _storage.write(key: _pausedKey, value: 'true');
    await stop();
  }

  Future<void> resume() async {
    await _loadPairing();
    _paused = false;
    await _storage.delete(key: _pausedKey);
    await startIfPaired();
  }

  /// Reconnects a previously selected wearable without prompting for access.
  Future<void> startIfPaired() async {
    if (!isSupported) return;
    final pendingStart = _startFuture;
    if (pendingStart != null) {
      await pendingStart;
      return;
    }
    final start = _startIfPaired();
    _startFuture = start;
    try {
      await start;
    } finally {
      if (identical(_startFuture, start)) _startFuture = null;
    }
  }

  Future<void> _startIfPaired() async {
    final pendingStop = _stopFuture;
    if (pendingStop != null) await pendingStop;
    final startGeneration = _connectionGeneration;
    await _loadPairing();
    if (startGeneration != _connectionGeneration) return;
    await _restorePending();
    await flush().catchError((Object _) {});
    if (_paused || _deviceId == null || _connectionSubscription != null) {
      return;
    }
    try {
      _ensurePlatformSupport();
    } catch (error) {
      state.value = WhoopBleState(
        status: WhoopBleStatus.unavailable,
        deviceName: _displayName,
        message: error.toString().replaceFirst('Bad state: ', ''),
      );
      return;
    }
    _shouldMonitor = true;
    if (!await _waitForBleReady()) return;
    await _connect();
  }

  Future<bool> _waitForBleReady() async {
    if (_ble.status == BleStatus.ready) return true;
    try {
      await _ble.statusStream
          .firstWhere((status) => status == BleStatus.ready)
          .timeout(const Duration(seconds: 12));
      // Allow the native event channels to finish attaching before starting a
      // connection. This is especially important during a cold iOS launch.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      return _shouldMonitor;
    } catch (_) {
      if (!_shouldMonitor) return false;
      state.value = WhoopBleState(
        status: WhoopBleStatus.unavailable,
        deviceName: _displayName,
        bpm: state.value.bpm,
        lastReadingAt: state.value.lastReadingAt,
        message: _bleStatusMessage(_ble.status),
      );
      return false;
    }
  }

  static String _bleStatusMessage(BleStatus status) => switch (status) {
    BleStatus.poweredOff => 'Turn on Bluetooth to connect your wearable.',
    BleStatus.unauthorized =>
      'Allow Bluetooth access in Settings to connect your wearable.',
    BleStatus.unsupported =>
      'Bluetooth heart-rate monitoring is unavailable on this device.',
    _ => 'Bluetooth is not ready. Try connecting your wearable again.',
  };

  Future<void> _connect() async {
    final deviceId = _deviceId;
    if (!_shouldMonitor ||
        deviceId == null ||
        _connectionSubscription != null) {
      return;
    }
    _reconnectTimer?.cancel();
    final generation = ++_connectionGeneration;
    state.value = WhoopBleState(
      status: WhoopBleStatus.connecting,
      deviceName: _displayName,
      bpm: state.value.bpm,
      lastReadingAt: state.value.lastReadingAt,
    );
    _connectionSubscription = _ble
        .connectToDevice(
          id: deviceId,
          servicesWithCharacteristicsToDiscover: {
            _heartRateService: [_heartRateMeasurement],
          },
          connectionTimeout: const Duration(seconds: 15),
        )
        .listen(
          (update) async {
            if (generation != _connectionGeneration || !_shouldMonitor) return;
            switch (update.connectionState) {
              case DeviceConnectionState.connected:
                state.value = WhoopBleState(
                  status: WhoopBleStatus.connected,
                  deviceName: _displayName,
                  bpm: state.value.bpm,
                  lastReadingAt: state.value.lastReadingAt,
                );
                _startFlushTimer();
                await _subscribeToHeartRate(deviceId, generation);
              case DeviceConnectionState.disconnected:
                await _handleDisconnect(generation: generation);
              case DeviceConnectionState.connecting:
              case DeviceConnectionState.disconnecting:
                break;
            }
          },
          onError: (Object error) async {
            await _handleDisconnect(
              generation: generation,
              message: 'Wearable Bluetooth disconnected.',
            );
          },
          onDone: () => _handleDisconnect(generation: generation),
        );
  }

  Future<void> _subscribeToHeartRate(String deviceId, int generation) async {
    if (generation != _connectionGeneration || !_shouldMonitor) return;
    await _measurementSubscription?.cancel();
    if (generation != _connectionGeneration || !_shouldMonitor) return;
    final characteristic = QualifiedCharacteristic(
      serviceId: _heartRateService,
      characteristicId: _heartRateMeasurement,
      deviceId: deviceId,
    );
    _measurementSubscription = _ble
        .subscribeToCharacteristic(characteristic)
        .listen(
          _handleMeasurement,
          onError: (Object error) async {
            await _handleDisconnect(
              generation: generation,
              message: 'Live heart-rate notifications stopped.',
            );
          },
        );
  }

  void _handleMeasurement(List<int> value) {
    final bpm = parseHeartRateMeasurement(value);
    if (bpm == null || bpm < 25 || bpm > 250) return;
    final now = DateTime.now();
    final minute = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    _pendingBuckets.putIfAbsent(minute, _MinuteBucket.new).add(bpm);
    _sessionBuckets.putIfAbsent(minute, _MinuteBucket.new).add(bpm);
    if (_sessionBuckets.length > 1440) {
      final oldest = _sessionBuckets.keys.reduce(
        (a, b) => a.isBefore(b) ? a : b,
      );
      _sessionBuckets.remove(oldest);
    }
    state.value = WhoopBleState(
      status: WhoopBleStatus.connected,
      deviceName: _displayName,
      bpm: bpm,
      lastReadingAt: now,
    );
    // Periodic Dart timers can be suspended by iOS in the background. A BLE
    // characteristic update wakes bluetooth-central apps briefly, so use that
    // opportunity to persist accumulated minute buckets as well.
    final lastFlushAt = _lastFlushAt;
    if (lastFlushAt == null || now.difference(lastFlushAt) >= _flushInterval) {
      unawaited(flush().catchError((Object _) {}));
    }
  }

  @visibleForTesting
  static int? parseHeartRateMeasurement(List<int> value) {
    if (value.length < 2) return null;
    final is16Bit = value.first & 0x01 != 0;
    if (!is16Bit) return value[1];
    if (value.length < 3) return null;
    return value[1] | (value[2] << 8);
  }

  void _startFlushTimer() {
    _flushTimer ??= Timer.periodic(
      _flushInterval,
      (_) => unawaited(flush().catchError((Object _) {})),
    );
  }

  Future<void> flush() async {
    if (!canRunForegroundTransaction) {
      await _persistPending();
      _lastFlushAt = DateTime.now();
      return;
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (_isFlushing || uid == null || _pendingBuckets.isEmpty) return;
    _isFlushing = true;
    _lastFlushAt = DateTime.now();
    final pending = <DateTime, _MinuteBucket>{
      for (final entry in _pendingBuckets.entries)
        entry.key: (_sessionBuckets[entry.key] ?? entry.value).copy(),
    };
    _pendingBuckets.clear();
    _inFlightBuckets.addAll(pending);
    try {
      await _persistPending();
      final grouped = <String, Map<DateTime, _MinuteBucket>>{};
      for (final entry in pending.entries) {
        grouped.putIfAbsent(localDayKey(entry.key), () => {})[entry.key] =
            entry.value;
      }
      for (final entry in grouped.entries) {
        if (FirebaseAuth.instance.currentUser?.uid != uid) return;
        await _writeDay(uid, entry.key, entry.value);
      }
    } catch (_) {
      for (final entry in pending.entries.where(
        (_) => FirebaseAuth.instance.currentUser?.uid == uid,
      )) {
        _pendingBuckets
            .putIfAbsent(entry.key, _MinuteBucket.new)
            .merge(entry.value);
      }
      rethrow;
    } finally {
      _inFlightBuckets.clear();
      _isFlushing = false;
      if (FirebaseAuth.instance.currentUser?.uid == uid) {
        await _persistPending();
      }
    }
  }

  Future<void> _writeDay(
    String uid,
    String day,
    Map<DateTime, _MinuteBucket> pending,
  ) async {
    final reference = _db
        .collection('users')
        .doc(uid)
        .collection('metrics_daily')
        .doc(day);
    await _db.runTransaction((transaction) async {
      requireForegroundTransaction();
      final snapshot = await transaction.get(reference);
      final data = snapshot.data();
      final sources = data?['heart_rate_sources'] as Map?;
      final sourceKey = _sourceKey;
      final existing = sources?[sourceKey] as Map?;
      final entriesByMinute = <int, Map<String, dynamic>>{};
      final existingEntries = existing?['entries'];
      if (existingEntries is List) {
        for (final raw in existingEntries) {
          if (raw is! Map || raw['timestamp'] is! Timestamp) continue;
          final timestamp = (raw['timestamp'] as Timestamp).toDate();
          entriesByMinute[_minuteKey(timestamp)] = Map<String, dynamic>.from(
            raw,
          );
        }
      }
      for (final entry in pending.entries) {
        entriesByMinute[_minuteKey(entry.key)] = {
          'bpm': entry.value.average,
          'min': entry.value.minimum,
          'max': entry.value.maximum,
          'timestamp': Timestamp.fromDate(entry.key),
        };
      }
      final entries = entriesByMinute.values.toList()
        ..sort((a, b) {
          final aTime = a['timestamp'] as Timestamp;
          final bTime = b['timestamp'] as Timestamp;
          return aTime.compareTo(bTime);
        });
      if (entries.length > 1440) {
        entries.removeRange(0, entries.length - 1440);
      }
      final bpms = entries
          .map((entry) => (entry['bpm'] as num).toDouble())
          .toList();
      final minimums = entries
          .map(
            (entry) =>
                (entry['min'] as num?)?.toDouble() ??
                (entry['bpm'] as num).toDouble(),
          )
          .toList();
      final maximums = entries
          .map(
            (entry) =>
                (entry['max'] as num?)?.toDouble() ??
                (entry['bpm'] as num).toDouble(),
          )
          .toList();
      final latestAt = entries.last['timestamp'] as Timestamp;
      final payload = <String, dynamic>{
        'avg': bpms.reduce((a, b) => a + b) / bpms.length,
        'min': minimums.reduce(math.min),
        'max': maximums.reduce(math.max),
        'count': entries.length,
        'unit': 'bpm',
        'dimension': 'cardiovascular',
        'entries': entries,
        'lastReadingAt': latestAt,
        'source': sourceKey,
        'syncedAt': FieldValue.serverTimestamp(),
      };
      transaction.set(reference, {
        'heart_rate_sources': {sourceKey: payload},
        'heart_rate': payload,
        'date': day,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    });
  }

  Future<void> _handleDisconnect({
    required int generation,
    String? message,
  }) async {
    if (generation != _connectionGeneration) return;
    final measurement = _measurementSubscription;
    _measurementSubscription = null;
    final connection = _connectionSubscription;
    _connectionSubscription = null;
    await Future.wait([
      if (measurement != null) measurement.cancel(),
      if (connection != null) connection.cancel(),
    ]);
    if (generation != _connectionGeneration) return;
    if (_deviceId != null) {
      state.value = WhoopBleState(
        status: WhoopBleStatus.disconnected,
        deviceName: _displayName,
        bpm: state.value.bpm,
        lastReadingAt: state.value.lastReadingAt,
        message: message,
      );
    }
    if (_shouldMonitor && _deviceId != null) {
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(
        // iOS only grants a short execution window for a background Bluetooth
        // event, so reconnect while that window is still available.
        const Duration(seconds: 2),
        () => unawaited(_reconnectAfterDisconnect(generation)),
      );
    }
  }

  Future<void> _reconnectAfterDisconnect(int generation) async {
    if (generation != _connectionGeneration || !_shouldMonitor) return;
    if (!await _waitForBleReady()) return;
    if (generation != _connectionGeneration || !_shouldMonitor) return;
    await _connect();
  }

  Future<void> stop({bool clearPairing = false}) async {
    final pendingStop = _stopFuture;
    if (pendingStop != null) {
      await pendingStop;
      if (clearPairing && _deviceId != null) {
        await stop(clearPairing: true);
      }
      return;
    }
    final stopOperation = _stop(clearPairing: clearPairing);
    _stopFuture = stopOperation;
    try {
      await stopOperation;
    } finally {
      if (identical(_stopFuture, stopOperation)) _stopFuture = null;
    }
  }

  /// Removes the saved Bluetooth device only when it is a WHOOP broadcast.
  ///
  /// Fitbit Air and other compatible monitors can use this service without a
  /// WHOOP cloud connection, so disconnecting WHOOP must not forget them.
  Future<void> clearWhoopPairing() async {
    await _loadPairing();
    if (_deviceId != null && _sourceKey == 'whoop_ble') {
      await stop(clearPairing: true);
    }
  }

  Future<void> _stop({required bool clearPairing}) async {
    _shouldMonitor = false;
    _connectionGeneration++;
    _reconnectTimer?.cancel();
    _flushTimer?.cancel();
    _flushTimer = null;
    await flush().catchError((Object _) {});
    await _scanSubscription?.cancel();
    _scanSubscription = null;
    await _measurementSubscription?.cancel();
    _measurementSubscription = null;
    final connection = _connectionSubscription;
    _connectionSubscription = null;
    if (connection != null) await connection.cancel();
    if (clearPairing) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      await _queueWrites.catchError((Object _) {});
      if (uid != null) await _storage.delete(key: 'ble_pending_$uid');
      await Future.wait([
        _storage.delete(key: _deviceIdKey),
        _storage.delete(key: _deviceNameKey),
        _storage.delete(key: _ownerUidKey),
        _storage.delete(key: _pausedKey),
      ]);
      _deviceId = null;
      _deviceName = null;
      _paused = false;
      _pendingBuckets.clear();
      _sessionBuckets.clear();
      state.value = const WhoopBleState(status: WhoopBleStatus.unpaired);
    } else if (_deviceId != null) {
      state.value = WhoopBleState(
        status: WhoopBleStatus.disconnected,
        deviceName: _displayName,
        bpm: state.value.bpm,
        lastReadingAt: state.value.lastReadingAt,
      );
    }
  }

  Future<void> handleSignedOut() async {
    _restoredQueueUid = null;
    _inFlightBuckets.clear();
    _pendingBuckets.clear();
    _sessionBuckets.clear();
    await stop();
    _deviceId = null;
    _deviceName = null;
    _paused = false;
    _loadPairingFuture = null;
    state.value = const WhoopBleState(status: WhoopBleStatus.unpaired);
  }

  void _ensurePlatformSupport() {
    if (!isSupported) {
      throw StateError(
        'Live wearable Bluetooth monitoring is currently available on iPhone only.',
      );
    }
  }

  static int _minuteKey(DateTime value) =>
      value.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;
}

class _MinuteBucket {
  int sum = 0;
  int count = 0;
  int minimum = 1000;
  int maximum = 0;

  int get average => count == 0 ? 0 : (sum / count).round();

  void add(int bpm) {
    sum += bpm;
    count++;
    minimum = math.min(minimum, bpm);
    maximum = math.max(maximum, bpm);
  }

  void merge(_MinuteBucket other) {
    sum += other.sum;
    count += other.count;
    minimum = math.min(minimum, other.minimum);
    maximum = math.max(maximum, other.maximum);
  }

  _MinuteBucket copy() {
    final result = _MinuteBucket();
    result.sum = sum;
    result.count = count;
    result.minimum = minimum;
    result.maximum = maximum;
    return result;
  }
}
