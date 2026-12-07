import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:tos/tos.dart';

import 'models.dart';
import 'schedule_models.dart';
import 'transfer_history.dart';
import 'transfers.dart';

class UploadScheduler extends ChangeNotifier {
  UploadScheduler(
    this.history,
    this.queue,
    this.clientFor, {
    DateTime Function()? now,
    bool Function()? connectionsReady,
  }) : _now = now ?? DateTime.now,
       _connectionsReady = connectionsReady ?? _readyByDefault {
    _startedAt = _now();
  }

  final TransferHistory history;
  final TransferQueue queue;
  final TosClient Function(BucketTarget) clientFor;
  final DateTime Function() _now;
  final bool Function() _connectionsReady;
  late final DateTime _startedAt;
  Timer? _timer;
  Future<void>? _polling;
  final _submissions = <Future<bool>>{};
  bool _started = false;
  bool _suspended = false;
  bool _disposed = false;
  List<UploadSchedule> schedules = const [];
  Object? error;

  static bool _readyByDefault() => true;

  void start() {
    if (_started) return;
    _started = true;
    unawaited(_refreshSafely());
  }

  void _syncTimer() {
    if (_started &&
        !_suspended &&
        !_disposed &&
        schedules.any((item) => item.enabled)) {
      _timer ??= Timer.periodic(
        const Duration(seconds: 15),
        (_) => unawaited(poll()),
      );
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<void> refresh() async {
    final result = await history.uploadSchedules();
    if (_disposed) return;
    schedules = result;
    _syncTimer();
    error = null;
    notifyListeners();
  }

  Future<void> _refreshSafely() async {
    try {
      await refresh();
    } catch (failure) {
      _recordError(failure);
    }
  }

  void _recordError(Object failure) {
    if (_disposed) return;
    error = failure;
    notifyListeners();
  }

  DateTime? nextRun(UploadSchedule schedule) {
    if (!schedule.enabled) return null;
    final now = _now();
    final today = schedule.at(now);
    if (today.isAfter(now) && schedule.lastSlot != _dayKey(now)) return today;
    return schedule.at(DateTime(now.year, now.month, now.day + 1));
  }

  Future<void> save(UploadSchedule schedule) async {
    final destination = schedule.destination;
    final path = p.normalize(schedule.sourcePath);
    if (schedule.name.trim().isEmpty ||
        schedule.hour < 0 ||
        schedule.hour > 23 ||
        schedule.minute < 0 ||
        schedule.minute > 59 ||
        !p.isAbsolute(path) ||
        p.basename(path).isEmpty ||
        !destination.target.includes(destination.prefix) ||
        (destination.prefix.isNotEmpty && !destination.prefix.endsWith('/'))) {
      throw const FormatException('请检查策略名称、时间、源路径和目标目录。');
    }
    final type = await FileSystemEntity.type(path, followLinks: false);
    final String canonical = switch (type) {
      FileSystemEntityType.file => await File(path).resolveSymbolicLinks(),
      FileSystemEntityType.directory => await Directory(
        path,
      ).resolveSymbolicLinks(),
      _ => throw StateError('请选择可用的本地文件或目录。'),
    };
    await history.saveUploadSchedule(
      UploadSchedule(
        id: schedule.id,
        name: schedule.name.trim(),
        sourcePath: canonical,
        destination: destination,
        hour: schedule.hour,
        minute: schedule.minute,
        enabled: schedule.enabled,
      ),
      _now(),
    );
    await refresh();
  }

  Future<void> setEnabled(UploadSchedule schedule, bool enabled) async {
    await history.saveUploadSchedule(schedule.withEnabled(enabled), _now());
    await refresh();
  }

  Future<void> remove(UploadSchedule schedule) async {
    await history.removeUploadSchedule(schedule.id!);
    await refresh();
  }

  Future<void> poll() {
    if (_disposed || _suspended || !_connectionsReady()) return Future.value();
    return _polling ??= _poll().whenComplete(() => _polling = null);
  }

  Future<void> _poll() async {
    try {
      var claimed = false;
      for (final schedule in schedules) {
        if (_disposed || _suspended) break;
        final now = _now();
        final slot = _dayKey(now);
        final due = schedule.at(now);
        if (!schedule.enabled ||
            schedule.lastSlot == slot ||
            due.hour != schedule.hour ||
            due.isBefore(_startedAt) ||
            due.millisecondsSinceEpoch < schedule.updatedAt ||
            now.isBefore(due) ||
            !now.isBefore(due.add(const Duration(minutes: 1)))) {
          continue;
        }
        if (await _submit(schedule, now, slot: slot)) claimed = true;
      }
      if (claimed) await refresh();
    } catch (failure) {
      _recordError(failure);
    }
  }

  Future<bool> runNow(UploadSchedule schedule) {
    if (_disposed || _suspended) return Future.value(false);
    late final Future<bool> operation;
    operation = _submit(
      schedule,
      _now(),
    ).whenComplete(() => _submissions.remove(operation));
    _submissions.add(operation);
    return operation;
  }

  Future<bool> _submit(
    UploadSchedule schedule,
    DateTime time, {
    String? slot,
  }) async {
    final run = await history.claimUploadSchedule(schedule, time, slot: slot);
    if (run == null) return false;
    final target = schedule.destination.target;
    final TosClient client;
    try {
      client = clientFor(target);
    } on StateError {
      await history.finishUploadSchedule(
        run.id,
        'waitingForLogin',
        '请登录策略绑定的存储连接。',
      );
      return true;
    } catch (failure) {
      await history.finishUploadSchedule(
        run.id,
        'failed',
        describeError(failure),
      );
      return true;
    }
    try {
      await queue.enqueueScheduledUpload(
        target,
        schedule.destination.prefix,
        schedule.sourcePath,
        client,
        id: run.transferId,
      );
    } catch (failure) {
      await history.finishUploadSchedule(
        run.id,
        'failed',
        describeError(failure),
      );
    }
    return true;
  }

  Future<void> suspend() async {
    _suspended = true;
    _syncTimer();
    await _polling;
    await Future.wait(
      _submissions.map((run) => run.then<void>((_) {}, onError: _recordError)),
    );
  }

  void resume() {
    _suspended = false;
    _syncTimer();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

String _dayKey(DateTime time) =>
    '${time.year}-${time.month.toString().padLeft(2, '0')}-${time.day.toString().padLeft(2, '0')}';
