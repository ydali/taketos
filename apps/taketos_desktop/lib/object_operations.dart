part of 'browser.dart';

enum ObjectOperation {
  copy('复制到', '复制'),
  move('移动到', '移动'),
  rename('重命名', '重命名');

  const ObjectOperation(this.title, this.verb);
  final String title;
  final String verb;
}

enum ObjectOperationStatus {
  complete('已完成'),
  skipped('已跳过'),
  cancelled('已取消'),
  failed('失败'),
  unknown('待确认');

  const ObjectOperationStatus(this.label);
  final String label;
}

typedef ObjectOperationResult = ({
  ObjectOperationStatus status,
  String? detail,
});

typedef ObjectCopyProgress = ({int copied, int total, bool committing});

const _multipartCopyThreshold = 5 * 1024 * 1024 * 1024;

extension BrowserObjectOperations on BrowserController {
  List<FavoritePath> objectLocations(
    BucketTarget source,
    ObjectOperation operation,
  ) {
    final profile = connectionFor(source.connectionId);
    final candidates = [
      for (final tab in tabs) FavoritePath(tab.target, tab.prefix),
      ...favorites,
      if (profile != null)
        for (final target in targetsFor(profile))
          FavoritePath(target, target.root),
      FavoritePath(source, source.root),
    ];
    final distinct = <String, FavoritePath>{};
    for (final location in candidates) {
      if (_canOperateBetween(source, location.target, operation)) {
        distinct.putIfAbsent(location.address, () => location);
      }
    }
    return distinct.values.toList();
  }

  Future<ObjectOperationResult> operateOnObject(
    ObjectOperation operation,
    BucketTarget source,
    ObjectRow row,
    FavoritePath destination, {
    String? newName,
    bool Function()? shouldStopCopy,
    void Function(ObjectCopyProgress)? onCopyProgress,
  }) async {
    final name = newName ?? row.key.split('/').last;
    final target = destination.target;
    final key = '${destination.prefix}$name';
    if (row.isFolder || !source.includes(row.key) || row.key.endsWith('/')) {
      return (status: ObjectOperationStatus.failed, detail: '请选择授权路径内的文件。');
    }
    if (!_canOperateBetween(source, target, operation) ||
        !target.includes(key) ||
        (destination.prefix.isNotEmpty && !destination.prefix.endsWith('/')) ||
        name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/')) {
      return (status: ObjectOperationStatus.failed, detail: '目标位置或文件名无效。');
    }
    if (source.bucket == target.bucket && row.key == key) {
      return (status: ObjectOperationStatus.skipped, detail: '目标就是源文件。');
    }

    return _operateAt(
      operation,
      source,
      row,
      target,
      key,
      shouldStopCopy: shouldStopCopy,
      onCopyProgress: onCopyProgress,
    );
  }

  Future<ObjectOperationResult> _operateAt(
    ObjectOperation operation,
    BucketTarget source,
    ObjectRow row,
    BucketTarget target,
    String key, {
    bool Function()? shouldStopCopy,
    void Function(ObjectCopyProgress)? onCopyProgress,
  }) async {
    var started = false;
    try {
      final client = clientFor(target);
      final options = TosRequestOptions(
        retry: false,
        timeout: transferSettings.timeout,
      );
      final selectedETag = row.etag ?? '';
      if (operation == ObjectOperation.copy) {
        var etag = selectedETag;
        var size = row.size;
        HeadObjectOutput? head;
        if (etag.isEmpty ||
            size == null ||
            size < 0 ||
            size >= _multipartCopyThreshold) {
          head = await clientFor(source).headObject(
            HeadObjectInput(source.bucket, row.key)..options = options,
          );
          if ((size != null && size >= 0 && size != head.contentLength) ||
              (selectedETag.isNotEmpty &&
                  !_sameObjectETag(selectedETag, head.etag))) {
            return _sourceChanged;
          }
          etag = head.etag;
          size = head.contentLength;
        }
        if (size < 0 || size > maxObjectBytes) {
          return (
            status: ObjectOperationStatus.failed,
            detail: '源文件大小无效，或已超过 TOS 单对象上限。',
          );
        }
        if (etag.isEmpty) {
          return (
            status: ObjectOperationStatus.failed,
            detail: 'TOS 未返回源文件的 ETag。',
          );
        }
        if (size >= _multipartCopyThreshold) {
          return await _copyMultipart(
            source: source,
            sourceKey: row.key,
            head: head!,
            destination: target,
            destinationKey: key,
            client: client,
            shouldStop: shouldStopCopy,
            onProgress: onCopyProgress,
          );
        }
        started = true;
        await client.copyObject(
          CopyObjectInput(target.bucket, key, source.bucket, row.key)
            ..copySourceIfMatch = etag
            ..ifNoneMatch = '*'
            ..options = options,
        );
      } else {
        if (selectedETag.isNotEmpty) {
          final head = await clientFor(source).headObject(
            HeadObjectInput(source.bucket, row.key)..options = options,
          );
          if (!_sameObjectETag(selectedETag, head.etag)) return _sourceChanged;
        }
        started = true;
        await client.renameObject(
          RenameObjectInput(source.bucket, row.key, key)..options = options,
        );
      }
      return (status: ObjectOperationStatus.complete, detail: null);
    } on TosServerException catch (error) {
      if (started &&
          (error.statusCode == 412 ||
              error.code == 'ObjectAlreadyExists' ||
              error.code == 'FileAlreadyExists')) {
        return (
          status: ObjectOperationStatus.skipped,
          detail: '目标已有同名文件，或源文件已变化。\n${describeError(error)}',
        );
      }
      if (operation != ObjectOperation.copy && error.ec == '0017-00000604') {
        return (
          status: ObjectOperationStatus.failed,
          detail: '此桶需要开启 RenameObject 才能移动或重命名。',
        );
      }
      return (
        status: started && error.statusCode >= 500
            ? ObjectOperationStatus.unknown
            : ObjectOperationStatus.failed,
        detail: describeError(error),
      );
    } catch (error) {
      return (
        status: started
            ? ObjectOperationStatus.unknown
            : ObjectOperationStatus.failed,
        detail: describeError(error),
      );
    }
  }

  Future<void> refreshAfterObjectOperation(
    BucketTarget source,
    String sourcePrefix,
    FavoritePath destination,
    ObjectOperation operation,
  ) async {
    if (_disposed) return;
    final affected = [
      for (final tab in tabs)
        if (destination.matches(tab) ||
            (operation != ObjectOperation.copy &&
                FavoritePath(source, sourcePrefix).matches(tab)))
          tab,
    ];
    await Future.wait(affected.map(refresh));
  }
}

const ObjectOperationResult _sourceChanged = (
  status: ObjectOperationStatus.skipped,
  detail: '源文件已变化，请刷新列表后重新选择。',
);

bool _sameObjectETag(String selected, String actual) =>
    selected.replaceAll('"', '') == actual.replaceAll('"', '');

bool _canOperateBetween(
  BucketTarget source,
  BucketTarget target,
  ObjectOperation operation,
) =>
    source.connectionId == target.connectionId &&
    source.region == target.region &&
    source.endpoint == target.endpoint &&
    (operation == ObjectOperation.copy || source.bucket == target.bucket);
