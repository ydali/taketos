part of 'transfers.dart';

const _uploadMetadataKey = 'taketos-transfer-id';

class _UploadSourceChanged implements Exception {
  const _UploadSourceChanged();

  @override
  String toString() => '本地源文件已变化或已移走。可确认后重新上传。';
}

class _UploadExpired implements Exception {
  const _UploadExpired();

  @override
  String toString() => 'TOS 上的分片上传会话已失效。可确认后重新上传。';
}

extension on TransferTask {
  int get _confirmedUploadBytes =>
      _parts.values.fold(0, (sum, part) => sum + part.size);

  String get _uploadMarker => '$id:$_uploadHash';

  String? get _uploadCheckpoint => _uploadId == null
      ? null
      : jsonEncode({
          'id': _uploadId,
          'partSize': _partSize,
          'hash': _uploadHash,
          'commit': _uploadCommitPending,
          'cleanup': _cleanupPending,
          'overwriteETag': _confirmedETag,
        });

  void _clearUploadSession() {
    _uploadId = null;
    _partSize = null;
    _uploadHash = null;
    _uploadCommitPending = false;
    _reconcileUpload = false;
    _parts.clear();
  }
}

extension UploadRecovery on TransferQueue {
  Future<bool> _checkUploadedObject(
    TransferTask task,
    TransferSettings settings,
  ) async {
    try {
      final result = await task.client.headObject(
        HeadObjectInput(task.target.bucket, task.key)
          ..options = TosRequestOptions(
            cancellation: task.cancellation,
            timeout: settings.timeout,
            maxRetries: settings[TransferOption.retries],
          ),
      );
      return result.contentLength == task.total &&
          result.meta[_uploadMetadataKey] == task._uploadMarker;
    } on TosServerException catch (error) {
      if (_needsNewCredentials(error)) rethrow;
      if (error.statusCode == 403 || error.statusCode == 404) return false;
      throw _CommitUnknown(error);
    } on TosClientException catch (error) {
      throw _CommitUnknown(error);
    }
  }

  Future<void> _reconcileUploadParts(
    TransferTask task,
    TransferSettings settings,
    int count,
  ) async {
    final parts = <int, UploadedPart>{};
    var marker = 0;
    final size = task._partSize!;
    final uploadId = task._uploadId!;
    do {
      final ListPartsOutput page;
      try {
        page = await task.client.listParts(
          ListPartsInput(task.target.bucket, task.key, uploadId, 1000)
            ..partNumberMarker = marker
            ..options = TosRequestOptions(
              cancellation: task.cancellation,
              timeout: settings.timeout,
              maxRetries: settings[TransferOption.retries],
            ),
        );
      } on TosServerException catch (error) {
        if (error.code != 'NoSuchUpload' && error.statusCode != 404) rethrow;
        if (task._uploadCommitPending) throw _CommitUnknown(error);
        task._clearUploadSession();
        task.bytes = 0;
        throw const _UploadExpired();
      }
      if (page.uploadId.isNotEmpty && page.uploadId != uploadId) {
        throw StateError('TOS 返回了不同的上传会话。');
      }
      for (final part in page.parts) {
        final number = part.partNumber;
        if (number < 1 || number > count || part.etag.isEmpty) continue;
        final expectedSize = math.min(size, task.total! - (number - 1) * size);
        if (part.size != expectedSize) continue;
        final local = task._parts[number];
        if (local != null && local.etag != part.etag) continue;
        parts[number] = part;
      }
      if (!page.isTruncated) break;
      if (page.nextPartNumberMarker <= marker ||
          page.nextPartNumberMarker >= count) {
        throw StateError('TOS 返回了无效的分片分页位置。');
      }
      marker = page.nextPartNumberMarker;
    } while (true);
    task._parts
      ..clear()
      ..addAll(parts);
    task._reconcileUpload = false;
  }

  TransferTask _restoreUpload(TransferRecord record, TosClient client) {
    final saved = record.uploadState;
    return TransferTask.upload(
        BucketTarget.fromJson(record.target),
        record.objectKey,
        record.localPath,
        client,
        id: record.id,
        scheduled: record.scheduled,
        createdAt: record.createdAt,
      )
      ..state = switch (record.state) {
        'complete' => TransferState.complete,
        'skipped' => TransferState.skipped,
        'cancelled' => TransferState.cancelled,
        'failed' => TransferState.failed,
        'waitingForLogin' => TransferState.waitingForLogin,
        'unknown' => TransferState.unknown,
        'sourceChanged' => TransferState.sourceChanged,
        'uploadExpired' => TransferState.uploadExpired,
        'conflict' => TransferState.conflict,
        _ => TransferState.paused,
      }
      ..total = record.total
      ..bytes = record.bytes
      ..detail = record.detail
      .._uploadId = saved?['id'] as String?
      .._partSize = saved?['partSize'] as int?
      .._uploadHash = saved?['hash'] as String?
      .._uploadCommitPending = saved?['commit'] == true
      .._cleanupPending = saved?['cleanup'] == true
      .._confirmedETag = saved?['overwriteETag'] as String?
      .._reconcileUpload = saved != null;
  }

  Future<void> restartUpload(TransferTask task, TosClient client) async {
    if (!task.uploading || !task.canRestart) return;
    final previous = task.state;
    task.client = client;
    task.state = TransferState.cancelling;
    _notify();
    try {
      await _abortParts(task);
      task._confirmedETag = null;
      task.state = TransferState.paused;
      retry(task, client);
    } catch (error) {
      task.state = previous;
      task.detail = describeError(error);
      _remember(task);
      _notify();
      rethrow;
    }
  }
}

class _UploadDigest implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

Future<({String hash, List<String> parts})> _fingerprintUpload(
  File file,
  int partSize,
  TosCancellation token,
) async {
  final fullDigest = _UploadDigest();
  final full = sha256.startChunkedConversion(fullDigest);
  final partDigest = _UploadDigest();
  var part = md5.startChunkedConversion(partDigest);
  final parts = <String>[];
  var remaining = partSize;
  await for (final chunk in file.openRead()) {
    token.throwIfCancelled();
    full.add(chunk);
    for (var offset = 0; offset < chunk.length;) {
      final length = math.min(remaining, chunk.length - offset);
      part.addSlice(chunk, offset, offset + length, false);
      offset += length;
      remaining -= length;
      if (remaining == 0) {
        part.close();
        parts.add(base64Encode(partDigest.value.bytes));
        part = md5.startChunkedConversion(partDigest);
        remaining = partSize;
      }
    }
  }
  token.throwIfCancelled();
  part.close();
  if (remaining != partSize) parts.add(base64Encode(partDigest.value.bytes));
  full.close();
  return (hash: fullDigest.value.toString(), parts: parts);
}
