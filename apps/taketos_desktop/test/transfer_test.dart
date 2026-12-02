import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:taketos_desktop/local_store.dart';
import 'package:taketos_desktop/models.dart';
import 'package:taketos_desktop/transfers.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

const _bucket = BucketTarget(
  'alpha',
  'art-bucket',
  'cn-beijing',
  'https://tos-cn-beijing.volces.com',
);

class _MockClient extends TosClient {
  final List<int> parts = [];
  final List<int> lengths = [];
  final Map<String, Stream<List<int>>> downloads = {};
  int created = 0;
  var failSecondPart = false;
  String? finishedMatch;
  String? finishedNoneMatch;

  @override
  Future<HeadObjectOutput> headObject(HeadObjectInput input) async =>
      throw TosServerException('NoSuchKey')..statusCode = 404;

  @override
  Future<CreateMultipartUploadOutput> createMultipartUpload(
    CreateMultipartUploadInput input,
  ) async {
    created++;
    expect(input.bucket, _bucket.bucket);
    return CreateMultipartUploadOutput()..uploadId = 'mock-upload';
  }

  @override
  Future<UploadPartOutput> uploadPartFromFile(
    UploadPartFromFileInput input,
  ) async {
    parts.add(input.partNumber);
    lengths.add(input.partSize);
    expect(input.uploadId, 'mock-upload');
    await Future<void>.delayed(const Duration(milliseconds: 1));
    if (input.partNumber == 2 && failSecondPart) {
      failSecondPart = false;
      throw TosServerException('ServiceUnavailable')..statusCode = 503;
    }
    input.options!.onUpload!(input.partSize, input.partSize);
    return UploadPartOutput()..etag = 'etag-${input.partNumber}';
  }

  @override
  Future<CompleteMultipartUploadOutput> completeMultipartUpload(
    CompleteMultipartUploadInput input,
  ) async {
    finishedMatch = input.ifMatch;
    finishedNoneMatch = input.ifNoneMatch;
    expect(
      input.parts.map((part) => part.partNumber),
      unorderedEquals([1, 2, 3]),
    );
    return CompleteMultipartUploadOutput()..etag = 'complete';
  }

  @override
  Future<GetObjectOutput> getObject(GetObjectInput input) async =>
      GetObjectOutput()
        ..contentLength = 3
        ..content = downloads[input.key];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(
  TransferQueue queue,
  TransferTask task,
  TransferState state,
) {
  if (task.state == state) return Future.value();
  final result = Completer<void>();
  void check() {
    if (!result.isCompleted && task.state == state) result.complete();
  }

  queue.addListener(check);
  return result.future
      .timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          throw StateError(
            'Expected $state, got ${task.state} (${task.detail})',
          );
        },
      )
      .whenComplete(() => queue.removeListener(check));
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('taketos-transfer-test-');
  });
  tearDown(() async => directory.delete(recursive: true));

  test('multipart retry keeps acknowledged parts and commits with a creation precondition', () async {
    final size = 130 * 1024 * 1024;
    final file = File(p.join(directory.path, 'asset.bin'));
    final handle = await file.open(mode: FileMode.write);
    await handle.truncate(size);
    await handle.close();

    final client = _MockClient()..failSecondPart = true;
    final queue = TransferQueue();
    addTearDown(queue.dispose);
    final task = TransferTask.upload(_bucket, 'asset.bin', file.path, client);
    queue.add([task]);
    await _until(queue, task, TransferState.failed);
    expect(client.parts, unorderedEquals([1, 2, 3]));
    queue.retry(task, client);
    await _until(queue, task, TransferState.complete);
    expect(client.created, 1);
    expect(client.parts, unorderedEquals([1, 2, 2, 3]));
    expect(
      client.lengths,
      unorderedEquals([
        64 * 1024 * 1024,
        64 * 1024 * 1024,
        64 * 1024 * 1024,
        2 * 1024 * 1024,
      ]),
    );
    expect(task.bytes, size);
    expect(client.finishedNoneMatch, '*');
    expect(client.finishedMatch, isEmpty);
  });

  test(
    'downloads never replace a local name and never publish a short stream',
    () async {
      final client = _MockClient()
        ..downloads['asset.zip'] = Stream.value([1, 2, 3])
        ..downloads['short.zip'] = Stream.value([1]);
      final current = File(p.join(directory.path, 'asset.zip'));
      await current.writeAsString('existing');

      final queue = TransferQueue();
      addTearDown(queue.dispose);
      final first = TransferTask.download(
        _bucket,
        'asset.zip',
        directory.path,
        client,
        3,
      );
      final second = TransferTask.download(
        _bucket,
        'short.zip',
        directory.path,
        client,
        3,
      );
      queue.add([first, second]);
      await Future.wait([
        _until(queue, first, TransferState.complete),
        _until(queue, second, TransferState.failed),
      ]);
      expect(await current.readAsString(), 'existing');
      expect(await File(first.savedPath!).readAsBytes(), [1, 2, 3]);
      expect(p.basename(first.savedPath!), 'asset (1).zip');
      expect(await File(p.join(directory.path, 'short.zip')).exists(), isFalse);
      expect(
        await directory.list().any(
          (file) => p.basename(file.path).startsWith('.taketos-'),
        ),
        isFalse,
      );
    },
  );

  test(
    'part sizing supports files over 5 GiB and bounds parts to the TOS limits',
    () {
      for (final bytes in [5 * 1024 * 1024 * 1024 + 1, maxObjectBytes]) {
        final partSize = partSizeFor(bytes);
        expect((bytes + partSize - 1) ~/ partSize, lessThanOrEqualTo(10000));
        expect(partSize, lessThanOrEqualTo(5 * 1024 * 1024 * 1024));
      }
      expect(safeDownloadName('NUL.tga'), '_NUL.tga');
      expect(safeDownloadName('a?b.zip'), 'a_b.zip');
    },
  );

  test('Windows DPAPI can save, replace and open credentials without plaintext on disk', () async {
    final store = WindowsWorkspaceStore(directory: () async => directory);
    Map<String, Object?> state(String token) => {
      'connections': <Map<String, Object?>>[
        {
          'id': 'alpha',
          'credentials': {'sk': 'private-for-test', 'token': token},
        },
      ],
      'tabs': const [],
    };
    await store.save(state('first-token'));
    await store.save(state('updated-token'));
    final file = File(p.join(directory.path, 'workspace.json'));
    expect(await file.readAsString(), isNot(contains('private-for-test')));
    expect(await file.readAsString(), isNot(contains('updated-token')));
    final reopened = await WindowsWorkspaceStore(
      directory: () async => directory,
    ).load();
    expect(reopened['connections'][0]['credentials']['token'], 'updated-token');
  }, skip: !Platform.isWindows);
}
