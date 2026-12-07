import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:taketos_desktop/local_store.dart';
import 'package:taketos_desktop/models.dart';
import 'package:taketos_desktop/transfer_history.dart';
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
  final List<TosRequestOptions> partOptions = [];
  final puts = <String>[];
  final putContents = <String, List<int>>{};
  FutureOr<void> Function(PutObjectInput)? beforePut;

  @override
  Future<PutObjectOutput> putObject(PutObjectInput input) async {
    puts.add(input.key);
    await beforePut?.call(input);
    input.options?.cancellation?.throwIfCancelled();
    final bytes = <int>[];
    if (input.content case final content?) {
      await for (final chunk in content) {
        bytes.addAll(chunk);
        input.options?.onUpload?.call(bytes.length, input.contentLength);
      }
    }
    expect(bytes.length, input.contentLength);
    putContents[input.key] = bytes;
    return PutObjectOutput()..etag = 'put';
  }

  final Map<String, Stream<List<int>>> downloads = {};
  Future<void> Function(GetObjectInput)? beforeDownload;
  FutureOr<GetObjectOutput> Function(GetObjectInput)? respondDownload;
  final listings = <ListObjectsType2Input>[];
  FutureOr<ListObjectsType2Output> Function(ListObjectsType2Input)? listing;

  @override
  Future<ListObjectsType2Output> listObjectsType2(
    ListObjectsType2Input input,
  ) async {
    listings.add(input);
    return listing!(input);
  }

  int created = 0;
  int completedUploads = 0;
  int abortedUploads = 0;
  var failSecondPart = false;
  var loseCommitResponse = false;
  final checksums = <int, String>{};
  final uploadMeta = <String, String>{};
  final partMarkers = <int>[];
  FutureOr<ListPartsOutput> Function(ListPartsInput)? respondParts;
  HeadObjectOutput? uploadedObject;
  String? finishedMatch;
  String? finishedNoneMatch;

  @override
  Future<HeadObjectOutput> headObject(HeadObjectInput input) async =>
      uploadedObject ??
      (throw TosServerException('NoSuchKey')..statusCode = 404);

  @override
  Future<ListPartsOutput> listParts(ListPartsInput input) async {
    partMarkers.add(input.partNumberMarker);
    expect(input.uploadId, 'mock-upload');
    return respondParts!(input);
  }

  @override
  Future<AbortMultipartUploadOutput> abortMultipartUpload(
    AbortMultipartUploadInput input,
  ) async {
    abortedUploads++;
    expect(input.uploadId, 'mock-upload');
    return AbortMultipartUploadOutput();
  }

  @override
  Future<CreateMultipartUploadOutput> createMultipartUpload(
    CreateMultipartUploadInput input,
  ) async {
    created++;
    uploadMeta.addAll(input.meta);
    expect(input.bucket, _bucket.bucket);
    return CreateMultipartUploadOutput()..uploadId = 'mock-upload';
  }

  @override
  Future<UploadPartOutput> uploadPartFromFile(
    UploadPartFromFileInput input,
  ) async {
    parts.add(input.partNumber);
    lengths.add(input.partSize);
    checksums[input.partNumber] = input.contentMd5;
    partOptions.add(input.options!);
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
    completedUploads++;
    finishedMatch = input.ifMatch;
    finishedNoneMatch = input.ifNoneMatch;
    expect(
      input.parts.map((part) => part.partNumber),
      unorderedEquals([1, 2, 3]),
    );
    if (loseCommitResponse) {
      throw TosClientException.withMessage('lost response');
    }
    return CompleteMultipartUploadOutput()..etag = 'complete';
  }

  @override
  Future<GetObjectOutput> getObject(GetObjectInput input) async {
    await beforeDownload?.call(input);
    if (respondDownload case final respond?) return respond(input);
    return GetObjectOutput()
      ..contentLength = 3
      ..content = downloads[input.key];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(
  TransferQueue queue,
  TransferEntry task,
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
          throw StateError('Expected $state, got ${task.state}');
        },
      )
      .whenComplete(() => queue.removeListener(check));
}

TransferRecord _downloadRecord(
  String directory,
  String id, {
  required int checkpoint,
  String? publishPath,
  String? publishHash,
}) => TransferRecord({
  'id': id,
  'kind': 'download',
  'address': 'tos://art-bucket/data.bin',
  'target': jsonEncode(_bucket.toJson()),
  'object_key': 'data.bin',
  'state': 'interrupted',
  'local_path': directory,
  'bytes': checkpoint,
  'total': 6,
  'etag': '"source"',
  'checkpoint': checkpoint,
  'publish_path': publishPath,
  'publish_hash': publishHash,
  'created_at': 1000,
  'updated_at': 1000,
});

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
    final queue = TransferQueue()
      ..configure(
        const TransferSettings({
          TransferOption.partSize: 48,
          TransferOption.timeout: 180,
          TransferOption.retries: 4,
        }),
      );
    addTearDown(queue.dispose);
    final task = TransferTask.upload(_bucket, 'asset.bin', file.path, client);
    queue.add([task]);
    await _until(queue, task, TransferState.failed);
    expect(client.parts, unorderedEquals([1, 2, 3]));
    expect(
      client.partOptions.every(
        (options) =>
            options.timeout == const Duration(seconds: 180) &&
            options.maxRetries == 4,
      ),
      isTrue,
    );
    queue.configure(const TransferSettings({TransferOption.partSize: 32}));
    queue.retry(task, client);
    await _until(queue, task, TransferState.complete);
    expect(client.created, 1);
    expect(client.parts, unorderedEquals([1, 2, 2, 3]));
    expect(
      client.lengths,
      unorderedEquals([
        48 * 1024 * 1024,
        48 * 1024 * 1024,
        48 * 1024 * 1024,
        34 * 1024 * 1024,
      ]),
    );
    expect(task.bytes, size);
    expect(client.finishedNoneMatch, '*');
    expect(client.finishedMatch, isEmpty);
  });

  test(
    'pauses multipart upload while it is still checking the source',
    () async {
      final file = File(p.join(directory.path, 'pausing.bin'));
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(multipartThreshold + 1);
      await handle.close();

      final client = _MockClient();
      final queue = TransferQueue();
      addTearDown(queue.dispose);
      final task = TransferTask.upload(
        _bucket,
        'paused.bin',
        file.path,
        client,
      );
      var requested = false;
      queue.addListener(() {
        if (!requested && task.state == TransferState.preparing) {
          requested = true;
          expect(task.canPause, isTrue);
          queue.pause(task);
        }
      });
      final paused = _until(queue, task, TransferState.paused);
      queue.add([task]);
      await paused;
      expect(requested, isTrue);
      expect(client.created, 0);
      expect(client.parts, isEmpty);
    },
  );

  test(
    'reopens multipart upload and sends only missing server parts',
    () async {
      const mib = 1024 * 1024;
      const size = 130 * mib;
      final file = File(p.join(directory.path, 'asset.bin'));
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(size);
      await handle.close();

      final path = p.join(directory.path, 'resume-upload.sqlite3');
      final store = TransferHistory(path);
      final first = _MockClient()..failSecondPart = true;
      final queue = TransferQueue(history: store)
        ..configure(const TransferSettings({TransferOption.partSize: 48}));
      final task = TransferTask.upload(_bucket, 'asset.bin', file.path, first);
      queue.add([task]);
      await _until(queue, task, TransferState.failed);
      await store.flush();
      final saved = (await store.find(task.id))!;
      expect(saved.uploadState?['id'], 'mock-upload');
      expect(saved.uploadState?['partSize'], 48 * mib);
      expect(
        first.uploadMeta['taketos-transfer-id'],
        '${task.id}:${saved.uploadState?['hash']}',
      );
      await store.clear();
      expect(await store.find(task.id), isNotNull);
      queue.dispose();
      store.dispose();

      final reopened = TransferHistory(path);
      addTearDown(reopened.dispose);
      final restored = TransferQueue(history: reopened)
        ..configure(const TransferSettings({TransferOption.partSize: 32}));
      addTearDown(restored.dispose);
      final second = _MockClient()
        ..respondParts = (input) {
          final firstPage = input.partNumberMarker == 0;
          return ListPartsOutput()
            ..uploadId = 'mock-upload'
            ..isTruncated = firstPage
            ..nextPartNumberMarker = firstPage ? 1 : 0
            ..parts = [
              if (firstPage)
                UploadedPart(1, 'etag-1')..size = 48 * mib
              else
                UploadedPart(3, 'etag-3')..size = 34 * mib,
            ];
        };
      final row = (await reopened.find(task.id))!;
      expect(await restored.resumeRecord(row, (_) => second), isTrue);
      await _until(restored, restored.entries.single, TransferState.complete);
      expect(second.partMarkers, [0, 1]);
      expect(second.parts, [2]);
      expect(second.lengths, [48 * mib]);
      expect(second.checksums[2], first.checksums[2]);
      expect(second.created, 0);
      expect(second.finishedNoneMatch, '*');
      await reopened.flush();
      final finished = await reopened.find(task.id);
      expect(finished?.state, 'complete');
      expect(finished?.uploadState, isNull);
    },
  );

  test(
    'checks a lost multipart commit without requiring the source file',
    () async {
      const size = 130 * 1024 * 1024;
      final file = File(p.join(directory.path, 'commit.bin'));
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(size);
      await handle.close();

      final path = p.join(directory.path, 'upload-commit.sqlite3');
      final store = TransferHistory(path);
      final first = _MockClient()..loseCommitResponse = true;
      final queue = TransferQueue(history: store);
      final task = TransferTask.upload(_bucket, 'commit.bin', file.path, first);
      queue.add([task]);
      await _until(queue, task, TransferState.unknown);
      await store.flush();
      final saved = (await store.find(task.id))!;
      expect(saved.canCheckUpload, isTrue);
      expect(first.completedUploads, 1);
      queue.dispose();
      store.dispose();

      await file.delete();
      final reopened = TransferHistory(path);
      addTearDown(reopened.dispose);
      final restored = TransferQueue(history: reopened);
      addTearDown(restored.dispose);
      final second = _MockClient()
        ..uploadedObject = (HeadObjectOutput()
          ..contentLength = size
          ..meta = first.uploadMeta);
      expect(await restored.resumeRecord(saved, (_) => second), isTrue);
      await _until(restored, restored.entries.single, TransferState.complete);
      expect(second.created, 0);
      expect(second.parts, isEmpty);
      expect(second.completedUploads, 0);
      await reopened.flush();
      expect((await reopened.find(task.id))?.uploadState, isNull);
    },
  );

  test(
    'rejects a changed upload source and keeps the session until discard',
    () async {
      final file = File(p.join(directory.path, 'changed.bin'));
      await file.writeAsBytes([4, 5, 6]);
      final store = TransferHistory(
        p.join(directory.path, 'changed-upload.sqlite3'),
      );
      addTearDown(store.dispose);
      final row = TransferRecord({
        'id': 'changed-upload',
        'kind': 'upload',
        'address': 'tos://art-bucket/changed.bin',
        'target': jsonEncode(_bucket.toJson()),
        'object_key': 'changed.bin',
        'state': 'interrupted',
        'local_path': file.path,
        'bytes': 2,
        'total': 3,
        'created_at': 1000,
        'updated_at': 1000,
        'upload_state': jsonEncode({
          'id': 'mock-upload',
          'partSize': 2,
          'hash': sha256.convert([1, 2, 3]).toString(),
          'commit': false,
        }),
      });
      store.record([row]);
      await store.flush();
      final client = _MockClient();
      final queue = TransferQueue(history: store);
      addTearDown(queue.dispose);
      expect(await queue.resumeRecord(row, (_) => client), isTrue);
      await _until(queue, queue.entries.single, TransferState.sourceChanged);
      expect(client.created, 0);
      expect(client.parts, isEmpty);
      expect(client.abortedUploads, 0);
      final saved = (await store.find(row.id))!;
      expect(saved.uploadState?['id'], 'mock-upload');
      await queue.discardRecord(saved, clientFor: (_) => client);
      expect(client.abortedUploads, 1);
      expect((await store.find(row.id))?.state, 'cancelled');
      expect(await file.readAsBytes(), [4, 5, 6]);
    },
  );

  test(
    'uploads directory structure and preserves files on a name conflict',
    () async {
      final folderPath = p.join(directory.path, 'scene');
      await Directory(p.join(folderPath, 'nested')).create(recursive: true);
      await Directory(p.join(folderPath, 'empty')).create();
      await File(p.join(folderPath, 'nested', '测试 +.bin')).writeAsBytes([1, 2]);
      await File(p.join(folderPath, 'conflict.bin')).writeAsBytes([3]);
      final separate = File(p.join(directory.path, 'outside.bin'));
      await separate.writeAsBytes([4]);
      final client = _MockClient()
        ..beforePut = (input) {
          if (input.key.endsWith('conflict.bin') && input.matchETag.isEmpty) {
            expect(input.ifNoneMatch, '*');
            throw TosServerException('PreconditionFailed')..statusCode = 412;
          }
          if (input.key.endsWith('empty/')) {
            expect(input.ifNoneMatch, '*');
            expect(input.contentLength, 0);
            throw TosServerException('ObjectAlreadyExists')..statusCode = 412;
          }
        };
      final queue = TransferQueue();
      addTearDown(queue.dispose);
      final added = await queue.addUploadPaths(_bucket, 'target/', [
        folderPath,
        separate.path,
      ], client);
      expect(added, (added: 2, skipped: 0));
      final root = queue.entries.whereType<FolderTransfer>().single;
      await _until(queue, root, TransferState.failed);
      expect(root.uploading, isTrue);
      expect(root.files.length, 3);
      expect(root.conflicts, 1);
      expect(root.completed, 2);
      expect(client.putContents, {
        'target/scene/nested/测试 +.bin': [1, 2],
        'target/outside.bin': [4],
      });
      final conflict = root.files.singleWhere(
        (file) => file.state == TransferState.conflict,
      );
      queue.retry(conflict, client, overwriteETag: 'original-etag');
      await _until(queue, root, TransferState.complete);
      expect(root.completed, 3);
      expect(client.putContents['target/scene/conflict.bin'], [3]);
    },
  );

  test(
    'continues the saved upload manifest after pausing and reopening',
    () async {
      final source = await Directory(p.join(directory.path, 'source')).create();
      await File(p.join(source.path, 'a.txt')).writeAsBytes([1]);
      await File(p.join(source.path, 'b.txt')).writeAsBytes([2]);
      await File(p.join(source.path, 'c.txt')).writeAsBytes([3]);
      final beforeSecond = Completer<void>();
      final releaseSecond = Completer<void>();
      final first = _MockClient()
        ..beforePut = (input) async {
          if (!input.key.endsWith('/b.txt')) return;
          beforeSecond.complete();
          await releaseSecond.future;
        };
      final database = p.join(directory.path, 'upload-group.sqlite3');
      final store = TransferHistory(database);
      final queue = TransferQueue(history: store)
        ..configure(const TransferSettings({TransferOption.uploadTasks: 1}));
      await queue.addUploadPaths(_bucket, '', [source.path], first);
      final group = queue.entries.single as FolderTransfer;
      await beforeSecond.future.timeout(const Duration(seconds: 5));
      final stopping = queue.pauseTransfersForExit();
      releaseSecond.complete();
      await stopping;
      expect(group.state, TransferState.paused);
      expect(first.putContents, {
        'source/a.txt': [1],
      });
      final saved = (await store.page()).single;
      expect(saved.isUploadFolder, isTrue);
      expect(saved.childCount, 3);
      expect(saved.completed, 1);
      final manifest = await store.page(parentId: saved.id);
      queue.dispose();
      store.dispose();

      await File(p.join(source.path, 'later.txt')).writeAsString('new');
      final reopened = TransferHistory(database);
      addTearDown(reopened.dispose);
      final restored = TransferQueue(history: reopened);
      addTearDown(restored.dispose);
      final second = _MockClient();
      expect(await restored.resumeRecord(saved, (_) => second), isTrue);
      final resumed = restored.entries.single as FolderTransfer;
      await _until(restored, resumed, TransferState.complete);
      expect(resumed.id, saved.id);
      expect(
        resumed.files.map((file) => file.id),
        unorderedEquals(manifest.map((row) => row.id)),
      );
      expect(second.putContents, {
        'source/b.txt': [2],
        'source/c.txt': [3],
      });
      await reopened.flush();
      expect((await reopened.find(saved.id))?.completed, 3);
    },
  );

  test(
    'cancels a directory upload without removing completed objects',
    () async {
      final source = await Directory(p.join(directory.path, 'source')).create();
      for (final name in ['a.txt', 'b.txt', 'c.txt']) {
        await File(p.join(source.path, name)).writeAsBytes([5]);
      }
      final beforeSecond = Completer<void>();
      final releaseSecond = Completer<void>();
      final client = _MockClient()
        ..beforePut = (input) async {
          if (!input.key.endsWith('/b.txt')) return;
          beforeSecond.complete();
          await releaseSecond.future;
        };
      final queue = TransferQueue()
        ..configure(const TransferSettings({TransferOption.uploadTasks: 1}));
      addTearDown(queue.dispose);
      await queue.addUploadPaths(_bucket, '', [source.path], client);
      final group = queue.entries.single as FolderTransfer;
      await beforeSecond.future.timeout(const Duration(seconds: 5));
      await queue.cancelFolder(group);
      releaseSecond.complete();
      await _until(queue, group, TransferState.cancelled);
      expect(group.completed, 1);
      expect(group.cancelled, 2);
      expect(client.puts, ['source/a.txt', 'source/b.txt']);
      expect(client.putContents, {
        'source/a.txt': [5],
      });
    },
  );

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

  test('folder download follows every page and preserves nesting and empty directories', () async {
    final destination = await Directory.systemTemp.createTemp(
      'taketos-folder-test-',
    );
    addTearDown(() => destination.delete(recursive: true));
    final original = await Directory(p.join(destination.path, '4.0')).create();
    final originalFile = await File(p.join(original.path, 'existing'))
        .writeAsString('keep');
    const keyA = '4.0/Weapon Standart Projectile/a #+.bin';
    const keyB = '4.0/../b.bin';
    final client = _MockClient()
      ..downloads[keyA] = Stream.value([1, 2, 3])
      ..downloads[keyB] = Stream.value([4, 5, 6])
      ..listing = (input) {
        final page = input.continuationToken.isEmpty;
        final keys = page ? ['4.0/', keyA, '4.0/empty/', 'other.bin'] : [keyB];
        return ListObjectsType2Output()
          ..encodingType = 'url'
          ..isTruncated = page
          ..nextContinuationToken = page ? 'next' : ''
          ..contents.addAll(
            keys.map(
              (key) => ListedObject()
                ..key = Uri.encodeQueryComponent(key)
                ..size = 3,
            ),
          );
      };
    final queue = TransferQueue();
    addTearDown(queue.dispose);
    queue.addDownloads(
      _bucket,
      [const ObjectRow('4.0/', isFolder: true)],
      destination.path,
      client,
    );
    final folder = queue.entries.single as FolderTransfer;
    expect(folder.state, TransferState.scanning);
    expect(queue.activeCount, 1);
    await _until(queue, folder, TransferState.complete);
    expect(folder.discovered, 2);
    expect(folder.completed, 2);
    expect(folder.bytes, 6);
    expect(folder.total, 6);
    expect(queue.entries, [folder]);
    expect(client.listings.map((input) => input.continuationToken), [
      '',
      'next',
    ]);
    expect(client.listings.map((input) => input.prefix), ['4.0/', '4.0/']);
    expect(
      client.listings.every(
        (input) => input.delimiter.isEmpty && input.listOnlyOnce,
      ),
      isTrue,
    );
    expect(folder.files.map((task) => task.key), [keyA, keyB]);
    final localRoot = p.join(destination.path, '4.0 (1)');
    expect(
      await File(p.join(localRoot, 'Weapon Standart Projectile', 'a #+.bin'))
          .readAsBytes(),
      [1, 2, 3],
    );
    expect(await File(p.join(localRoot, 'download', 'b.bin')).readAsBytes(), [
      4,
      5,
      6,
    ]);
    expect(await Directory(p.join(localRoot, 'empty')).exists(), isTrue);
    expect(await originalFile.readAsString(), 'keep');
    expect(await File(p.join(destination.path, 'b.bin')).exists(), isFalse);
  });

  test('cancels an immediately queued folder during a paged scan', () async {
    final nextPage = Completer<ListObjectsType2Output>();
    final client = _MockClient()
      ..listing = (input) => input.continuationToken.isEmpty
          ? (ListObjectsType2Output()
              ..contents.add(
                ListedObject()
                  ..key = 'held/file.bin'
                  ..size = 3,
              )
              ..isTruncated = true
              ..nextContinuationToken = 'next')
          : nextPage.future;
    final queue = TransferQueue();
    addTearDown(queue.dispose);
    queue.addDownloads(
      _bucket,
      [const ObjectRow('held/', isFolder: true)],
      directory.path,
      client,
    );
    final folder = queue.entries.single as FolderTransfer;
    expect(folder.state, TransferState.scanning);
    expect(queue.hasPending, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(folder.discovered, 1);
    expect(client.listings, hasLength(2));
    queue.cancelFolder(folder);
    expect(folder.state, TransferState.cancelling);
    expect(client.listings.last.options!.cancellation!.isCancelled, isTrue);
    nextPage.complete(ListObjectsType2Output());
    await _until(queue, folder, TransferState.cancelled);
    expect(folder.files, isEmpty);
    expect(queue.hasPending, isFalse);
    expect(await Directory(p.join(directory.path, 'held')).exists(), isFalse);
  });

  test(
    'cancels a directory once and leaves its completed files in place',
    () async {
      final running = StreamController<List<int>>();
      final firstResponse = Completer<void>();
      final response = Completer<void>();
      final client = _MockClient()
        ..beforeDownload = (input) async {
          if (input.key == 'folder/ready.bin') await firstResponse.future;
          if (input.key == 'folder/running.bin') await response.future;
        }
        ..downloads['folder/ready.bin'] = Stream.value([1, 2, 3])
        ..downloads['folder/running.bin'] = running.stream
        ..listing = (_) => ListObjectsType2Output()
          ..contents.addAll([
            for (final name in ['ready.bin', 'running.bin', 'queued.bin'])
              ListedObject()
                ..key = 'folder/$name'
                ..size = 3,
          ]);
      final queue = TransferQueue()
        ..configure(const TransferSettings({TransferOption.downloadTasks: 1}));
      addTearDown(queue.dispose);
      queue.addDownloads(
        _bucket,
        [const ObjectRow('folder/', isFolder: true)],
        directory.path,
        client,
      );
      final folder = queue.entries.single as FolderTransfer;
      await _until(queue, folder, TransferState.connecting);
      expect(folder.completed, 0);
      firstResponse.complete();
      final files = folder.files;
      await _until(queue, files[1], TransferState.connecting);
      expect(folder.state, TransferState.running);
      response.complete();
      await _until(queue, files[1], TransferState.running);
      expect(files.map((file) => file.state), [
        TransferState.complete,
        TransferState.running,
        TransferState.queued,
      ]);
      expect(folder.completed, 1);
      expect(folder.bytes, 3);
      expect(folder.total, 9);
      queue.cancelFolder(folder);
      expect(folder.state, TransferState.cancelling);
      expect(files[2].state, TransferState.cancelled);
      running.add([1]);
      unawaited(running.close());
      await _until(queue, folder, TransferState.cancelled);
      expect(folder.completed, 1);
      expect(folder.cancelled, 2);
      expect(
        await File(p.join(directory.path, 'folder', 'ready.bin')).readAsBytes(),
        [1, 2, 3],
      );
      expect(
        await File(p.join(directory.path, 'folder', 'queued.bin')).exists(),
        isFalse,
      );
      queue.removeFinished();
      expect(queue.entries, isEmpty);
    },
  );

  test(
    'keeps completed directory records across reopen and clears only history',
    () async {
      final path = p.join(directory.path, 'transfers.sqlite3');
      final firstStore = TransferHistory(path);
      final queue = TransferQueue(history: firstStore);
      final client = _MockClient()
        ..downloads['history/file.bin'] = Stream.value([1, 2, 3])
        ..listing = (_) => ListObjectsType2Output()
          ..contents.add(
            ListedObject()
              ..key = 'history/file.bin'
              ..size = 3,
          );
      queue.addDownloads(
        _bucket,
        [const ObjectRow('history/', isFolder: true)],
        directory.path,
        client,
      );
      final folder = queue.entries.single as FolderTransfer;
      await _until(queue, folder, TransferState.complete);
      await firstStore.flush();
      expect(firstStore.error, isNull);
      queue.removeFinished();
      expect(queue.entries, isEmpty);
      queue.dispose();
      firstStore.dispose();

      final reopened = TransferHistory(path);
      addTearDown(reopened.dispose);
      final restored = (await reopened.page()).single;
      expect(restored.id, folder.id);
      expect(restored.isFolder, isTrue);
      expect(restored.state, 'complete');
      expect(restored.completed, 1);
      expect(restored.childCount, 1);
      expect(restored.savedPath, p.join(directory.path, 'history'));
      final child = (await reopened.page(parentId: restored.id)).single;
      expect(child.parentId, restored.id);
      expect(child.state, 'complete');
      expect(child.bytes, 3);
      final downloaded = File(child.savedPath!);
      expect(await downloaded.readAsBytes(), [1, 2, 3]);

      await reopened.clear(id: restored.id);
      expect(await reopened.page(), isEmpty);
      expect(await reopened.page(parentId: restored.id), isEmpty);
      expect(await downloaded.readAsBytes(), [1, 2, 3]);
    },
  );

  test('records an interrupted transfer after database reopen', () async {
    final path = p.join(directory.path, 'interrupted.sqlite3');
    final first = TransferHistory(path);
    first.record([
      TransferRecord({
        'id': 'interrupted-1',
        'kind': 'download',
        'address': 'tos://art-bucket/file.bin',
        'target': '{}',
        'object_key': 'file.bin',
        'state': 'running',
        'local_path': directory.path,
        'bytes': 12,
        'total': 24,
        'created_at': 1000,
        'updated_at': 1000,
      }),
    ]);
    await first.flush();
    expect(first.error, isNull);
    expect(await first.page(), isEmpty);
    first.dispose();

    final reopened = TransferHistory(path);
    addTearDown(reopened.dispose);
    final record = (await reopened.page()).single;
    expect(record.id, 'interrupted-1');
    expect(record.statusLabel, '上次中断');
    expect(record.bytes, 12);
  });

  test('resumes an interrupted directory and a large file under their original ids', () async {
    final path = p.join(directory.path, 'download-resume.sqlite3');
    final original = TransferHistory(path);
    final queue = TransferQueue(history: original)
      ..configure(const TransferSettings({TransferOption.downloadTasks: 1}));
    final head = Uint8List(9 * 1024 * 1024);
    for (var i = 0; i < head.length; i++) {
      head[i] = i % 251;
    }
    final tail = [21, 22, 23, 24, 25];
    final total = head.length + tail.length;
    const stable = '"source-1"';
    const version = 'version-1';
    final stream = StreamController<List<int>>();
    final queried = <String>[];
    final first = _MockClient()
      ..respondDownload = (input) {
        queried.add(input.key);
        final large = input.key.endsWith('large.bin');
        return GetObjectOutput()
          ..statusCode = 200
          ..etag = stable
          ..versionId = version
          ..contentLength = large ? total : 3
          ..content = large ? stream.stream : Stream.value([1, 2, 3]);
      }
      ..listing = (_) => ListObjectsType2Output()
        ..contents.addAll([
          ListedObject()
            ..key = 'volume/done.txt'
            ..size = 3,
          ListedObject()
            ..key = 'volume/large.bin'
            ..size = total,
          ListedObject()
            ..key = 'volume/todo.txt'
            ..size = 3,
        ]);
    queue.addDownloads(
      _bucket,
      [const ObjectRow('volume/', isFolder: true)],
      directory.path,
      first,
    );
    final folder = queue.entries.single as FolderTransfer;
    await _until(queue, folder, TransferState.running);
    final large = folder.files[1];
    await _until(queue, large, TransferState.running);
    expect(folder.files[0].state, TransferState.complete);
    stream.add(head);
    var checkpoint = 0;
    for (var tries = 0; tries < 200 && checkpoint < head.length; tries++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      checkpoint = (await original.find(large.id))?.checkpoint ?? 0;
    }
    expect(checkpoint, head.length);
    final exit = queue.pauseTransfersForExit();
    await stream.close();
    await exit;
    expect(folder.state, TransferState.paused);
    expect(queried, ['volume/done.txt', 'volume/large.bin']);
    final part = File(
      p.join(folder.savedPath!, '.taketos-download-${large.id}.part'),
    );
    expect(await part.length(), head.length);
    await part.writeAsBytes([
      99,
      99,
    ], mode: FileMode.append); // uncommitted bytes
    queue.dispose();
    original.dispose();

    final restoredStore = TransferHistory(path);
    addTearDown(restoredStore.dispose);
    final restoredQueue = TransferQueue(history: restoredStore)
      ..configure(const TransferSettings({TransferOption.downloadTasks: 1}));
    addTearDown(restoredQueue.dispose);
    final pending = (await restoredStore.page()).single;
    expect(pending.id, folder.id);
    expect(pending.savedPath, folder.savedPath);
    expect(pending.completed, 1);
    await expectLater(
      restoredQueue.resumeRecord(pending, (_) {
        throw StateError('missing credentials');
      }),
      throwsStateError,
    );
    expect((await restoredStore.find(folder.id))!.state, 'waitingForLogin');

    final resumedRequests = <String>[];
    final second = _MockClient()
      ..respondDownload = (input) {
        resumedRequests.add(input.key);
        final large = input.key.endsWith('large.bin');
        if (large) {
          expect(input.range, 'bytes=${head.length}-');
          expect(input.ifMatch, stable);
          expect(input.versionId, version);
        } else {
          expect(input.range, isEmpty);
        }
        return GetObjectOutput()
          ..statusCode = large ? 206 : 200
          ..etag = stable
          ..versionId = version
          ..contentRange = large
              ? 'bytes ${head.length}-${total - 1}/$total'
              : ''
          ..contentLength = large ? tail.length : 3
          ..content = Stream.value(large ? tail : [1, 2, 3]);
      };
    expect(await restoredQueue.resumeRecord(pending, (_) => second), isTrue);
    final resumed = restoredQueue.entries.single as FolderTransfer;
    await _until(restoredQueue, resumed, TransferState.complete);
    await restoredStore.flush();
    expect(resumed.savedPath, folder.savedPath);
    expect(resumed.id, folder.id);
    expect(resumed.completed, 3);
    expect(resumedRequests, ['volume/large.bin', 'volume/todo.txt']);
    final expectedHash = await sha256
        .bind(Stream.fromIterable([head, tail]))
        .first;
    final saved = File(
      resumed.files.singleWhere((task) => task.id == large.id).savedPath!,
    );
    expect(await sha256.bind(saved.openRead()).first, expectedHash);
    expect(await part.exists(), isFalse);
    expect(
      await Directory(p.join(directory.path, 'volume (1)')).exists(),
      isFalse,
    );
  });

  test(
    'refuses an incorrect resume range without changing the saved checkpoint',
    () async {
      final store = TransferHistory(
        p.join(directory.path, 'bad-range.sqlite3'),
      );
      addTearDown(store.dispose);
      final row = _downloadRecord(directory.path, 'bad-range', checkpoint: 3);
      final part = File(
        p.join(directory.path, '.taketos-download-bad-range.part'),
      );
      await part.writeAsBytes([1, 2, 3]);
      store.record([row]);
      await store.flush();
      final queue = TransferQueue(history: store);
      addTearDown(queue.dispose);
      final client = _MockClient()
        ..respondDownload = (input) {
          expect(input.range, 'bytes=3-');
          return GetObjectOutput()
            ..statusCode = 206
            ..etag = '"source"'
            ..contentRange = 'bytes 2-5/6'
            ..contentLength = 4
            ..content = Stream.value([9, 9, 9, 9]);
        };
      expect(await queue.resumeRecord(row, (_) => client), isTrue);
      await _until(queue, queue.entries.single, TransferState.failed);
      await store.flush();
      expect(await part.readAsBytes(), [1, 2, 3]);
      expect((await store.find(row.id))!.checkpoint, 3);
      expect(await File(p.join(directory.path, 'data.bin')).exists(), isFalse);
    },
  );

  test(
    'reconciles a file moved into place before the history update',
    () async {
      final store = TransferHistory(p.join(directory.path, 'publish.sqlite3'));
      addTearDown(store.dispose);
      final saved = File(p.join(directory.path, 'data.bin'));
      final bytes = [1, 2, 3, 4, 5, 6];
      await saved.writeAsBytes(bytes);
      final row = _downloadRecord(
        directory.path,
        'published',
        checkpoint: 6,
        publishPath: saved.path,
        publishHash: sha256.convert(bytes).toString(),
      );
      store.record([row]);
      await store.flush();
      final queue = TransferQueue(history: store);
      addTearDown(queue.dispose);
      final client = _MockClient()
        ..respondDownload = (_) => throw StateError('Unexpected download');
      expect(await queue.resumeRecord(row, (_) => client), isTrue);
      await _until(queue, queue.entries.single, TransferState.complete);
      await store.flush();
      expect((await store.find(row.id))!.savedPath, saved.path);
      expect(
        await File(p.join(directory.path, 'data (1).bin')).exists(),
        isFalse,
      );
    },
  );

  test('reopens a 44,163-file directory manifest and only requests its unfinished file', () async {
    const total = 44163;
    const group = 'scale-directory';
    final root = await Directory(p.join(directory.path, 'scale')).create();
    final database = p.join(directory.path, 'scale.sqlite3');
    final seed = TransferHistory(database);
    final target = jsonEncode(_bucket.toJson());
    final metadata = {'target': target, 'created_at': 1000, 'updated_at': 1000};
    seed.record([
      TransferRecord({
        ...metadata,
        'id': group,
        'kind': 'folder',
        'address': 'tos://art-bucket/scale/',
        'object_key': 'scale/',
        'state': 'paused',
        'local_path': directory.path,
        'saved_path': root.path,
        'bytes': total - 1,
        'total': total,
        'discovered': total,
        'completed': total - 1,
        'child_count': total,
      }),
      for (var i = 0; i < total; i++)
        TransferRecord({
          ...metadata,
          'id': 'scale-file-$i',
          'parent_id': group,
          'kind': 'download',
          'address': 'tos://art-bucket/scale/$i.bin',
          'object_key': 'scale/$i.bin',
          'state': i == total - 1 ? 'paused' : 'complete',
          'local_path': root.path,
          'bytes': i == total - 1 ? 0 : 1,
          'total': 1,
        }),
    ]);
    await seed.flush();
    expect(seed.error, isNull);
    seed.dispose();
    final reopened = TransferHistory(database);
    addTearDown(reopened.dispose);
    final queue = TransferQueue(history: reopened);
    addTearDown(queue.dispose);
    final client = _MockClient();
    final requests = <String>[];
    client.respondDownload = (input) {
      requests.add(input.key);
      return GetObjectOutput()
        ..contentLength = 1
        ..content = Stream.value([7]);
    };
    final wasPaused = (await reopened.page()).single;
    expect(await queue.resumeRecord(wasPaused, (_) => client), isTrue);
    final folder = queue.entries.single as FolderTransfer;
    await _until(queue, folder, TransferState.complete);
    await reopened.flush();
    expect(requests, ['scale/44162.bin']);
    expect(folder.completed, total);
    expect(folder.savedPath, root.path);
    expect((await reopened.find(group))!.childCount, total);
    expect(await File(p.join(root.path, '44162.bin')).readAsBytes(), [7]);
  });

  test(
    'discarding a persisted download removes its partial file only',
    () async {
      final store = TransferHistory(p.join(directory.path, 'abandon.sqlite3'));
      addTearDown(store.dispose);
      final row = _downloadRecord(directory.path, 'abandon', checkpoint: 3);
      final part = File(
        p.join(directory.path, '.taketos-download-abandon.part'),
      );
      final existing = File(p.join(directory.path, 'data.bin'));
      await part.writeAsBytes([1, 2, 3]);
      await existing.writeAsBytes([9]);
      store.record([row]);
      await store.flush();
      final queue = TransferQueue(history: store);
      addTearDown(queue.dispose);
      await queue.discardRecord(row);
      expect((await store.find(row.id))!.state, 'cancelled');
      expect(await part.exists(), isFalse);
      expect(await existing.readAsBytes(), [9]);
    },
  );

  test(
    'raising the download limit starts work already waiting in the queue',
    () async {
      final hold = StreamController<List<int>>();
      addTearDown(() => hold.close());
      final client = _MockClient()
        ..downloads['held.zip'] = hold.stream
        ..downloads['queued.zip'] = Stream.value([1, 2, 3]);
      final queue = TransferQueue()
        ..configure(const TransferSettings({TransferOption.downloadTasks: 1}));
      addTearDown(queue.dispose);
      final first = TransferTask.download(
        _bucket,
        'held.zip',
        directory.path,
        client,
        3,
      );
      final second = TransferTask.download(
        _bucket,
        'queued.zip',
        directory.path,
        client,
        3,
      );
      queue.add([first, second]);
      expect(first.state, TransferState.connecting);
      expect(second.state, TransferState.queued);

      queue.configure(
        const TransferSettings({TransferOption.downloadTasks: 2}),
      );
      await _until(queue, second, TransferState.complete);
      expect(first.state, TransferState.running);
      hold.add([1, 2, 3]);
      await hold.close();
      await _until(queue, first, TransferState.complete);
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
