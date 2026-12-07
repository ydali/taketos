part of 'browser.dart';

const _copyStopped = (status: ObjectOperationStatus.cancelled, detail: null);
const _copyNameConflict = (
  status: ObjectOperationStatus.skipped,
  detail: '目标已有同名文件。',
);

extension on BrowserController {
  Future<ObjectOperationResult> _copyMultipart({
    required BucketTarget source,
    required String sourceKey,
    required HeadObjectOutput head,
    required BucketTarget destination,
    required String destinationKey,
    required TosClient client,
    required bool Function()? shouldStop,
    required void Function(ObjectCopyProgress)? onProgress,
  }) async {
    bool stopped() => shouldStop?.call() ?? false;

    final settings = transferSettings;
    final options = TosRequestOptions(retry: false, timeout: settings.timeout);
    final bucket = destination.bucket;
    final total = head.contentLength;
    onProgress?.call((copied: 0, total: total, committing: false));
    if (stopped()) return _copyStopped;
    if (head.deleteMarker || head.objectType.toLowerCase() == 'symlink') {
      return (status: ObjectOperationStatus.failed, detail: '请选择可分片复制的源文件。');
    }

    try {
      await client.headObject(
        HeadObjectInput(bucket, destinationKey)..options = options,
      );
      return _copyNameConflict;
    } on TosServerException catch (error) {
      // The commit condition also protects destinations where HEAD is forbidden.
      if (error.statusCode != 404 && error.statusCode != 403) rethrow;
    }
    if (stopped()) return _copyStopped;

    var tagHeader = '';
    String? note;
    if (head.header['x-tos-tagging-count'] != '0') {
      try {
        final tags = await clientFor(source).getObjectTagging(
          GetObjectTaggingInput(source.bucket, sourceKey, head.versionId)
            ..options = options,
        );
        tagHeader = tags.tags.entries
            .map(
              (tag) =>
                  '${Uri.encodeComponent(tag.key)}=${Uri.encodeComponent(tag.value)}',
            )
            .join('&');
      } on TosServerException catch (error) {
        if (error.statusCode != 403) rethrow;
        note = '当前凭证无法读取源对象标签，副本可能缺少对象标签。';
      }
    }
    if (stopped()) return _copyStopped;

    final String id;
    try {
      final created = await client.createMultipartUpload(
        CreateMultipartUploadInput(bucket, destinationKey)
          ..cacheControl = head.cacheControl
          ..contentDisposition = head.contentDisposition
          ..contentEncoding = head.contentEncoding
          ..contentLanguage = head.contentLanguage
          ..contentType = head.contentType
          ..expires = head.expires
          ..websiteRedirectLocation = head.websiteRedirectLocation
          ..meta.addAll(head.meta)
          ..tagging = tagHeader
          ..options = options,
      );
      id = created.uploadId;
    } on TosServerException catch (error) {
      if (_copyPreconditionFailed(error)) return _copyNameConflict;
      rethrow;
    }
    if (id.isEmpty) {
      return (
        status: ObjectOperationStatus.failed,
        detail: 'TOS 未返回分片复制会话 ID。',
      );
    }

    var committing = false;
    ObjectOperationResult result;
    try {
      final partSize = partSizeFor(
        total,
        preferredMiB: settings[TransferOption.partSize],
      );
      final count = (total + partSize - 1) ~/ partSize;
      final partOptions = TosRequestOptions(
        timeout: settings.timeout,
        maxRetries: settings[TransferOption.retries],
      );
      final parts = <UploadedPart>[];
      var next = 0;
      var copied = 0;
      Object? failure;
      Future<void> copyParts() async {
        while (failure == null && !stopped() && next < count) {
          final index = next++;
          final start = index * partSize;
          final end = math.min(start + partSize, total) - 1;
          try {
            final part = await client.uploadPartCopy(
              UploadPartCopyInput(
                  bucket,
                  destinationKey,
                  id,
                  index + 1,
                  source.bucket,
                  sourceKey,
                  head.versionId,
                )
                ..copySourceIfMatch = head.etag
                ..copySourceRangeStart = start
                ..copySourceRangeEnd = end
                ..options = partOptions,
            );
            if (part.etag.isEmpty) throw StateError('TOS 未返回复制分片的 ETag。');
            parts.add(UploadedPart(index + 1, part.etag));
            copied += end - start + 1;
            onProgress?.call((copied: copied, total: total, committing: false));
          } catch (error) {
            failure ??= error;
          }
        }
      }

      await Future.wait(
        List.generate(
          math.min(count, settings[TransferOption.uploadParts]),
          (_) => copyParts(),
        ),
      );
      if (failure case final error?) throw error;
      if (stopped()) {
        result = _copyStopped;
      } else {
        if (parts.length != count || copied != total) {
          throw StateError('复制分片不完整。');
        }
        committing = true;
        onProgress?.call((copied: total, total: total, committing: true));
        final completed = await client.completeMultipartUpload(
          CompleteMultipartUploadInput(bucket, destinationKey, id)
            ..parts.addAll(parts)
            ..ifNoneMatch = '*'
            ..options = options,
        );
        if (completed.etag.isEmpty) throw StateError('TOS 未返回合并后对象的 ETag。');
        return (status: ObjectOperationStatus.complete, detail: note);
      }
    } catch (error) {
      if (committing && _unconfirmedCopyCommit(error)) {
        return (
          status: ObjectOperationStatus.unknown,
          detail: '合并结果待确认，请刷新目标目录。上传 ID $id\n${describeError(error)}',
        );
      }
      if (error is TosServerException && _copyPreconditionFailed(error)) {
        result = committing ? _copyNameConflict : _sourceChanged;
      } else {
        result = (
          status: ObjectOperationStatus.failed,
          detail: describeError(error),
        );
      }
    }

    try {
      await client.abortMultipartUpload(
        AbortMultipartUploadInput(bucket, destinationKey, id)
          ..options = options,
      );
    } catch (error) {
      if (error is! TosServerException || error.statusCode != 404) {
        return (
          status: ObjectOperationStatus.failed,
          detail: [
            if (result.detail != null) result.detail!,
            '分片清理失败。上传 ID $id',
            describeError(error),
          ].join('\n'),
        );
      }
    }
    return result;
  }
}

bool _unconfirmedCopyCommit(Object error) =>
    error is! TosServerException ||
    error.statusCode >= 500 ||
    error.statusCode == 408 ||
    error.code == 'NoSuchUpload';

bool _copyPreconditionFailed(TosServerException error) =>
    error.statusCode == 412 ||
    error.code == 'ObjectAlreadyExists' ||
    error.code == 'FileAlreadyExists';
