part of 'transfers.dart';

extension FolderUpload on TransferQueue {
  Future<({int added, int skipped})> addUploadPaths(
    BucketTarget target,
    String prefix,
    Iterable<String> paths,
    TosClient client,
  ) async {
    final entries = <TransferEntry>[];
    final seen = <String>{};
    var skipped = 0;
    for (final input in paths) {
      final path = p.normalize(p.absolute(input));
      final name = p.basename(path);
      final key = '$prefix$name';
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (name.isEmpty ||
          !target.includes(
            type == FileSystemEntityType.directory ? '$key/' : key,
          ) ||
          (type != FileSystemEntityType.file &&
              type != FileSystemEntityType.directory)) {
        skipped++;
        continue;
      }
      if (!seen.add(p.canonicalize(path))) continue;
      entries.add(
        type == FileSystemEntityType.directory
            ? FolderTransfer._(
                target,
                '$key/',
                await Directory(path).resolveSymbolicLinks(),
                client,
                uploading: true,
              )
            : TransferTask.upload(target, key, path, client),
      );
    }
    _addEntries(entries);
    return (added: entries.length, skipped: skipped);
  }

  Future<void> enqueueScheduledUpload(
    BucketTarget target,
    String prefix,
    String localPath,
    TosClient client, {
    required String id,
  }) async {
    final store = history;
    if (_disposed || store == null) throw StateError('传输队列不可用。');
    final name = p.basename(localPath);
    final key = '$prefix$name';
    final type = await FileSystemEntity.type(localPath, followLinks: false);
    final directory = type == FileSystemEntityType.directory;
    if (name.isEmpty ||
        !target.includes(directory ? '$key/' : key) ||
        (!directory && type != FileSystemEntityType.file)) {
      throw StateError('源文件或目录已不可用，或目标超出授权路径。');
    }
    await _checkUploadPath(localPath, directory: directory);
    final entry = directory
        ? FolderTransfer._(
            target,
            '$key/',
            localPath,
            client,
            uploading: true,
            scheduled: true,
            id: id,
          )
        : TransferTask.upload(
            target,
            key,
            localPath,
            client,
            scheduled: true,
            id: id,
          );
    if (_disposed) throw StateError('传输队列已关闭。');
    await store.persistScheduledTransfer(_snapshot(entry));
    _addEntries([entry]);
  }

  Future<bool> _scheduledTargetExists(
    TransferTask task,
    TransferSettings settings,
  ) async {
    try {
      await task.client.headObject(
        HeadObjectInput(task.target.bucket, task.key)
          ..options = TosRequestOptions(
            cancellation: task.cancellation,
            timeout: settings.timeout,
            maxRetries: settings[TransferOption.retries],
          ),
      );
      return true;
    } on TosServerException catch (error) {
      if (error.statusCode == 404 ||
          (error.statusCode == 403 && !_needsNewCredentials(error))) {
        return false;
      }
      rethrow;
    }
  }

  Future<void> _prepareUploadFolder(FolderTransfer folder) async {
    final token = folder._cancellation;
    folder._phase = TransferState.scanning;
    folder._discovered = 0;
    _remember(folder);
    _notify();
    try {
      final files = <TransferTask>[];
      final directories = [(path: folder.localPath, prefix: folder.prefix)];
      final watch = Stopwatch()..start();
      var skippedLinks = 0;
      while (directories.isNotEmpty) {
        token.throwIfCancelled();
        final directory = directories.removeLast();
        await _checkUploadPath(directory.path, directory: true);
        var empty = true;
        await for (final entry in Directory(
          directory.path,
        ).list(followLinks: false)) {
          token.throwIfCancelled();
          final key = '${directory.prefix}${p.basename(entry.path)}';
          if (entry is Directory) {
            directories.add((path: entry.path, prefix: '$key/'));
            empty = false;
          } else if (entry is File) {
            files.add(
              TransferTask.upload(
                folder.target,
                key,
                entry.path,
                folder._client,
                scheduled: folder.scheduled,
              )..total = await entry.length(),
            );
            folder._discovered++;
            empty = false;
            if (watch.elapsedMilliseconds >= 150) {
              watch.reset();
              _notify();
            }
          } else if (entry is Link) {
            skippedLinks++;
          }
        }
        if (empty) {
          files.add(
            TransferTask.upload(
              folder.target,
              directory.prefix,
              directory.path,
              folder._client,
              scheduled: folder.scheduled,
            )..total = 0,
          );
        }
      }
      token.throwIfCancelled();
      files.sort((left, right) => left.key.compareTo(right.key));
      folder.savedPath = folder.localPath;
      folder._detail = skippedLinks == 0 ? null : '已跳过 $skippedLinks 个链接。';
      folder._discovered = files.length;
      folder._attach(files);
      folder._phase = TransferState.preparing;
      history?.record(files.map(_snapshot));
      await _persistTransfer(folder);
      token.throwIfCancelled();
      folder._phase = null;
      _queuedUploads.addAll(folder.files);
      _pump();
    } catch (error) {
      folder._phase = token.isCancelled
          ? (folder._pauseRequested
                ? TransferState.paused
                : TransferState.cancelled)
          : TransferState.failed;
      if (!token.isCancelled) folder._detail = describeError(error);
    } finally {
      _scanningFolder = null;
      _remember(folder);
      _notify();
      _scanNext();
    }
  }

  Future<void> _uploadDirectoryMarker(
    TransferTask task,
    TransferSettings settings,
  ) async {
    task.total = 0;
    task.cancellation.throwIfCancelled();
    try {
      await task.client.putObject(
        PutObjectInput(task.target.bucket, task.key)
          ..contentLength = 0
          ..ifNoneMatch = '*'
          ..options = TosRequestOptions(
            timeout: settings.timeout,
            cancellation: task.cancellation,
            maxRetries: settings[TransferOption.retries],
          ),
      );
    } on TosServerException catch (error) {
      if (task.scheduled ||
          (error.statusCode != 412 && error.code != 'ObjectAlreadyExists')) {
        rethrow;
      }
    }
  }

  Future<void> _cancelFolderUploads(FolderTransfer folder) async {
    final abort = <TransferTask>[];
    for (final file in folder.files) {
      if (!file.canCancel) continue;
      file._pauseRequested = false;
      file.cancellation.cancel();
      if (_running.contains(file)) {
        file.state = TransferState.cancelling;
      } else if (file._uploadId != null) {
        file.state = TransferState.cancelling;
        abort.add(file);
      } else {
        file.state = TransferState.cancelled;
        file.detail = null;
      }
      history?.record([_snapshot(file)]);
    }
    _notify();
    for (final file in abort) {
      await _finishCancel(file);
    }
  }
}

Future<void> _checkUploadPath(String path, {required bool directory}) async {
  final expected = directory
      ? FileSystemEntityType.directory
      : FileSystemEntityType.file;
  if (await FileSystemEntity.type(path, followLinks: false) != expected) {
    throw const _UploadSourceChanged();
  }
  final entity = directory ? Directory(path) : File(path);
  if (!p.equals(await entity.resolveSymbolicLinks(), path)) {
    throw const _UploadSourceChanged();
  }
}
