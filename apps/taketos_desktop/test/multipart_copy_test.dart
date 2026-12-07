import 'package:flutter_test/flutter_test.dart';
import 'package:taketos_desktop/browser.dart';
import 'package:taketos_desktop/local_store.dart';
import 'package:taketos_desktop/models.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

const _gib = 1024 * 1024 * 1024;
const _bytes = 5 * _gib + 37;
const _url = 'https://tos-cn-shanghai.volces.com';
const _source = BucketTarget('ak', 'source-bucket', 'cn-shanghai', _url);
const _target = BucketTarget('ak', 'copy-bucket', 'cn-shanghai', _url);
const _path = FavoritePath(_target, 'results/');
const _row = ObjectRow('source/data.bin', size: _bytes, etag: '"source"');

class _Store implements WorkspaceStore {
  @override
  Future<Map<String, dynamic>> load() async => {};
  @override
  Future<void> save(Map<String, Object?> state) async {}
}

class _CopyClient extends TosClient {
  bool targetExists = false;
  Object? partFailure;
  Object? commitFailure;
  final calls = <String>[];
  final parts = <UploadPartCopyInput>[];
  CreateMultipartUploadInput? created;
  CompleteMultipartUploadInput? completed;
  AbortMultipartUploadInput? aborted;

  @override
  Future<HeadObjectOutput> headObject(HeadObjectInput input) async {
    if (input.bucket == _source.bucket) {
      return HeadObjectOutput()
        ..etag = '"source"'
        ..versionId = 'version-2'
        ..contentLength = _bytes
        ..contentType = 'application/custom'
        ..contentDisposition = 'attachment'
        ..meta['project'] = '资源 + %';
    }
    calls.add('probe');
    if (targetExists) return HeadObjectOutput()..etag = '"existing"';
    throw TosServerException('NoSuchKey')..statusCode = 404;
  }

  @override
  Future<GetObjectTaggingOutput> getObjectTagging(
    GetObjectTaggingInput input,
  ) async {
    expect(input.versionId, 'version-2');
    expect(input.bucket, _source.bucket);
    return GetObjectTaggingOutput()..tags['汇总 +'] = '启用 &';
  }

  @override
  Future<CreateMultipartUploadOutput> createMultipartUpload(
    CreateMultipartUploadInput input,
  ) async {
    calls.add('create');
    created = input;
    return CreateMultipartUploadOutput()..uploadId = 'copy-id';
  }

  @override
  Future<UploadPartCopyOutput> uploadPartCopy(UploadPartCopyInput input) async {
    calls.add('part ${input.partNumber}');
    parts.add(input);
    if (partFailure case final failure?) throw failure;
    return UploadPartCopyOutput()..etag = 'part-${input.partNumber}';
  }

  @override
  Future<CompleteMultipartUploadOutput> completeMultipartUpload(
    CompleteMultipartUploadInput input,
  ) async {
    calls.add('commit');
    completed = input;
    if (commitFailure case final failure?) throw failure;
    return CompleteMultipartUploadOutput()..etag = 'copied';
  }

  @override
  Future<AbortMultipartUploadOutput> abortMultipartUpload(
    AbortMultipartUploadInput input,
  ) async {
    calls.add('abort');
    aborted = input;
    return AbortMultipartUploadOutput();
  }

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BrowserController _browser(_CopyClient client) =>
    BrowserController(_Store(), clientFactory: (_, _, _) => client)
      ..connections.add(
        Connection(
          id: 'ak',
          name: 'Copy',
          region: 'cn-shanghai',
          endpoint: _url,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      )
      ..transferSettings = const TransferSettings({
        TransferOption.partSize: 1024,
        TransferOption.uploadParts: 1,
      });

void main() {
  test('copies versioned ranges and metadata to the destination without overwriting', () async {
    final client = _CopyClient();
    final browser = _browser(client);
    addTearDown(browser.dispose);
    final progress = <ObjectCopyProgress>[];
    final result = await browser.operateOnObject(
      ObjectOperation.copy,
      _source,
      _row,
      _path,
      onCopyProgress: progress.add,
    );
    expect(result.status, ObjectOperationStatus.complete);
    expect(client.created!.key, 'results/data.bin');
    expect(client.created!.bucket, _target.bucket);
    expect(client.created!.contentType, 'application/custom');
    expect(client.created!.contentDisposition, 'attachment');
    expect(client.created!.meta, {'project': '资源 + %'});
    expect(Uri.splitQueryString(client.created!.tagging), {'汇总 +': '启用 &'});
    expect(
      client.parts.map(
        (part) => (part.copySourceRangeStart, part.copySourceRangeEnd),
      ),
      [
        (0, _gib - 1),
        (_gib, 2 * _gib - 1),
        (2 * _gib, 3 * _gib - 1),
        (3 * _gib, 4 * _gib - 1),
        (4 * _gib, 5 * _gib - 1),
        (5 * _gib, _bytes - 1),
      ],
    );
    for (final part in client.parts) {
      expect(part.bucket, _target.bucket);
      expect(part.uploadId, 'copy-id');
      expect(part.srcBucket, _source.bucket);
      expect(part.srcVersionId, 'version-2');
      expect(part.copySourceIfMatch, '"source"');
    }
    expect(client.completed!.ifNoneMatch, '*');
    expect(client.completed!.options!.retry, isFalse);
    expect(client.completed!.parts.map((part) => part.partNumber), [
      1,
      2,
      3,
      4,
      5,
      6,
    ]);
    expect(progress.first.copied, 0);
    expect(progress.last, (copied: _bytes, total: _bytes, committing: true));
    expect(client.aborted, isNull);
  });

  test(
    'skips existing destinations and cleans up conflicts found at commit',
    () async {
      final client = _CopyClient()..targetExists = true;
      final browser = _browser(client);
      addTearDown(browser.dispose);
      Future<ObjectOperationResult> copy() =>
          browser.operateOnObject(ObjectOperation.copy, _source, _row, _path);

      expect((await copy()).status, ObjectOperationStatus.skipped);
      expect(client.calls, ['probe']);

      client.targetExists = false;
      client.commitFailure = TosServerException('PreconditionFailed')
        ..statusCode = 412;
      expect((await copy()).status, ObjectOperationStatus.skipped);
      expect(client.calls.sublist(client.calls.length - 2), [
        'commit',
        'abort',
      ]);
      expect(client.aborted!.uploadId, 'copy-id');
    },
  );

  test(
    'failed or stopped copies abandon their parts without publishing',
    () async {
      final client = _CopyClient()
        ..partFailure = (TosServerException('PreconditionFailed')
          ..statusCode = 412);
      final browser = _browser(client);
      addTearDown(browser.dispose);
      final rejected = await browser.operateOnObject(
        ObjectOperation.copy,
        _source,
        _row,
        _path,
      );
      expect(rejected.status, ObjectOperationStatus.skipped);
      expect(client.completed, isNull);
      expect(client.aborted!.uploadId, 'copy-id');

      client
        ..partFailure = null
        ..calls.clear()
        ..parts.clear();
      var stop = false;
      final stopped = await browser.operateOnObject(
        ObjectOperation.copy,
        _source,
        _row,
        _path,
        shouldStopCopy: () => stop,
        onCopyProgress: (progress) {
          if (progress.copied > 0) stop = true;
        },
      );
      expect(stopped.status, ObjectOperationStatus.cancelled);
      expect(client.calls, ['probe', 'create', 'part 1', 'abort']);
      expect(client.completed, isNull);
    },
  );

  test('leaves an uncertain commit available for verification', () async {
    final client = _CopyClient()
      ..commitFailure = TosClientException.withMessage('connection closed');
    final browser = _browser(client);
    addTearDown(browser.dispose);
    final result = await browser.operateOnObject(
      ObjectOperation.copy,
      _source,
      _row,
      _path,
    );
    expect(result.status, ObjectOperationStatus.unknown);
    expect(result.detail, contains('copy-id'));
    expect(client.calls.last, 'commit');
    expect(client.aborted, isNull);
  });
}
