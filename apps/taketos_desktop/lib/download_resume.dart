part of 'transfers.dart';

const _checkpointSize = 8 * _mib;
final _contentRange = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$');
final _safeTaskId = RegExp(r'^[A-Za-z0-9-]+$');

class _DownloadSourceChanged implements Exception {
  const _DownloadSourceChanged();

  @override
  String toString() => '源对象已变化。可确认后从头下载。';
}

extension DownloadRecovery on TransferQueue {
  void _discardDownloadPart(TransferTask task) {
    final file = _downloadPart(task.localPath, task.id);
    if (FileSystemEntity.typeSync(file.path, followLinks: false) ==
        FileSystemEntityType.file) {
      file.deleteSync();
    }
    task._checkpoint = 0;
    task.bytes = 0;
    task._publishPath = null;
    task._publishHash = null;
  }

  Future<void> _persistTransfer(TransferEntry task) async {
    _remember(task);
    if (history case final store?) {
      await store.flush();
      if (store.error case final error?) throw error;
    }
  }

  Future<void> _download(TransferTask task, TransferSettings settings) async {
    final file = _downloadPart(task.localPath, task.id);
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw StateError('下载断点路径已被占用。');
    }
    if (task._publishHash != null && task._publishPath != null) {
      await _recoverPublish(
        task,
        file,
        partExists: type == FileSystemEntityType.file,
      );
      return;
    }
    final currentLength = type == FileSystemEntityType.file
        ? await file.length()
        : 0;
    final total = task.total;
    final hasIdentity =
        task._downloadETag.isNotEmpty || task._downloadVersion.isNotEmpty;
    // The last byte is rechecked if power was lost just before publication.
    final offset =
        hasIdentity &&
            total != null &&
            total > 0 &&
            currentLength >= task._checkpoint
        ? math.min(total - 1, task._checkpoint)
        : 0;
    task._checkpoint = offset;
    task.bytes = offset;
    task._lastBytes = offset;
    task.cancellation.throwIfCancelled();
    final result = await task.client.getObject(
      GetObjectInput(task.target.bucket, task.key, task._downloadVersion)
        ..ifMatch = task._downloadETag
        ..range = offset == 0 ? '' : 'bytes=$offset-'
        ..options = TosRequestOptions(
          cancellation: task.cancellation,
          timeout: settings.timeout,
          readIdleTimeout: settings.timeout,
          maxRetries: settings[TransferOption.retries],
        ),
    );
    final content = result.content;
    if (content == null) throw StateError('TOS 没有返回下载数据。');
    try {
      task.cancellation.throwIfCancelled();
      if ((task._downloadETag.isNotEmpty &&
              _withoutQuotes(result.etag) !=
                  _withoutQuotes(task._downloadETag)) ||
          (task._downloadVersion.isNotEmpty &&
              result.versionId.isNotEmpty &&
              task._downloadVersion != result.versionId)) {
        throw const _DownloadSourceChanged();
      }
      if (offset != 0) {
        final range = _contentRange.firstMatch(result.contentRange);
        if (result.statusCode != 206 || range == null) {
          throw StateError('服务器没有返回有效的续传范围，已保留断点。');
        }
        final start = int.parse(range.group(1)!);
        final end = int.parse(range.group(2)!);
        final length = int.parse(range.group(3)!);
        if (start != offset ||
            start > end ||
            end != length - 1 ||
            (result.contentLength >= 0 &&
                result.contentLength != end - start + 1)) {
          throw StateError('服务器返回的下载范围与本地断点不符。');
        }
        if (length != total) throw const _DownloadSourceChanged();
      } else {
        if (result.statusCode == 206 || result.contentRange.isNotEmpty) {
          throw StateError('完整下载返回了部分内容。');
        }
        task.total = result.contentLength >= 0 ? result.contentLength : total;
        task._downloadETag = result.etag;
        if (result.versionId.isNotEmpty) {
          task._downloadVersion = result.versionId;
        }
      }
    } catch (_) {
      await content.listen((_) {}).cancel();
      rethrow;
    }

    final RandomAccessFile sink;
    try {
      sink = await file.open(
        mode: offset == 0 ? FileMode.write : FileMode.append,
      );
    } catch (_) {
      await content.listen((_) {}).cancel();
      rethrow;
    }
    final clock = Stopwatch()..start();
    var received = offset;
    final canCheckpoint =
        task.total != null &&
        (task._downloadETag.isNotEmpty || task._downloadVersion.isNotEmpty);
    try {
      if (offset != 0) {
        await sink.truncate(offset);
        await sink.setPosition(offset);
      }
      task.state = TransferState.running;
      _notify();
      await for (final chunk in content) {
        task.cancellation.throwIfCancelled();
        if (task.total case final size? when received + chunk.length > size) {
          throw StateError('下载字节数超过对象大小。');
        }
        await sink.writeFrom(chunk);
        received += chunk.length;
        _progress(task, received);
        if (canCheckpoint &&
            (received - task._checkpoint >= _checkpointSize ||
                clock.elapsedMilliseconds >= 2000)) {
          await sink.flush();
          task._checkpoint = received;
          await _persistTransfer(task);
          clock.reset();
        }
      }
    } finally {
      try {
        if (!task.cancellation.isCancelled || task._pauseRequested) {
          await sink.flush();
          if (canCheckpoint && received != task._checkpoint) {
            task._checkpoint = received;
            await _persistTransfer(task);
          }
        }
      } finally {
        await sink.close();
      }
    }
    task.cancellation.throwIfCancelled();
    if (task.total != null && received != task.total) {
      throw StateError('下载字节数与对象大小不一致。');
    }
    task.total = received;
    task._checkpoint = received;
    task._publishHash = await _fileHash(file, task.cancellation);
    await _publishDownload(task, file);
  }

  Future<void> _recoverPublish(
    TransferTask task,
    File part, {
    required bool partExists,
  }) async {
    final finalPath = p.normalize(task._publishPath!);
    if (p.dirname(finalPath) != p.normalize(task.localPath)) {
      throw StateError('保存路径与原任务不一致。');
    }
    final candidate = partExists ? part : File(finalPath);
    if (await FileSystemEntity.type(candidate.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await candidate.length() != task.total ||
        await _fileHash(candidate, task.cancellation) != task._publishHash) {
      throw StateError('上一轮保存的数据已移动或变化。可重新下载此文件。');
    }
    if (partExists) {
      await _publishDownload(task, part);
    } else {
      task.savedPath = finalPath;
      task.bytes = task.total!;
    }
  }

  Future<void> _publishDownload(TransferTask task, File file) async {
    final basename = safeDownloadName(task.key.split('/').last);
    for (final name in _localNames(basename, directory: false)) {
      task.cancellation.throwIfCancelled();
      final path = p.join(task.localPath, name);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        continue;
      }
      task._publishPath = path;
      await _persistTransfer(task);
      task.cancellation.throwIfCancelled();
      if (_moveWithoutReplacing(file.path, path, directory: false)) {
        task.savedPath = path;
        return;
      }
    }
    throw FileSystemException('没有可用的本地文件名', task.localPath);
  }

  Future<void> _finishFolderStage(FolderTransfer folder) async {
    final stage = p.normalize(folder._folderStage!);
    final finalPath = p.normalize(folder.savedPath!);
    if (!_validStage(folder.localPath, stage) ||
        p.dirname(finalPath) != p.normalize(folder.localPath)) {
      throw StateError('保存目录与原任务不一致。');
    }
    if (await Directory(stage).exists()) {
      if (!await _ownsFolder(stage, folder.id) ||
          !_moveWithoutReplacing(stage, finalPath, directory: true)) {
        throw StateError('原保存目录已被占用，移开同名项后可继续。');
      }
    } else if (!await _ownsFolder(finalPath, folder.id)) {
      throw StateError('原下载目录已移动或删除。');
    }

    folder._folderStage = null;
    try {
      await _persistTransfer(folder);
    } catch (_) {
      folder._folderStage = stage;
      rethrow;
    }
    _removeFolderMarker(finalPath, folder.id);
    try {
      Directory(p.dirname(stage)).deleteSync();
    } on FileSystemException {
      // The directory has already been published.
    }
  }

  void _discardFolderStage(FolderTransfer folder) {
    final stage = folder._folderStage;
    if (stage == null) return;
    try {
      _discardStagingDirectory(
        stage,
        folder.localPath,
        folder.savedPath,
        folder.id,
      );
      folder._folderStage = null;
    } on FileSystemException catch (error) {
      folder._detail = describeError(error);
    }
  }

  Future<void> _finishStopped(TransferTask task) async {
    if (task._pauseRequested) {
      task.state = TransferState.paused;
      task.bytes = task.uploading
          ? task._confirmedUploadBytes
          : task._checkpoint;
      task.detail = null;
    } else {
      await _finishCancel(task);
    }
  }

  void pause(TransferEntry entry) {
    switch (entry) {
      case TransferTask():
        if (!entry.canPause) return;
        _queuedDownloads.remove(entry);
        _queuedUploads.remove(entry);
        _pauseFile(entry);
        _remember(entry);
      case FolderTransfer():
        if (!entry.canPause) return;
        entry._pauseRequested = true;
        entry._cancellation.cancel();
        _awaitingScan.remove(entry);
        (entry.uploading ? _queuedUploads : _queuedDownloads).removeWhere(
          (task) => identical(task._folder, entry),
        );
        if (entry._phase != null) {
          entry._phase = identical(_scanningFolder, entry)
              ? TransferState.pausing
              : TransferState.paused;
        }
        for (final task in entry.files) {
          if (!task.canPause) continue;
          _pauseFile(task);
          history?.record([_snapshot(task)]);
        }
        _remember(entry);
    }
    _notify();
  }

  void _pauseFile(TransferTask task) {
    task._pauseRequested = true;
    if (task._uploadId != null) task._reconcileUpload = true;
    task.state = _running.contains(task)
        ? TransferState.pausing
        : TransferState.paused;
    task.cancellation.cancel();
  }

  Future<void> pauseTransfersForExit() async {
    for (final entry in List<TransferEntry>.of(_entries)) {
      pause(entry);
    }
    while (_scanningFolder != null || _running.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    await history?.flush();
  }

  Future<void> resumeTransfer(TransferEntry entry, TosClient client) async {
    switch (entry) {
      case TransferTask():
        if (entry.canResume) retry(entry, client);
      case FolderTransfer():
        if (!entry.canResume) return;
        entry._client = client;
        entry._pauseRequested = false;
        entry._cancellation = TosCancellation();
        if (!entry.uploading || entry.savedPath == null) entry._detail = null;
        if (entry._folderStage != null || entry.savedPath == null) {
          entry._phase = TransferState.queued;
          _remember(entry);
          _awaitingScan.add(entry);
          _scanNext();
        } else {
          if (entry.uploading) {
            final token = entry._cancellation;
            entry._phase = TransferState.preparing;
            _notify();
            try {
              await _persistTransfer(entry);
            } catch (error) {
              if (!token.isCancelled) {
                entry._phase = TransferState.failed;
                entry._detail = describeError(error);
                _remember(entry);
                _notify();
              }
              rethrow;
            }
            if (token.isCancelled) return;
            entry._phase = null;
          } else {
            _removeFolderMarker(entry.savedPath!, entry.id);
          }
          for (final file in entry.files) {
            if (!file.canResume || file._cleanupPending) continue;
            file.client = client;
            file._pauseRequested = false;
            file.cancellation = TosCancellation();
            file.detail = null;
            file.state = TransferState.queued;
            history?.record([_snapshot(file)]);
            _queue(file);
          }
          _remember(entry);
          _pump();
        }
        _notify();
    }
  }

  void restartDownload(TransferTask task, TosClient client) {
    if (!task.canRestart) return;
    _discardDownloadPart(task);
    task._downloadETag = '';
    task._downloadVersion = '';
    task.state = TransferState.failed;
    retry(task, client);
  }

  Future<bool> resumeRecord(
    TransferRecord record,
    TosClient Function(BucketTarget) clientFor, {
    bool restart = false,
  }) async {
    final store = history;
    if (store == null || !_restoringDownloads.add(record.id)) return false;
    try {
      await store.flush();
      final current = await store.find(record.id);
      if (current == null || !current.canResume || current.parentId != null) {
        return false;
      }
      final target = BucketTarget.fromJson(current.target);
      final TosClient client;
      try {
        client = clientFor(target);
      } on StateError {
        if (!current.mustRestartUpload && current.state != 'conflict') {
          store.record([current.withStatus('waitingForLogin', '请连接原存储连接后继续。')]);
        }
        await store.flush();
        rethrow;
      }
      final live = _entries
          .where((entry) => entry.id == current.id)
          .firstOrNull;
      if (current.isUpload && !current.isFolder) {
        final task = live as TransferTask? ?? _restoreUpload(current, client);
        if (task.isActive) return true;
        if (live == null) _entries.add(task);
        if (task.canRestart && restart) {
          await restartUpload(task, client);
        } else if (task.canResume) {
          retry(task, client);
        }
        _notify();
        return true;
      }
      if (live != null) {
        if (live.isActive) return true;
        await resumeTransfer(live, client);
        return true;
      }
      if (current.isFolder) {
        final folder = await _restoreFolder(current, target, client);
        _entries.add(folder);
        _remember(folder);
        await resumeTransfer(folder, client);
      } else {
        final task = _restoreFile(current, client);
        _entries.add(task);
        await resumeTransfer(task, client);
      }
      _notify();
      return true;
    } finally {
      _restoringDownloads.remove(record.id);
    }
  }

  Future<void> discardRecord(
    TransferRecord record, {
    TosClient Function(BucketTarget)? clientFor,
  }) async {
    final store = history;
    if (store == null || !_restoringDownloads.add(record.id)) return;
    try {
      await store.flush();
      final current = await store.find(record.id);
      if (current == null || !current.canResume || current.parentId != null) {
        return;
      }
      final live = _entries
          .where((entry) => entry.id == current.id)
          .firstOrNull;
      if (current.isUploadFolder) {
        if (live?.isActive ?? false) return;
        final files = await store.page(parentId: current.id, limit: -1);
        if (files.length != current.childCount) {
          throw StateError('原目录任务的清单不完整。');
        }
        final target = BucketTarget.fromJson(current.target);
        if (files.any((file) => file.uploadState != null)) {
          if (clientFor == null) throw StateError('请连接原存储连接后放弃。');
          final client = clientFor(target);
          final folder =
              live as FolderTransfer? ??
              await _restoreFolder(current, target, client, manifest: files);
          for (final file in folder.files) {
            file.client = client;
          }
          await cancelFolder(folder);
        } else if (live is FolderTransfer) {
          await cancelFolder(live);
        } else {
          store.record([
            for (final file in files)
              if (file.state != 'complete') file.withStatus('cancelled', null),
            current.withStatus('cancelled', null),
          ]);
        }
      } else if (current.isUpload) {
        if (live?.isActive ?? false) return;
        if (current.uploadState != null) {
          if (clientFor == null) throw StateError('请连接原存储连接后放弃。');
          final client = clientFor(BucketTarget.fromJson(current.target));
          final task = live as TransferTask? ?? _restoreUpload(current, client);
          task.client = client;
          await _abortParts(task);
        }
        if (live is TransferTask) {
          live.state = TransferState.cancelled;
          live.detail = null;
          _remember(live);
          _notify();
        } else {
          store.record([current.withStatus('cancelled', null)]);
        }
      } else if (live != null) {
        if (live.isActive) return;
        switch (live) {
          case TransferTask():
            await cancel(live);
          case FolderTransfer():
            await cancelFolder(live);
        }
      } else {
        final files = current.isFolder
            ? await store.page(parentId: current.id, limit: -1)
            : [current];
        for (final file in files) {
          if (!file.canResume) continue;
          final part = _downloadPart(file.localPath, file.id);
          if (await FileSystemEntity.type(part.path, followLinks: false) ==
              FileSystemEntityType.file) {
            await part.delete();
          }
        }
        if (current.folderStage case final stage?) {
          _discardStagingDirectory(
            stage,
            current.localPath,
            current.savedPath,
            current.id,
          );
        }
        store.record([
          if (current.isFolder)
            for (final file in files)
              if (file.canResume) file.withStatus('cancelled', null),
          current.withStatus('cancelled', null),
        ]);
      }
      await store.flush();
      if (store.error case final failure?) throw failure;
    } finally {
      _restoringDownloads.remove(record.id);
    }
  }

  Future<FolderTransfer> _restoreFolder(
    TransferRecord record,
    BucketTarget target,
    TosClient client, {
    List<TransferRecord>? manifest,
  }) async {
    final files =
        manifest ?? await history!.page(parentId: record.id, limit: -1);
    if (files.length != record.childCount) {
      throw StateError('原目录任务的清单不完整。');
    }
    final folder =
        FolderTransfer._(
            target,
            record.objectKey,
            record.localPath,
            client,
            uploading: record.isUploadFolder,
            scheduled: record.scheduled,
            id: record.id,
            createdAt: record.createdAt,
          )
          ..savedPath = record.savedPath
          .._folderStage = record.folderStage
          .._discovered = record.discovered
          .._detail = record.detail;
    folder._attach([
      for (final child in files)
        if (record.isUploadFolder)
          _restoreUpload(child, client)
        else
          _restoreFile(child, client),
    ]);
    if (folder.savedPath == null || folder._folderStage != null) {
      folder._phase = TransferState.paused;
    }
    return folder;
  }

  TransferTask _restoreFile(TransferRecord record, TosClient client) {
    final state = switch (record.state) {
      'complete' => TransferState.complete,
      'cancelled' => TransferState.cancelled,
      'failed' => TransferState.failed,
      'sourceChanged' => TransferState.sourceChanged,
      'waitingForLogin' => TransferState.waitingForLogin,
      _ => TransferState.paused,
    };
    return TransferTask.download(
        BucketTarget.fromJson(record.target),
        record.objectKey,
        record.localPath,
        client,
        record.total,
        id: record.id,
        createdAt: record.createdAt,
      )
      .._state = state
      .._downloadETag = record.etag
      .._downloadVersion = record.versionId
      .._checkpoint = record.checkpoint
      .._publishPath = record.publishPath
      .._publishHash = record.publishHash
      ..savedPath = record.savedPath
      ..detail = record.detail
      ..bytes = state == TransferState.complete
          ? record.bytes
          : record.checkpoint;
  }
}

String _withoutQuotes(String value) {
  return value.startsWith('"') && value.endsWith('"') && value.length > 1
      ? value.substring(1, value.length - 1)
      : value;
}

Future<String> _fileHash(File file, TosCancellation cancellation) async {
  final digest = await sha256
      .bind(
        file.openRead().map((bytes) {
          cancellation.throwIfCancelled();
          return bytes;
        }),
      )
      .first;
  cancellation.throwIfCancelled();
  return digest.toString();
}

File _folderMarker(String path, String id) {
  if (!_safeTaskId.hasMatch(id)) throw StateError('无效的传输任务编号。');
  return File(p.join(path, '.taketos-owner-$id'));
}

bool _validStage(String destination, String stage) {
  final wrapper = p.dirname(stage);
  return p.basename(stage) == 'folder' &&
      p.basename(wrapper).startsWith('.taketos-') &&
      p.dirname(wrapper) == p.normalize(destination);
}

Future<bool> _ownsFolder(String path, String id) async {
  final marker = _folderMarker(path, id);
  return await FileSystemEntity.type(marker.path, followLinks: false) ==
          FileSystemEntityType.file &&
      await marker.readAsString() == id;
}

void _removeFolderMarker(String path, String id) {
  final marker = _folderMarker(path, id);
  try {
    if (FileSystemEntity.typeSync(marker.path, followLinks: false) ==
            FileSystemEntityType.file &&
        marker.readAsStringSync() == id) {
      marker.deleteSync();
    }
  } on FileSystemException {
    // The marker does not affect subsequent transfers.
  }
}

bool _needsNewCredentials(TosServerException error) =>
    const {'0002-00000019', '0002-00000021'}.contains(error.ec) ||
    const {
      'ExpiredToken',
      'InvalidAccessKeyId',
      'InvalidSecurityToken',
    }.contains(error.code);

File _downloadPart(String directory, String id) {
  if (!_safeTaskId.hasMatch(id)) throw StateError('无效的传输任务编号。');
  return File(p.join(directory, '.taketos-download-$id.part'));
}

void _discardStagingDirectory(
  String stage,
  String destination,
  String? savedPath,
  String id,
) {
  stage = p.normalize(stage);
  if (!_validStage(destination, stage)) throw StateError('保存目录与原任务不一致。');
  final marker = _folderMarker(stage, id);
  if (FileSystemEntity.typeSync(marker.path, followLinks: false) ==
          FileSystemEntityType.file &&
      marker.readAsStringSync() == id) {
    Directory(p.dirname(stage)).deleteSync(recursive: true);
  }
  if (savedPath != null &&
      p.dirname(p.normalize(savedPath)) == p.normalize(destination)) {
    _removeFolderMarker(savedPath, id);
  }
}
