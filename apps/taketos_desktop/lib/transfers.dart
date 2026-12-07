import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

import 'models.dart';
import 'transfer_history.dart';

part 'download_resume.dart';
part 'upload_resume.dart';
part 'upload_folder.dart';

const _mib = 1024 * 1024;
const multipartThreshold = 128 * _mib;
const maxObjectBytes = 10000 * 5 * 1024 * _mib;

int partSizeFor(int bytes, {int preferredMiB = 64}) => math.max(
  preferredMiB * _mib,
  ((bytes + 9999) ~/ 10000 + _mib - 1) ~/ _mib * _mib,
);

enum TransferState {
  queued,
  scanning,
  preparing,
  connecting,
  running,
  committing,
  conflict,
  failed,
  cancelling,
  pausing,
  paused,
  sourceChanged,
  uploadExpired,
  waitingForLogin,
  cancelled,
  skipped,
  complete,
  unknown,
}

final _transferSession =
    '${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 32)}';
var _transferSequence = 0;

sealed class TransferEntry {
  TransferEntry({String? id, int? createdAt})
    : id = id ?? '$_transferSession-${++_transferSequence}',
      createdAt = createdAt ?? DateTime.now().millisecondsSinceEpoch;

  final String id;
  final int createdAt;
  TransferState? _lastRecordedState;

  TransferState get state;

  bool get isActive => switch (state) {
    TransferState.queued ||
    TransferState.scanning ||
    TransferState.preparing ||
    TransferState.connecting ||
    TransferState.running ||
    TransferState.committing ||
    TransferState.cancelling ||
    TransferState.pausing => true,
    _ => false,
  };

  bool get isFinished =>
      state == TransferState.complete ||
      state == TransferState.cancelled ||
      state == TransferState.skipped;
}

final class TransferTask extends TransferEntry {
  TransferTask.upload(
    this.target,
    this.key,
    this.localPath,
    this.client, {
    this.scheduled = false,
    super.id,
    super.createdAt,
  }) : uploading = true;
  TransferTask.download(
    this.target,
    this.key,
    this.localPath,
    this.client,
    int? total, {
    super.id,
    super.createdAt,
  }) : uploading = false,
       scheduled = false,
       _total = total;

  final BucketTarget target;
  final bool uploading;
  final bool scheduled;
  final String localPath;
  String key;
  TosClient client;
  FolderTransfer? _folder;
  TransferState _state = TransferState.queued;

  @override
  TransferState get state => _state;

  set state(TransferState value) {
    final folder = _folder;
    if (folder != null) {
      folder._counts[_state.index]--;
      folder._counts[value.index]++;
      if (value == TransferState.running) folder._hasStarted = true;
    }
    _state = value;
  }

  TosCancellation cancellation = TosCancellation();
  String? detail;
  String? savedPath;
  int? _total;
  int get bytes => _bytes;
  int _bytes = 0;

  set bytes(int value) {
    final folder = _folder;
    if (folder != null) folder._bytes += value - _bytes;
    _bytes = value;
  }

  int? get total => _total;

  set total(int? value) {
    final folder = _folder;
    if (folder != null) folder._total += (value ?? 0) - (_total ?? 0);
    _total = value;
  }

  double speed = 0;
  int _lastBytes = 0;
  int _lastTick = 0;
  final _watch = Stopwatch();
  String? _confirmedETag;
  String? _uploadId;
  int? _partSize;
  String? _uploadHash;
  bool _uploadCommitPending = false;
  bool _reconcileUpload = false;
  final _parts = <int, UploadedPart>{};
  final _inFlight = <int, int>{};
  bool _cleanupPending = false;
  bool _pauseRequested = false;
  String _downloadETag = '';
  String _downloadVersion = '';
  int _checkpoint = 0;
  String? _publishPath;
  String? _publishHash;

  bool get canPause => const {
    TransferState.queued,
    TransferState.preparing,
    TransferState.connecting,
    TransferState.running,
  }.contains(state);
  bool get canCheckUpload => uploading && _uploadCommitPending;
  bool get canResume =>
      !(_folder?._cancellation.isCancelled ?? false) &&
      (state == TransferState.paused ||
          state == TransferState.failed ||
          state == TransferState.waitingForLogin ||
          (state == TransferState.unknown && canCheckUpload));
  bool get canRestart =>
      !(_folder?._cancellation.isCancelled ?? false) &&
      (state == TransferState.sourceChanged ||
          state == TransferState.uploadExpired ||
          (!uploading &&
              state == TransferState.failed &&
              (_checkpoint > 0 || _publishPath != null)));

  bool get isDirectoryMarker =>
      uploading && _folder != null && key.endsWith('/');
  String get address => tosAddress(target.bucket, key);
  bool get canRetry =>
      !(_folder?._cancellation.isCancelled ?? false) &&
      (state == TransferState.failed || state == TransferState.conflict);
  bool get canCancel => switch (state) {
    TransferState.queued ||
    TransferState.preparing ||
    TransferState.connecting ||
    TransferState.running ||
    TransferState.conflict ||
    TransferState.failed ||
    TransferState.paused ||
    TransferState.sourceChanged ||
    TransferState.uploadExpired ||
    TransferState.waitingForLogin => true,
    TransferState.unknown => canCheckUpload,
    _ => false,
  };
}

final class FolderTransfer extends TransferEntry {
  FolderTransfer._(
    this.target,
    this.prefix,
    this.localPath,
    this._client, {
    this.uploading = false,
    this.scheduled = false,
    super.id,
    super.createdAt,
  });

  final BucketTarget target;
  final String prefix;
  final String localPath;
  final bool uploading;
  final bool scheduled;
  TosClient _client;
  TosCancellation _cancellation = TosCancellation();
  bool _pauseRequested = false;
  String? _folderStage;
  final _counts = List<int>.filled(TransferState.values.length, 0);
  List<TransferTask> _files = const [];
  TransferState? _phase = TransferState.queued;
  String? _detail;
  bool _hasStarted = false;
  int _discovered = 0;
  int _bytes = 0;
  int _total = 0;

  String get address => tosAddress(target.bucket, prefix);
  List<TransferTask> get files => _files;
  String? get detail => _detail;
  String? savedPath;
  int get discovered => _discovered;
  int get bytes => _bytes;
  int get total => _total;
  int get completed => _counts[TransferState.complete.index];
  int get skipped => _counts[TransferState.skipped.index];
  int get conflicts => _counts[TransferState.conflict.index];
  int get failed =>
      _counts[TransferState.failed.index] +
      _counts[TransferState.sourceChanged.index] +
      _counts[TransferState.uploadExpired.index] +
      _counts[TransferState.unknown.index] +
      conflicts;
  int get cancelled => _counts[TransferState.cancelled.index];
  bool get canPause =>
      isActive &&
      state != TransferState.cancelling &&
      state != TransferState.pausing;
  bool get canResume =>
      state == TransferState.paused ||
      state == TransferState.failed ||
      state == TransferState.waitingForLogin;
  bool get canCancel =>
      canPause ||
      canResume ||
      (uploading &&
          state == TransferState.failed &&
          _files.any((file) => file.canCancel));

  @override
  TransferState get state {
    if (_phase case final phase?) return phase;
    final queued = _counts[TransferState.queued.index];
    final connecting =
        _counts[TransferState.connecting.index] +
        _counts[TransferState.preparing.index];
    final running = _counts[TransferState.running.index];
    final stopping =
        _counts[TransferState.cancelling.index] +
        _counts[TransferState.pausing.index] +
        _counts[TransferState.committing.index];
    if (queued + connecting + running + stopping > 0) {
      if (_pauseRequested) return TransferState.pausing;
      if (_cancellation.isCancelled) return TransferState.cancelling;
      if (!_hasStarted && connecting > 0) return TransferState.connecting;
      return _hasStarted ? TransferState.running : TransferState.queued;
    }
    if (_counts[TransferState.waitingForLogin.index] != 0) {
      return TransferState.waitingForLogin;
    }
    if (_pauseRequested || _counts[TransferState.paused.index] != 0) {
      return TransferState.paused;
    }
    if (_cancellation.isCancelled) {
      if (uploading && _files.any((file) => file._cleanupPending)) {
        return TransferState.failed;
      }
      return TransferState.cancelled;
    }
    if (failed != 0) return TransferState.failed;
    return cancelled != 0 ? TransferState.cancelled : TransferState.complete;
  }

  void _attach(List<TransferTask> children) {
    _files = List.unmodifiable(children);
    _counts.fillRange(0, _counts.length, 0);
    _total = 0;
    _bytes = 0;
    for (final child in children) {
      child._folder = this;
      _counts[child.state.index]++;
      _total += child.total ?? 0;
      _bytes += child.bytes;
    }
    _phase = null;
  }
}

class TransferQueue extends ChangeNotifier {
  TransferQueue({this.onUploaded, this.history, this.onEnded});
  final void Function(TransferTask)? onUploaded;
  final TransferHistory? history;
  final void Function(TransferRecord)? onEnded;
  final _entries = <TransferEntry>[];
  late final List<TransferEntry> entries = UnmodifiableListView(_entries);
  final _queuedUploads = Queue<TransferTask>();
  final _queuedDownloads = Queue<TransferTask>();
  final _awaitingScan = Queue<FolderTransfer>();
  FolderTransfer? _scanningFolder;
  final _running = <TransferTask>{};
  final _restoringDownloads = <String>{};
  TransferSettings _settings = const TransferSettings();
  bool _disposed = false;

  void configure(TransferSettings settings) {
    if (identical(_settings, settings)) return;
    _settings = settings;
    _pump();
  }

  int get activeCount => _entries.where((entry) => entry.isActive).length;

  bool get hasPending => _entries.any(
    (entry) =>
        entry.isActive || (entry is TransferTask && entry._cleanupPending),
  );

  void add(Iterable<TransferTask> newTasks) => _addEntries(newTasks.toList());

  void _afterRecording(VoidCallback start) {
    final store = history;
    if (store == null) {
      start();
    } else {
      unawaited(
        store.flush().then((_) {
          if (!_disposed) start();
        }),
      );
    }
  }

  void addDownloads(
    BucketTarget target,
    List<ObjectRow> rows,
    String destination,
    TosClient client,
  ) {
    for (final row in rows) {
      if (!target.includes(row.key) ||
          (row.isFolder && !row.key.endsWith('/'))) {
        throw const FormatException('无效的下载路径。');
      }
    }
    final added = <TransferEntry>[];
    for (final row in rows) {
      if (row.isFolder) {
        added.add(FolderTransfer._(target, row.key, destination, client));
      } else {
        final task = TransferTask.download(
          target,
          row.key,
          destination,
          client,
          row.size,
        );
        added.add(task);
      }
    }
    _addEntries(added);
  }

  void _addEntries(List<TransferEntry> added) {
    if (_disposed || added.isEmpty) return;
    _entries.addAll(added);
    for (final entry in added) {
      _remember(entry);
    }
    _notify();
    _afterRecording(() {
      for (final entry in added) {
        switch (entry) {
          case TransferTask():
            _queue(entry);
          case FolderTransfer():
            _awaitingScan.add(entry);
        }
      }
      _pump();
      _scanNext();
    });
  }

  void _scanNext() {
    if (_disposed || _scanningFolder != null) return;
    while (_awaitingScan.isNotEmpty) {
      final folder = _awaitingScan.removeFirst();
      if (folder._cancellation.isCancelled ||
          folder.state != TransferState.queued) {
        continue;
      }
      _scanningFolder = folder;
      unawaited(_prepareFolder(folder, _settings));
      return;
    }
  }

  Future<void> _prepareFolder(
    FolderTransfer folder,
    TransferSettings settings,
  ) async {
    if (folder.uploading) {
      await _prepareUploadFolder(folder);
      return;
    }
    final token = folder._cancellation;
    folder._phase = folder._folderStage == null
        ? TransferState.scanning
        : TransferState.preparing;
    _remember(folder);
    _notify();
    try {
      if (folder._folderStage == null) {
        final objects = await _listFolderForDownload(
          folder.target,
          folder.prefix,
          folder._client,
          settings,
          token,
          onPage: (count) {
            folder._discovered = count;
            _remember(folder);
            _notify();
          },
        );
        token.throwIfCancelled();
        folder._phase = TransferState.preparing;
        _remember(folder);
        _notify();
        final staged = await _stageDownloadFolder(
          folder.target,
          folder.prefix,
          objects,
          Directory(folder.localPath),
          folder._client,
          token,
          folder.id,
        );
        folder.savedPath = staged.localRoot;
        folder._folderStage = staged.staging;
        final phase = folder._phase;
        folder._attach(staged.files);
        folder._phase = phase;
        history?.record(staged.files.map(_snapshot));
        await _persistTransfer(folder);
      }
      token.throwIfCancelled();
      await _finishFolderStage(folder);
      token.throwIfCancelled();
      folder._phase = null;
      for (final file in folder.files) {
        if (file.state == TransferState.paused) {
          file._pauseRequested = false;
          file.cancellation = TosCancellation();
          file.state = TransferState.queued;
          history?.record([_snapshot(file)]);
        }
      }
      _queuedDownloads.addAll(folder.files);
      _pump();
    } catch (error) {
      folder._phase = token.isCancelled
          ? (folder._pauseRequested
                ? TransferState.paused
                : TransferState.cancelled)
          : TransferState.failed;
      if (!token.isCancelled) folder._detail = describeError(error);
      if (token.isCancelled && !folder._pauseRequested) {
        _discardFolderStage(folder);
      }
    } finally {
      _scanningFolder = null;
      _remember(folder);
      _notify();
      _scanNext();
    }
  }

  void _queue(TransferTask task) {
    (task.uploading ? _queuedUploads : _queuedDownloads).add(task);
  }

  void retry(TransferTask task, TosClient client, {String? overwriteETag}) {
    if (!task.canRetry && !task.canResume) return;
    task.client = client;
    task._pauseRequested = false;
    if (overwriteETag != null) {
      task._confirmedETag = overwriteETag.isEmpty ? null : overwriteETag;
    }
    task.state = TransferState.queued;
    task.detail = null;
    task.cancellation = TosCancellation();
    _remember(task);
    _queue(task);
    _notify();
    _pump();
  }

  Future<void> renameAndRetry(
    TransferTask task,
    TosClient client,
    String name,
  ) async {
    if (task.state != TransferState.conflict) return;
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains(r'\')) {
      throw const FormatException('请输入新的文件名。');
    }
    final nextKey = task.key.substring(0, task.key.lastIndexOf('/') + 1) + name;
    if (nextKey == task.key) throw const FormatException('请使用不同的文件名。');
    task.state = TransferState.cancelling;
    _notify();
    try {
      await _abortParts(task);
      task.key = nextKey;
      task._confirmedETag = null;
      task.state = TransferState.conflict;
      retry(task, client);
    } catch (error) {
      task.state = TransferState.conflict;
      task.detail = describeError(error);
      _notify();
      rethrow;
    }
  }

  Future<String?> currentETag(TransferTask task, TosClient client) async {
    try {
      final result = await client.headObject(
        HeadObjectInput(task.target.bucket, task.key)
          ..options = TosRequestOptions(
            timeout: _settings.timeout,
            maxRetries: _settings[TransferOption.retries],
          ),
      );
      if (result.etag.isEmpty) throw StateError('无法取得对象的 ETag。');
      return result.etag;
    } on TosServerException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<void> cancel(TransferTask task) async {
    if (!task.canCancel) return;
    final running = _running.contains(task);
    task._pauseRequested = false;
    (task.uploading ? _queuedUploads : _queuedDownloads).remove(task);
    task.state = TransferState.cancelling;
    task.cancellation.cancel();
    _notify();
    if (!running) await _finishCancel(task);
  }

  Future<void> cancelFolder(FolderTransfer folder) async {
    await _cancelFolder(folder);
    _notify();
    _pump();
    _scanNext();
  }

  Future<void> _cancelFolder(FolderTransfer folder) async {
    if (!folder.canCancel) return;
    folder._pauseRequested = false;
    folder._cancellation.cancel();
    _awaitingScan.remove(folder);
    (folder.uploading ? _queuedUploads : _queuedDownloads).removeWhere(
      (task) => identical(task._folder, folder),
    );
    if (folder._phase != null) {
      folder._phase = identical(_scanningFolder, folder)
          ? TransferState.cancelling
          : TransferState.cancelled;
    }
    if (folder.uploading) {
      if (folder.savedPath != null && !identical(_scanningFolder, folder)) {
        folder._phase = null;
      }
      await _cancelFolderUploads(folder);
      _remember(folder);
      return;
    }
    for (final task in folder.files) {
      if (const {
        TransferState.queued,
        TransferState.paused,
        TransferState.failed,
        TransferState.sourceChanged,
        TransferState.waitingForLogin,
      }.contains(task.state)) {
        try {
          _discardDownloadPart(task);
          task.state = TransferState.cancelled;
        } on FileSystemException catch (error) {
          task.state = TransferState.failed;
          task.detail = describeError(error);
        }
        history?.record([_snapshot(task)]);
      } else if (task.state == TransferState.running ||
          task.state == TransferState.connecting) {
        task.state = TransferState.cancelling;
        task.cancellation.cancel();
      }
    }
    if (!identical(_scanningFolder, folder)) _discardFolderStage(folder);
    _remember(folder);
  }

  Future<void> cancelPending() async {
    // Mark every queued folder cancelled before any scan can advance.
    final cancellations = [
      for (final entry in _entries.whereType<FolderTransfer>())
        _cancelFolder(entry),
      for (final task in _entries.whereType<TransferTask>())
        if (task.canCancel) cancel(task),
    ];
    await Future.wait(cancellations);
    while (_running.isNotEmpty || _scanningFolder != null) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    _notify();
  }

  Future<void> _finishCancel(TransferTask task) async {
    try {
      if (task.uploading) {
        await _abortParts(task);
      } else {
        _discardDownloadPart(task);
      }
      task._cleanupPending = false;
      task.detail = null;
      task.state = TransferState.cancelled;
    } catch (error) {
      task.state = TransferState.failed;
      task._cleanupPending = true;
      task.detail = '临时文件或分片清理失败。可再次取消以重试清理。\n${describeError(error)}';
    }
    _remember(task);
    _notify();
  }

  void removeFinished() {
    _entries.removeWhere((entry) => entry.isFinished);
    _notify();
  }

  void forgetHistory(String? id) {
    _entries.removeWhere(
      (entry) =>
          !entry.isActive &&
          (entry.isFinished ||
              (entry is TransferTask &&
                  entry.uploading &&
                  entry._uploadId == null &&
                  !entry._uploadCommitPending)) &&
          (id == null || id == entry.id),
    );
    _notify();
  }

  TransferTask? _nextQueued(Queue<TransferTask> queue) {
    while (queue.isNotEmpty) {
      final task = queue.removeFirst();
      if (task.state == TransferState.queued) return task;
    }
    return null;
  }

  void _pump() {
    while (!_disposed) {
      final uploads = _running.where((task) => task.uploading).length;
      final canUpload = uploads < _settings[TransferOption.uploadTasks];
      final canDownload =
          _running.length - uploads < _settings[TransferOption.downloadTasks];
      final next =
          (canUpload ? _nextQueued(_queuedUploads) : null) ??
          (canDownload ? _nextQueued(_queuedDownloads) : null);
      if (next == null) return;
      _running.add(next);
      next.state = next.uploading
          ? TransferState.running
          : TransferState.connecting;
      unawaited(_run(next, _settings));
    }
  }

  Future<void> _run(TransferTask task, TransferSettings settings) async {
    try {
      task._watch
        ..reset()
        ..start();
      task.bytes = task.uploading
          ? task._confirmedUploadBytes
          : task._checkpoint;
      task._lastBytes = task.bytes;
      task._lastTick = 0;
      task.speed = 0;
      _remember(task);
      _notify();
      if (task._cleanupPending) {
        await _abortParts(task);
        task._cleanupPending = false;
      }
      if (task.uploading) {
        await _upload(task, settings);
      } else {
        await _download(task, settings);
      }
      task.state = TransferState.complete;
      if (task.uploading) onUploaded?.call(task);
    } on TosCancelled {
      await _finishStopped(task);
    } on TosServerException catch (error) {
      if (task.cancellation.isCancelled) {
        await _finishStopped(task);
      } else if (_needsNewCredentials(error)) {
        task.state = TransferState.waitingForLogin;
        task.detail = '凭证已失效，请更新原连接的凭证后继续。';
        if (task._folder case final folder?) pause(folder);
      } else if (!task.uploading &&
          (error.statusCode == 412 || error.code == 'NoSuchVersion')) {
        task.state = TransferState.sourceChanged;
        task.detail = '源对象已变化或保存的版本不可用。可确认后从头下载。';
      } else if (task.scheduled &&
          (error.statusCode == 412 || error.code == 'ObjectAlreadyExists')) {
        try {
          await _abortParts(task);
          task.state = TransferState.skipped;
          task.detail = '目标已有同名对象。';
        } catch (cleanupError) {
          task.state = TransferState.failed;
          task._cleanupPending = true;
          task.detail = '分片清理失败。\n${describeError(cleanupError)}';
        }
      } else {
        task.state =
            task.uploading &&
                (error.statusCode == 412 || error.code == 'ObjectAlreadyExists')
            ? TransferState.conflict
            : TransferState.failed;
        task.detail = describeError(error);
      }
    } catch (error) {
      if (task.cancellation.isCancelled) {
        await _finishStopped(task);
      } else {
        task.state = error is _CommitUnknown
            ? TransferState.unknown
            : error is _DownloadSourceChanged || error is _UploadSourceChanged
            ? TransferState.sourceChanged
            : error is _UploadExpired
            ? TransferState.uploadExpired
            : TransferState.failed;
        task.detail = describeError(error);
      }
    } finally {
      if (!task.uploading &&
          task.state == TransferState.failed &&
          task._checkpoint == 0 &&
          task._publishPath == null) {
        try {
          _discardDownloadPart(task);
        } on FileSystemException {
          // Retain the original transfer error.
        }
      }
      task._watch.stop();
      _running.remove(task);
      _remember(task);
      _notify();
      _pump();
    }
  }

  void _progress(TransferTask task, int bytes) {
    task.bytes = bytes;
    final elapsed = task._watch.elapsedMilliseconds;
    final delta = elapsed - task._lastTick;
    if (delta < 200 || _disposed) return;
    task.speed = math.max(0, (bytes - task._lastBytes) * 1000 / delta);
    task._lastBytes = bytes;
    task._lastTick = elapsed;
    _notify();
  }

  Future<void> _upload(TransferTask task, TransferSettings settings) async {
    if (task._uploadCommitPending &&
        await _checkUploadedObject(task, settings)) {
      task.bytes = task.total!;
      task._clearUploadSession();
      return;
    }
    if (task._folder != null || task.scheduled) {
      await _checkUploadPath(task.localPath, directory: task.isDirectoryMarker);
    }
    if (task.isDirectoryMarker) {
      await _uploadDirectoryMarker(task, settings);
      return;
    }
    final file = File(task.localPath);
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) {
      if (task._uploadCommitPending) {
        throw const _CommitUnknown('本地源文件已移动，请检查目标对象后重试。');
      }
      throw const _UploadSourceChanged();
    }
    if (stat.size > maxObjectBytes) throw StateError('文件超过 TOS 单个对象大小上限。');
    if (task._uploadId != null && stat.size != task.total) {
      if (task._uploadCommitPending) {
        throw const _CommitUnknown('本地源文件已变化，请检查目标对象后重试。');
      }
      throw const _UploadSourceChanged();
    }
    task.total = stat.size;
    task.cancellation.throwIfCancelled();
    if (task.scheduled &&
        task._uploadId == null &&
        await _scheduledTargetExists(task, settings)) {
      throw TosServerException('ObjectAlreadyExists')..statusCode = 412;
    }
    if (stat.size < multipartThreshold && task._uploadId == null) {
      await _uploadSingle(task, file, stat, settings);
    } else {
      await _uploadMultipart(task, file, stat, settings);
    }
  }

  Future<void> _uploadSingle(
    TransferTask task,
    File file,
    FileStat stat,
    TransferSettings settings,
  ) async {
    final token = task.cancellation;
    Stream<List<int>> data() async* {
      var sent = 0;
      token.throwIfCancelled();
      await for (final chunk in file.openRead(0, stat.size)) {
        token.throwIfCancelled();
        sent += chunk.length;
        if (sent == stat.size && !_sameFile(stat, await file.stat())) {
          throw StateError('上传期间源文件发生变化。');
        }
        yield chunk;
      }
    }

    final input =
        PutObjectInput(
            task.target.bucket,
            task.key,
            stat.size == 0 ? null : data(),
          )
          ..contentLength = stat.size
          ..ifNoneMatch = task._confirmedETag == null ? '*' : ''
          ..matchETag = task._confirmedETag ?? ''
          ..options = TosRequestOptions(
            cancellation: token,
            timeout: settings.timeout,
            retry: false,
            onUpload: (sent, _) {
              _progress(task, sent);
              if (sent == stat.size && !token.isCancelled) {
                task.state = TransferState.committing;
                _notify();
              }
            },
          );
    if (stat.size == 0) {
      task.state = TransferState.committing;
      _notify();
    }
    try {
      await task.client.putObject(input);
    } on TosClientException catch (error) {
      if (task.state == TransferState.committing) throw _CommitUnknown(error);
      rethrow;
    } on TosServerException catch (error) {
      if (task.state == TransferState.committing && error.statusCode >= 500) {
        throw _CommitUnknown(error);
      }
      rethrow;
    }
    _progress(task, stat.size);
  }

  Future<void> _uploadMultipart(
    TransferTask task,
    File file,
    FileStat stat,
    TransferSettings settings,
  ) async {
    final client = task.client;
    final bucket = task.target.bucket;
    final token = task.cancellation;
    final key = task.key;
    if (task._uploadId == null &&
        task._confirmedETag == null &&
        !task.scheduled) {
      try {
        final etag = await currentETag(task, client);
        if (etag != null) {
          throw TosServerException('ObjectAlreadyExists')
            ..statusCode = 412
            ..message = '目标对象已存在。';
        }
      } on TosServerException catch (error) {
        if (error.statusCode != 403 || _needsNewCredentials(error)) rethrow;
        // A write-only grant can still upload using the server-side condition.
      }
    }
    token.throwIfCancelled();
    final size =
        task._partSize ??
        partSizeFor(stat.size, preferredMiB: settings[TransferOption.partSize]);
    final count = (stat.size + size - 1) ~/ size;
    task.state = TransferState.preparing;
    _notify();
    final fingerprint = await _fingerprintUpload(file, size, token);
    if (!_sameFile(stat, await file.stat()) ||
        (task._uploadHash != null && task._uploadHash != fingerprint.hash)) {
      if (task._uploadCommitPending) {
        throw const _CommitUnknown('本地源文件已变化，请检查目标对象后重试。');
      }
      throw const _UploadSourceChanged();
    }
    token.throwIfCancelled();
    task.state = TransferState.connecting;
    _notify();
    if (task._uploadId == null) {
      final result = await client.createMultipartUpload(
        CreateMultipartUploadInput(bucket, key)
          ..meta[_uploadMetadataKey] = '${task.id}:${fingerprint.hash}'
          ..options = TosRequestOptions(
            timeout: settings.timeout,
            retry: false,
          ),
      );
      if (result.uploadId.isEmpty) throw StateError('服务端未返回上传会话 ID。');
      task._uploadId = result.uploadId;
      task._uploadHash = fingerprint.hash;
      task._partSize = size;
      await _persistTransfer(task);
    } else if (task._reconcileUpload || task._uploadCommitPending) {
      await _reconcileUploadParts(task, settings, count);
    }
    token.throwIfCancelled();
    task.state = TransferState.running;
    _notify();
    var next = 1;
    Object? partFailure;
    StackTrace? partStack;
    task._inFlight.clear();
    var confirmed = task._confirmedUploadBytes;
    var inFlight = 0;
    int transferred() => confirmed + inFlight;
    _progress(task, transferred());

    Future<void> worker() async {
      while (partFailure == null && !token.isCancelled && next <= count) {
        final number = next++;
        if (task._parts.containsKey(number)) continue;
        final offset = (number - 1) * size;
        final length = math.min(size, stat.size - offset);
        try {
          final result = await client.uploadPartFromFile(
            UploadPartFromFileInput(
                bucket,
                key,
                task._uploadId!,
                number,
                file.path,
              )
              ..offset = offset
              ..partSize = length
              ..contentMd5 = fingerprint.parts[number - 1]
              ..options = TosRequestOptions(
                cancellation: token,
                timeout: settings.timeout,
                maxRetries: settings[TransferOption.retries],
                onUpload: (bytes, _) {
                  inFlight += bytes - (task._inFlight[number] ?? 0);
                  task._inFlight[number] = bytes;
                  _progress(task, transferred());
                },
              ),
          );
          if (result.etag.isEmpty) throw StateError('服务端未返回分片 ETag。');
          task._parts[number] = UploadedPart(number, result.etag)
            ..size = length;
          confirmed += length;
        } catch (error, stack) {
          partFailure ??= error;
          partStack ??= stack;
        } finally {
          inFlight -= task._inFlight.remove(number) ?? 0;
          _progress(task, transferred());
          if (number % 16 == 0) _remember(task);
        }
      }
    }

    await Future.wait(
      List.generate(
        math.min(settings[TransferOption.uploadParts], count),
        (_) => worker(),
      ),
    );
    token.throwIfCancelled();
    if (partFailure != null) {
      Error.throwWithStackTrace(partFailure!, partStack!);
    }
    if (!_sameFile(stat, await file.stat())) {
      if (task._uploadCommitPending) {
        throw const _CommitUnknown('本地源文件已变化，请检查目标对象后重试。');
      }
      throw const _UploadSourceChanged();
    }
    token.throwIfCancelled();
    task.state = TransferState.committing;
    task._uploadCommitPending = true;
    _notify();
    await _persistTransfer(task);
    try {
      await client.completeMultipartUpload(
        CompleteMultipartUploadInput(bucket, key, task._uploadId!)
          ..parts.addAll(task._parts.values)
          ..ifNoneMatch = task._confirmedETag == null ? '*' : ''
          ..ifMatch = task._confirmedETag ?? ''
          ..options = TosRequestOptions(
            timeout: settings.timeout,
            retry: false,
          ),
      );
    } on TosServerException catch (error) {
      if (error.statusCode >= 500 || error.statusCode == 404) {
        throw _CommitUnknown(error);
      }
      task._uploadCommitPending = false;
      rethrow;
    } catch (error) {
      throw _CommitUnknown(error);
    }
    task._clearUploadSession();
  }

  Future<void> _abortParts(TransferTask task) async {
    final uploadId = task._uploadId;
    if (uploadId == null) {
      task._clearUploadSession();
      return;
    }
    try {
      await task.client.abortMultipartUpload(
        AbortMultipartUploadInput(task.target.bucket, task.key, uploadId)
          ..options = const TosRequestOptions(
            timeout: Duration(seconds: 30),
            retry: false,
          ),
      );
    } on TosServerException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
    task._clearUploadSession();
  }

  bool _sameFile(FileStat a, FileStat b) =>
      a.type == b.type &&
      a.size == b.size &&
      a.modified == b.modified &&
      a.changed == b.changed;

  void _remember(TransferEntry entry) {
    if (history == null && onEnded == null) return;
    final record = _snapshot(entry);
    history?.record([record]);
    if (entry case TransferTask(:final _folder?)) {
      _remember(_folder);
      return;
    }
    final previous = entry._lastRecordedState;
    entry._lastRecordedState = entry.state;
    if (previous != null &&
        previous != entry.state &&
        !entry.isActive &&
        entry.state != TransferState.paused &&
        entry.state != TransferState.waitingForLogin &&
        entry.state != TransferState.cancelled) {
      onEnded?.call(record);
    }
  }

  TransferRecord _snapshot(TransferEntry entry) {
    final target = switch (entry) {
      TransferTask() => entry.target,
      FolderTransfer() => entry.target,
    };
    return TransferRecord({
      'id': entry.id,
      'target': jsonEncode(target.toJson()),
      'created_at': entry.createdAt,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
      'state': entry.state.name,
      ...switch (entry) {
        TransferTask() => {
          'parent_id': entry._folder?.id,
          'kind': entry.uploading ? 'upload' : 'download',
          'scheduled': entry.scheduled ? 1 : null,
          'address': entry.address,
          'object_key': entry.key,
          'local_path': entry.localPath,
          'saved_path': entry.savedPath,
          'detail': entry.detail,
          'bytes': entry.bytes,
          'total': entry.total,
          'etag': entry._downloadETag,
          'version_id': entry._downloadVersion,
          'checkpoint': entry._checkpoint,
          'publish_path': entry._publishPath,
          'publish_hash': entry._publishHash,
          'upload_state': entry._uploadCheckpoint,
        },
        FolderTransfer() => {
          'kind': entry.uploading ? 'uploadFolder' : 'folder',
          'scheduled': entry.scheduled ? 1 : null,
          'skipped': entry.skipped,
          'address': entry.address,
          'object_key': entry.prefix,
          'local_path': entry.localPath,
          'saved_path': entry.savedPath,
          'detail': entry.detail,
          'bytes': entry.bytes,
          'total': entry.total,
          'discovered': entry.discovered,
          'completed': entry.completed,
          'failed': entry.failed,
          'cancelled': entry.cancelled,
          'child_count': entry.files.length,
          'folder_stage': entry._folderStage,
        },
      },
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final entry in _entries) {
      pause(entry);
    }
    super.dispose();
  }
}

class _CommitUnknown implements Exception {
  const _CommitUnknown(this.cause);
  final Object cause;

  @override
  String toString() => '上传提交结果待确认。请刷新桶检查目标对象。\n${describeError(cause)}';
}

Future<Map<String, int>> _listFolderForDownload(
  BucketTarget target,
  String prefix,
  TosClient client,
  TransferSettings settings,
  TosCancellation cancellation, {
  required void Function(int) onPage,
}) async {
  final objects = <String, int>{};
  var discovered = 0;
  final seenTokens = <String>{};
  var token = '';
  do {
    cancellation.throwIfCancelled();
    final page = await client.listObjectsType2(
      ListObjectsType2Input(target.bucket, prefix, 1000)
        ..listOnlyOnce = true
        ..continuationToken = token
        ..encodingType = 'url'
        ..options = TosRequestOptions(
          cancellation: cancellation,
          timeout: settings.timeout,
          maxRetries: settings[TransferOption.retries],
        ),
    );
    cancellation.throwIfCancelled();
    for (final entry in page.contents) {
      final key = decodeListedTosKey(entry.key, page.encodingType);
      if (key == prefix || !key.startsWith(prefix)) continue;
      if (!key.endsWith('/') && !objects.containsKey(key)) discovered++;
      objects[key] = entry.size;
    }
    onPage(discovered);
    if (!page.isTruncated) break;
    token = page.nextContinuationToken;
    if (token.isEmpty || !seenTokens.add(token)) {
      throw StateError('TOS 返回了无效的目录分页标记。');
    }
  } while (true);
  return objects;
}

Future<({String localRoot, String staging, List<TransferTask> files})>
_stageDownloadFolder(
  BucketTarget target,
  String prefix,
  Map<String, int> objects,
  Directory destination,
  TosClient client,
  TosCancellation cancellation,
  String id,
) async {
  cancellation.throwIfCancelled();
  final temporary = await destination.createTemp('.taketos-');
  var retain = false;
  try {
    final root = await Directory(p.join(temporary.path, 'folder')).create();
    final directories = <String, String>{'': root.path};
    final files = <({String key, String directory, int size})>[];
    for (final entry in objects.entries) {
      cancellation.throwIfCancelled();
      final relativeKey = entry.key.substring(prefix.length);
      final parts = relativeKey.split('/')..removeLast();
      var folderKey = '';
      var directory = root.path;
      for (final part in parts) {
        folderKey = '$folderKey$part/';
        if (!directories.containsKey(folderKey)) {
          final name = safeDownloadName(part);
          for (final candidate in _localNames(name, directory: true)) {
            final path = p.join(directory, candidate);
            if (await FileSystemEntity.type(path, followLinks: false) ==
                FileSystemEntityType.notFound) {
              await Directory(path).create();
              directories[folderKey] = path;
              break;
            }
          }
        }
        if (!directories.containsKey(folderKey)) {
          throw FileSystemException('没有可用的本地目录名', directory);
        }
        directory = directories[folderKey]!;
      }
      if (!relativeKey.endsWith('/')) {
        files.add((
          key: entry.key,
          directory: p.relative(directory, from: root.path),
          size: entry.value,
        ));
      }
    }
    cancellation.throwIfCancelled();
    final name = safeDownloadName(
      prefix.substring(0, prefix.length - 1).split('/').last,
    );
    final localRoot = _localNames(name, directory: true)
        .map((name) => p.join(destination.path, name))
        .firstWhere(
          (path) =>
              FileSystemEntity.typeSync(path, followLinks: false) ==
              FileSystemEntityType.notFound,
          orElse: () =>
              throw FileSystemException('没有可用的下载目录名', destination.path),
        );
    await _folderMarker(root.path, id).writeAsString(id, flush: true);
    cancellation.throwIfCancelled();
    retain = true;
    return (
      localRoot: localRoot,
      staging: root.path,
      files: [
        for (final file in files)
          TransferTask.download(
            target,
            file.key,
            p.normalize(p.join(localRoot, file.directory)),
            client,
            file.size,
          ),
      ],
    );
  } finally {
    if (!retain) {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException {
        // The unpublished directory contains no downloaded data.
      }
    }
  }
}

String safeDownloadName(String name) {
  var result = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .replaceFirst(RegExp(r'[. ]+$'), '');
  if (result.isEmpty) result = 'download';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
    caseSensitive: false,
  ).hasMatch(result)) {
    result = '_$result';
  }
  if (result.length > 160) {
    result = String.fromCharCodes(result.runes.take(80));
  }
  return result;
}

Iterable<String> _localNames(String basename, {required bool directory}) sync* {
  final stem = directory ? basename : p.basenameWithoutExtension(basename);
  final extension = directory ? '' : p.extension(basename);
  yield basename;
  for (var suffix = 1; suffix < 10000; suffix++) {
    yield '$stem ($suffix)$extension';
  }
}

bool _moveWithoutReplacing(
  String source,
  String target, {
  required bool directory,
}) {
  if (Platform.isWindows) return _WindowsMove.instance.move(source, target);
  if (FileSystemEntity.typeSync(target, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return false;
  }
  if (directory) {
    Directory(source).renameSync(target);
  } else {
    File(source).renameSync(target);
  }
  return true;
}

class _WindowsMove {
  _WindowsMove();
  static final instance = _WindowsMove();
  final _kernel = DynamicLibrary.open('kernel32.dll');
  late final _move = _kernel
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Pointer<Utf16>),
        int Function(Pointer<Utf16>, Pointer<Utf16>)
      >('MoveFileW');
  late final _lastError = _kernel
      .lookupFunction<Uint32 Function(), int Function()>('GetLastError');

  bool move(String source, String target) => using((arena) {
    if (_move(
          source.toNativeUtf16(allocator: arena),
          target.toNativeUtf16(allocator: arena),
        ) !=
        0) {
      return true;
    }
    final error = _lastError();
    if (error == 80 ||
        error == 183 ||
        FileSystemEntity.typeSync(target, followLinks: false) !=
            FileSystemEntityType.notFound) {
      return false;
    }
    throw FileSystemException('无法保存下载文件', target, OSError('MoveFileW', error));
  });
}
