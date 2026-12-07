part of 'browser.dart';

class ObjectCopyItem {
  const ObjectCopyItem._(this.label, this._key, this._object);

  final String label;
  final String _key;
  final ObjectRow? _object;
}

bool isCopyIntoSelectedFolder(
  FavoritePath source,
  List<ObjectRow> rows,
  FavoritePath destination,
) =>
    source.target.bucket == destination.target.bucket &&
    rows.any((row) => row.isFolder && destination.prefix.startsWith(row.key));

extension BrowserFolderCopy on BrowserController {
  Future<List<ObjectCopyItem>> planFolderCopy(
    FavoritePath source,
    List<ObjectRow> rows,
    FavoritePath destination, {
    required TosCancellation cancellation,
    void Function(int)? onDiscovered,
  }) async {
    final target = source.target;
    final receiver = destination.target;
    if (!_canOperateBetween(target, receiver, ObjectOperation.copy) ||
        !target.includes(source.prefix) ||
        !receiver.includes(destination.prefix) ||
        (destination.prefix.isNotEmpty && !destination.prefix.endsWith('/'))) {
      throw const FormatException('请选择授权范围内的目标目录。');
    }
    if (isCopyIntoSelectedFolder(source, rows, destination) ||
        (target.bucket == receiver.bucket &&
            source.prefix == destination.prefix)) {
      throw const FormatException('请选择源目录及其子目录以外的位置。');
    }

    final folders = <String>{};
    for (final row in rows) {
      if (!row.key.startsWith(source.prefix) ||
          row.key == source.prefix ||
          row.isFolder != row.key.endsWith('/')) {
        throw const FormatException('选中的对象已不在当前目录。');
      }
      if (row.isFolder) folders.add(row.key);
    }

    final plan = <String, ObjectCopyItem>{};
    void add(String key, [ObjectRow? object]) {
      final label = key.substring(source.prefix.length);
      final keyAtDestination = '${destination.prefix}$label';
      if (target.bucket == receiver.bucket &&
          (folders.contains(keyAtDestination) ||
              _hasSelectedAncestor(keyAtDestination, folders))) {
        throw const FormatException('目标路径与选中的源目录重叠。');
      }
      final item = ObjectCopyItem._(label, keyAtDestination, object);
      if (object != null) {
        plan[key] = item;
      } else {
        plan.putIfAbsent(key, () => item);
      }
    }

    final pending = <String>[];
    final visited = <String>{};
    for (final row in rows) {
      if (_hasSelectedAncestor(row.key, folders)) continue;
      if (row.isFolder) {
        if (visited.add(row.key)) pending.add(row.key);
      } else {
        add(row.key, row);
      }
    }

    final client = clientFor(target);
    final settings = transferSettings;
    final options = TosRequestOptions(
      cancellation: cancellation,
      timeout: settings.timeout,
      maxRetries: settings[TransferOption.retries],
    );
    for (var index = 0; index < pending.length; index++) {
      final prefix = pending[index];
      add(prefix);
      final tokens = <String>{};
      var cursor = '';
      do {
        cancellation.throwIfCancelled();
        final page = await client.listObjectsType2(
          ListObjectsType2Input(target.bucket, prefix, 1000)
            ..delimiter = '/'
            ..listOnlyOnce = true
            ..encodingType = 'url'
            ..continuationToken = cursor
            ..options = options,
        );
        cancellation.throwIfCancelled();
        void visitDirectory(String key) {
          if (key != prefix &&
              key.startsWith(prefix) &&
              key.endsWith('/') &&
              visited.add(key)) {
            pending.add(key);
          }
        }

        for (final child in page.commonPrefixes) {
          visitDirectory(decodeListedTosKey(child.prefix, page.encodingType));
        }
        for (final entry in page.contents) {
          final key = decodeListedTosKey(entry.key, page.encodingType);
          if (!key.startsWith(prefix)) continue;
          if (key.endsWith('/')) {
            visitDirectory(key);
            if (entry.size == 0 && entry.etag.isEmpty) continue;
          }
          add(key, ObjectRow(key, size: entry.size, etag: entry.etag));
        }
        onDiscovered?.call(plan.length);
        if (!page.isTruncated) break;
        cursor = page.nextContinuationToken;
        if (cursor.isEmpty || !tokens.add(cursor)) {
          throw StateError('TOS 返回了无效的目录分页标记。');
        }
      } while (true);
    }
    cancellation.throwIfCancelled();
    return plan.values.toList(growable: false);
  }

  Future<ObjectOperationResult> copyPlannedObject(
    BucketTarget source,
    BucketTarget destination,
    ObjectCopyItem item, {
    bool Function()? shouldStopCopy,
    void Function(ObjectCopyProgress)? onCopyProgress,
  }) async {
    if (shouldStopCopy?.call() ?? false) return _copyStopped;
    if (!_canOperateBetween(source, destination, ObjectOperation.copy) ||
        !destination.includes(item._key) ||
        (item._object != null && !source.includes(item._object.key))) {
      return (status: ObjectOperationStatus.failed, detail: '目标位置超出当前连接的授权范围。');
    }
    if (item._object case final object?) {
      return _operateAt(
        ObjectOperation.copy,
        source,
        object,
        destination,
        item._key,
        shouldStopCopy: shouldStopCopy,
        onCopyProgress: onCopyProgress,
      );
    }

    var started = false;
    try {
      final client = clientFor(destination);
      started = true;
      await client.putObject(
        PutObjectInput(destination.bucket, item._key)
          ..contentLength = 0
          ..ifNoneMatch = '*'
          ..options = TosRequestOptions(
            retry: false,
            timeout: transferSettings.timeout,
          ),
      );
      return (status: ObjectOperationStatus.complete, detail: null);
    } on TosServerException catch (error) {
      if (_copyPreconditionFailed(error)) {
        return (status: ObjectOperationStatus.skipped, detail: '目标目录已存在。');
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
}

bool _hasSelectedAncestor(String key, Set<String> folders) {
  var end = key.indexOf('/');
  while (end >= 0 && end < key.length - 1) {
    if (folders.contains(key.substring(0, end + 1))) return true;
    end = key.indexOf('/', end + 1);
  }
  return false;
}
