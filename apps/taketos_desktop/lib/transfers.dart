import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

import 'models.dart';

const _mib = 1024 * 1024;
const multipartThreshold = 128 * _mib;
const maxObjectBytes = 10000 * 5 * 1024 * _mib;

int partSizeFor(int bytes) =>
    math.max(64 * _mib, ((bytes + 9999) ~/ 10000 + _mib - 1) ~/ _mib * _mib);

enum TransferState {
  queued,
  running,
  committing,
  conflict,
  failed,
  cancelling,
  cancelled,
  complete,
  unknown,
}

class TransferTask {
  TransferTask.upload(this.target, this.key, this.localPath, this.client)
    : uploading = true,
      total = null;
  TransferTask.download(
    this.target,
    this.key,
    this.localPath,
    this.client,
    this.total,
  ) : uploading = false;

  final BucketTarget target;
  final bool uploading;
  final String localPath;
  String key;
  TosClient client;
  TransferState state = TransferState.queued;
  TosCancellation cancellation = TosCancellation();
  String? detail;
  String? savedPath;
  int? total;
  int bytes = 0;
  double speed = 0;
  int _lastBytes = 0;
  int _lastTick = 0;
  final _watch = Stopwatch();
  String? _confirmedETag;
  String? _uploadId;
  FileStat? _uploadSource;
  final _parts = <int, UploadedPart>{};
  final _inFlight = <int, int>{};
  bool _cleanupPending = false;

  String get address => tosAddress(target.bucket, key);
  bool get canCancel => switch (state) {
    TransferState.queued ||
    TransferState.running ||
    TransferState.conflict ||
    TransferState.failed => true,
    _ => false,
  };
}

class TransferQueue extends ChangeNotifier {
  TransferQueue({this.onUploaded});
  final void Function(TransferTask)? onUploaded;
  final tasks = <TransferTask>[];
  int _running = 0;
  bool _disposed = false;

  bool get hasPending => tasks.any(
    (task) =>
        task._uploadId != null ||
        task.state == TransferState.running ||
        task.state == TransferState.committing ||
        task.state == TransferState.queued ||
        task.state == TransferState.cancelling,
  );

  void add(Iterable<TransferTask> newTasks) {
    tasks.addAll(newTasks);
    _notify();
    _pump();
  }

  void retry(TransferTask task, TosClient client, {String? overwriteETag}) {
    if (task.state != TransferState.failed &&
        task.state != TransferState.conflict) {
      return;
    }
    task.client = client;
    if (overwriteETag != null) {
      task._confirmedETag = overwriteETag.isEmpty ? null : overwriteETag;
    }
    task.state = TransferState.queued;
    task.detail = null;
    task.cancellation = TosCancellation();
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
          ..options = const TosRequestOptions(timeout: Duration(seconds: 30)),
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
    final running = task.state == TransferState.running;
    task.state = TransferState.cancelling;
    task.cancellation.cancel();
    _notify();
    if (!running) await _finishCancel(task);
  }

  Future<void> cancelPending() async {
    await Future.wait(tasks.where((task) => task.canCancel).map(cancel));
    while (_running != 0) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> _finishCancel(TransferTask task) async {
    try {
      await _abortParts(task);
      task.state = TransferState.cancelled;
    } catch (error) {
      task.state = TransferState.failed;
      task._cleanupPending = true;
      task.detail = '分片清理失败。可再次取消以重试清理。\n${describeError(error)}';
    }
    _notify();
  }

  void removeFinished() {
    tasks.removeWhere(
      (task) =>
          task.state == TransferState.complete ||
          task.state == TransferState.cancelled,
    );
    _notify();
  }

  void _pump() {
    while (!_disposed && _running < 2) {
      final next = tasks
          .where((task) => task.state == TransferState.queued)
          .firstOrNull;
      if (next == null) return;
      _running++;
      next.state = TransferState.running;
      unawaited(_run(next));
    }
  }

  Future<void> _run(TransferTask task) async {
    try {
      task._watch
        ..reset()
        ..start();
      task.bytes = 0;
      task._lastBytes = 0;
      task._lastTick = 0;
      task.speed = 0;
      _notify();
      if (task._cleanupPending) {
        await _abortParts(task);
        task._cleanupPending = false;
      }
      if (task.uploading) {
        await _upload(task);
      } else {
        await _download(task);
      }
      task.state = TransferState.complete;
      if (task.uploading) onUploaded?.call(task);
    } on TosCancelled {
      await _finishCancel(task);
    } on TosServerException catch (error) {
      if (task.cancellation.isCancelled) {
        await _finishCancel(task);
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
        await _finishCancel(task);
      } else {
        task.state = error is _CommitUnknown
            ? TransferState.unknown
            : TransferState.failed;
        task.detail = describeError(error);
      }
    } finally {
      task._watch.stop();
      _running--;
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

  Future<void> _upload(TransferTask task) async {
    final file = File(task.localPath);
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw StateError('本地文件已移动，或拖入项是目录。');
    }
    if (stat.size > maxObjectBytes) throw StateError('文件超过 TOS 单个对象大小上限。');
    task.total = stat.size;
    task.cancellation.throwIfCancelled();
    if (task._uploadId != null && !_sameFile(task._uploadSource!, stat)) {
      await _abortParts(task);
      throw StateError('源文件发生变化，请重新选择文件。');
    }
    if (stat.size < multipartThreshold) {
      await _uploadSingle(task, file, stat);
    } else {
      await _uploadMultipart(task, file, stat);
    }
  }

  Future<void> _uploadSingle(
    TransferTask task,
    File file,
    FileStat stat,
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
            timeout: const Duration(hours: 1),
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
  ) async {
    final client = task.client;
    final bucket = task.target.bucket;
    final token = task.cancellation;
    final key = task.key;
    if (task._confirmedETag == null) {
      try {
        final etag = await currentETag(task, client);
        if (etag != null) {
          throw TosServerException('ObjectAlreadyExists')
            ..statusCode = 412
            ..message = '目标对象已存在。';
        }
      } on TosServerException catch (error) {
        if (error.statusCode != 403) rethrow;
        // A write-only grant can still upload using the server-side condition.
      }
    }
    token.throwIfCancelled();
    if (task._uploadId == null) {
      final result = await client.createMultipartUpload(
        CreateMultipartUploadInput(bucket, key)
          ..options = const TosRequestOptions(
            timeout: Duration(seconds: 45),
            retry: false,
          ),
      );
      task._uploadSource = stat;
      task._uploadId = result.uploadId;
    }
    token.throwIfCancelled();
    final size = partSizeFor(stat.size);
    final count = (stat.size + size - 1) ~/ size;
    var next = 1;
    Object? partFailure;
    StackTrace? partStack;
    task._inFlight.clear();
    int transferred() =>
        task._parts.values.fold(0, (sum, part) => sum + part.size) +
        task._inFlight.values.fold(0, (sum, bytes) => sum + bytes);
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
              ..options = TosRequestOptions(
                cancellation: token,
                timeout: const Duration(hours: 1),
                onUpload: (bytes, _) {
                  task._inFlight[number] = bytes;
                  _progress(task, transferred());
                },
              ),
          );
          if (result.etag.isEmpty) throw StateError('服务端未返回分片 ETag。');
          task._parts[number] = UploadedPart(number, result.etag)
            ..size = length;
        } catch (error, stack) {
          partFailure ??= error;
          partStack ??= stack;
        } finally {
          task._inFlight.remove(number);
          _progress(task, transferred());
        }
      }
    }

    await Future.wait(List.generate(math.min(3, count), (_) => worker()));
    token.throwIfCancelled();
    if (partFailure != null) {
      Error.throwWithStackTrace(partFailure!, partStack!);
    }
    if (!_sameFile(stat, await file.stat())) {
      await _abortParts(task);
      throw StateError('上传期间源文件发生变化，分片已清理。');
    }
    token.throwIfCancelled();
    task.state = TransferState.committing;
    _notify();
    try {
      await client.completeMultipartUpload(
        CompleteMultipartUploadInput(bucket, key, task._uploadId!)
          ..parts.addAll(task._parts.values)
          ..ifNoneMatch = task._confirmedETag == null ? '*' : ''
          ..ifMatch = task._confirmedETag ?? ''
          ..options = const TosRequestOptions(
            timeout: Duration(minutes: 5),
            retry: false,
          ),
      );
    } on TosServerException catch (error) {
      if (error.statusCode < 500) rethrow;
      throw _CommitUnknown(error);
    } on TosClientException catch (error) {
      throw _CommitUnknown(error);
    }
    task._uploadId = null;
    task._parts.clear();
  }

  Future<void> _abortParts(TransferTask task) async {
    final uploadId = task._uploadId;
    if (uploadId == null) return;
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
    task._uploadId = null;
    task._parts.clear();
  }

  Future<void> _download(TransferTask task) async {
    final directory = Directory(task.localPath);
    final temporary = await directory.createTemp('.taketos-');
    try {
      final output = await task.client.getObject(
        GetObjectInput(task.target.bucket, task.key)
          ..options = TosRequestOptions(
            cancellation: task.cancellation,
            timeout: const Duration(minutes: 2),
            readIdleTimeout: const Duration(minutes: 1),
          ),
      );
      task.total = output.contentLength >= 0
          ? output.contentLength
          : task.total;
      final file = File(p.join(temporary.path, 'download.part'));
      final sink = await file.open(mode: FileMode.write);
      var received = 0;
      try {
        await for (final chunk in output.content!) {
          task.cancellation.throwIfCancelled();
          await sink.writeFrom(chunk);
          received += chunk.length;
          _progress(task, received);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      task.cancellation.throwIfCancelled();
      if (task.total != null && received != task.total) {
        throw StateError('下载字节数与对象大小不一致。');
      }
      final basename = safeDownloadName(task.key.split('/').last);
      task.savedPath = _installDownload(file.path, directory.path, basename);
    } finally {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException {
        // The download result is definitive even if temporary cleanup fails.
      }
    }
  }

  bool _sameFile(FileStat a, FileStat b) =>
      a.type == b.type &&
      a.size == b.size &&
      a.modified == b.modified &&
      a.changed == b.changed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final task in tasks.where((task) => task.canCancel)) {
      task.cancellation.cancel();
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

String _installDownload(String temporary, String directory, String basename) {
  final stem = p.basenameWithoutExtension(basename);
  final extension = p.extension(basename);
  for (var suffix = 0; suffix < 10000; suffix++) {
    final name = suffix == 0 ? basename : '$stem ($suffix)$extension';
    final target = p.join(directory, name);
    if (_moveWithoutReplacing(temporary, target)) return target;
  }
  throw FileSystemException('没有可用的本地文件名', directory);
}

bool _moveWithoutReplacing(String source, String target) {
  if (!Platform.isWindows) {
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return false;
    }
    File(source).renameSync(target);
    return true;
  }
  return _WindowsMove.instance.move(source, target);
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
