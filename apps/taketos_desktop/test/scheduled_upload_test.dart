import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:taketos_desktop/models.dart';
import 'package:taketos_desktop/schedule_models.dart';
import 'package:taketos_desktop/scheduled_upload.dart';
import 'package:taketos_desktop/transfer_history.dart';
import 'package:taketos_desktop/transfers.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

const _target = BucketTarget(
  'ak',
  'build-assets',
  'cn-shanghai',
  'https://tos-cn-shanghai.volces.com',
  'backups/',
);
const _destination = FavoritePath(_target, 'backups/');

class _Client extends TosClient {
  final uploaded = <String>[];
  @override
  Future<HeadObjectOutput> headObject(HeadObjectInput input) async {
    if (input.key.endsWith('existing.bin')) {
      return HeadObjectOutput()..etag = 'existing';
    }
    throw TosServerException('NoSuchKey')..statusCode = 404;
  }

  @override
  Future<PutObjectOutput> putObject(PutObjectInput input) async {
    expect(input.ifNoneMatch, '*');
    expect(input.matchETag, isEmpty);
    final bytes = await input.content!.fold<int>(
      0,
      (sum, chunk) => sum + chunk.length,
    );
    expect(bytes, input.contentLength);
    uploaded.add(input.key);
    return PutObjectOutput()..etag = 'uploaded';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<UploadScheduleRun> _completeRun(TransferHistory history) async {
  for (var attempt = 0; attempt < 150; attempt++) {
    await history.flush();
    final runs = await history.uploadScheduleRuns();
    if (runs.firstOrNull case final run? when run.state == 'complete') {
      return run;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('Scheduled upload did not finish.');
}

void main() {
  late Directory temporary;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('taketos-schedule-test-');
  });

  tearDown(() => temporary.delete(recursive: true));

  test(
    'claims one daily slot and uploads only new files through the queue',
    () async {
      final source = await Directory(p.join(temporary.path, 'art')).create();
      await File(p.join(source.path, 'new.bin')).writeAsBytes([1, 2, 3]);
      await File(p.join(source.path, 'existing.bin')).writeAsBytes([4]);
      final path = p.join(temporary.path, 'transfers.sqlite3');
      final history = TransferHistory(path);
      final queue = TransferQueue(history: history);
      final client = _Client();
      var now = DateTime(2026, 12, 3, 9, 59);
      final scheduler = UploadScheduler(
        history,
        queue,
        (_) => client,
        now: () => now,
      );
      await scheduler.save(
        UploadSchedule(
          name: '备份素材',
          sourcePath: source.path,
          destination: _destination,
          hour: 10,
          minute: 0,
        ),
      );
      await scheduler.poll();
      expect(await history.uploadScheduleRuns(), isEmpty);
      now = DateTime(2026, 12, 3, 10, 0, 15);
      await Future.wait([scheduler.poll(), scheduler.poll()]);
      await scheduler.poll();
      final run = await _completeRun(history);
      expect(run.name, '备份素材');
      expect(run.manual, isFalse);
      expect(run.completed, 1);
      expect(run.skipped, 1);
      expect(client.uploaded, ['backups/art/new.bin']);
      expect(await history.uploadScheduleRuns(), hasLength(1));
      final children = await history.page(parentId: run.transferId);
      expect(
        children.map((child) => child.state),
        unorderedEquals(['complete', 'skipped']),
      );
      await history.clear(id: run.transferId);
      expect(await history.find(run.transferId), isNull);
      scheduler.dispose();
      queue.dispose();
      history.dispose();

      final reopened = TransferHistory(path);
      addTearDown(reopened.dispose);
      final stored = (await reopened.uploadSchedules()).single;
      final record = (await reopened.uploadScheduleRuns()).single;
      expect(stored.lastSlot, '2026-12-03');
      expect(record.completed, 1);
      expect(record.skipped, 1);
      expect(
        await reopened.claimUploadSchedule(stored, now, slot: '2026-12-03'),
        isNull,
      );
    },
  );

  test(
    'does not catch up after exit and records unavailable login on manual run',
    () async {
      final source = await File(p.join(temporary.path, 'file.bin'))
          .writeAsBytes([1]);
      final history = TransferHistory(p.join(temporary.path, 'missed.sqlite3'));
      addTearDown(history.dispose);
      final queue = TransferQueue(history: history);
      addTearDown(queue.dispose);
      var now = DateTime(2026, 12, 3, 8, 0, 8);
      final scheduler = UploadScheduler(
        history,
        queue,
        (_) => throw StateError('missing credentials'),
        now: () => now,
      );
      addTearDown(scheduler.dispose);
      await scheduler.save(
        UploadSchedule(
          name: '每日备份',
          sourcePath: source.path,
          destination: _destination,
          hour: 8,
          minute: 0,
        ),
      );
      await scheduler.poll();
      expect(await history.uploadScheduleRuns(), isEmpty);
      now = DateTime(2026, 12, 3, 13);
      await scheduler.poll();
      expect(await history.uploadScheduleRuns(), isEmpty);
      expect(await scheduler.runNow(scheduler.schedules.single), isTrue);
      final run = (await history.uploadScheduleRuns()).single;
      expect(run.manual, isTrue);
      expect(run.state, 'waitingForLogin');
      expect(queue.entries, isEmpty);
    },
  );

  test('skips disabled policies and preserves run records when the policy is deleted', () async {
    final source = await File(p.join(temporary.path, 'file.bin'))
        .writeAsBytes([1]);
    final history = TransferHistory(p.join(temporary.path, 'policy.sqlite3'));
    addTearDown(history.dispose);
    final queue = TransferQueue(history: history);
    addTearDown(queue.dispose);
    var now = DateTime(2026, 12, 3, 11, 59);
    final client = _Client();
    final scheduler = UploadScheduler(
      history,
      queue,
      (_) => client,
      now: () => now,
    );
    addTearDown(scheduler.dispose);
    await scheduler.save(
      UploadSchedule(
        name: '定时归档',
        sourcePath: source.path,
        destination: _destination,
        hour: 12,
        minute: 0,
        enabled: false,
      ),
    );
    now = DateTime(2026, 12, 3, 12, 0, 10);
    await scheduler.poll();
    expect(await history.uploadScheduleRuns(), isEmpty);
    final policy = scheduler.schedules.single;
    expect(await scheduler.runNow(policy), isTrue);
    expect((await _completeRun(history)).manual, isTrue);
    await scheduler.remove(policy);
    expect(await history.uploadSchedules(), isEmpty);
    expect((await history.uploadScheduleRuns()).single.name, '定时归档');
  });
  test('does not submit another policy after the same polling pass misses its minute', () async {
    final source = await File(p.join(temporary.path, 'file.bin'))
        .writeAsBytes([1]);
    final history = TransferHistory(p.join(temporary.path, 'window.sqlite3'));
    addTearDown(history.dispose);
    final queue = TransferQueue(history: history);
    addTearDown(queue.dispose);
    var now = DateTime(2026, 12, 3, 9, 59);
    final scheduler = UploadScheduler(history, queue, (_) {
      now = DateTime(2026, 12, 3, 10, 1);
      throw StateError('missing credentials');
    }, now: () => now);
    addTearDown(scheduler.dispose);
    for (final name in ['first', 'second']) {
      await scheduler.save(
        UploadSchedule(
          name: name,
          sourcePath: source.path,
          destination: _destination,
          hour: 10,
          minute: 0,
        ),
      );
    }
    now = DateTime(2026, 12, 3, 10, 0, 59);
    await scheduler.poll();
    expect((await history.uploadScheduleRuns()).map((run) => run.name), [
      'first',
    ]);
  });
}
