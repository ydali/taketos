import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'schedule_models.dart';

part 'schedule_history.dart';

class TransferRecord {
  TransferRecord(Map<String, Object?> values)
    : _values = Map.unmodifiable(values);

  final Map<String, Object?> _values;
  String get id => _values['id'] as String;
  String? get parentId => _values['parent_id'] as String?;
  String get kind => _values['kind'] as String;
  String get address => _values['address'] as String;
  Map<String, dynamic> get target =>
      jsonDecode(_values['target'] as String) as Map<String, dynamic>;
  String get objectKey => _values['object_key'] as String;
  int get createdAt => _values['created_at'] as int;
  String get etag => _values['etag'] as String? ?? '';
  String get versionId => _values['version_id'] as String? ?? '';
  int get checkpoint => _values['checkpoint'] as int? ?? 0;
  String? get publishPath => _values['publish_path'] as String?;
  String? get publishHash => _values['publish_hash'] as String?;
  String? get folderStage => _values['folder_stage'] as String?;
  int get discovered => _values['discovered'] as int? ?? 0;
  String get state => _values['state'] as String;
  String get localPath => _values['local_path'] as String;
  String? get savedPath => _values['saved_path'] as String?;
  String? get detail => _values['detail'] as String?;
  int get bytes => _values['bytes'] as int;
  int? get total => _values['total'] as int?;
  int get skipped => _values['skipped'] as int? ?? 0;
  bool get scheduled => _values['scheduled'] == 1;
  int get completed => _values['completed'] as int? ?? 0;
  int get failed => _values['failed'] as int? ?? 0;
  int get cancelled => _values['cancelled'] as int? ?? 0;
  int get childCount => _values['child_count'] as int? ?? 0;
  DateTime get updatedAt =>
      DateTime.fromMillisecondsSinceEpoch(_values['updated_at'] as int);

  Map<String, dynamic>? get uploadState {
    final value = _values['upload_state'] as String?;
    return value == null ? null : jsonDecode(value) as Map<String, dynamic>;
  }

  bool get isUploadFolder => kind == 'uploadFolder';
  bool get isUpload => kind == 'upload' || isUploadFolder;
  bool get canClear =>
      state == 'complete' ||
      state == 'cancelled' ||
      state == 'skipped' ||
      (kind == 'upload' && uploadState == null);
  bool get canCheckUpload => isUpload && uploadState?['commit'] == true;
  bool get mustRestartUpload =>
      isUpload && (state == 'sourceChanged' || state == 'uploadExpired');
  bool get isFolder => kind == 'folder' || isUploadFolder;
  bool get canResume =>
      (canCheckUpload && state == 'unknown') ||
      const {
        'failed',
        'interrupted',
        'paused',
        'waitingForLogin',
        'sourceChanged',
        'uploadExpired',
      }.contains(state) ||
      (isUpload && uploadState != null && state == 'conflict');

  TransferRecord withStatus(String state, String? detail) => TransferRecord({
    ..._values,
    'state': state,
    'detail': detail,
    if (state == 'cancelled') 'upload_state': null,
    'updated_at': DateTime.now().millisecondsSinceEpoch,
  });
  String get statusLabel => switch (state) {
    'complete' => '已完成',
    'skipped' => '已跳过',
    'failed' => '失败',
    'cancelled' => '已取消',
    'conflict' => '同名文件',
    'unknown' => '结果待确认',
    'interrupted' => '上次中断',
    'paused' => '已暂停',
    'pausing' => '正在暂停',
    'waitingForLogin' => '等待登录',
    'sourceChanged' => isUpload ? '源文件已变化' : '源对象已变化',
    'uploadExpired' => '上传会话已失效',
    'scanning' => '正在扫描',
    'preparing' => '正在准备',
    'connecting' => '正在连接',
    'running' => '传输中',
    'committing' => '正在提交',
    'cancelling' => '正在取消',
    _ => '等待',
  };
}

const _columns = [
  'id',
  'parent_id',
  'kind',
  'address',
  'target',
  'object_key',
  'state',
  'local_path',
  'saved_path',
  'detail',
  'bytes',
  'total',
  'discovered',
  'completed',
  'failed',
  'cancelled',
  'child_count',
  'created_at',
  'updated_at',
  'etag',
  'version_id',
  'checkpoint',
  'publish_path',
  'publish_hash',
  'folder_stage',
  'upload_state',
  'scheduled',
  'skipped',
];
const _terminal =
    "'complete','failed','cancelled','conflict','unknown','interrupted','paused','waitingForLogin','sourceChanged','uploadExpired','skipped'";

enum _Operation {
  initialize,
  write,
  page,
  find,
  clear,
  schedules,
  saveSchedule,
  removeSchedule,
  claimScheduleRun,
  finishScheduleRun,
  scheduleRuns,
}

class TransferHistory extends ChangeNotifier {
  TransferHistory(this.path) {
    _ready = _request(_Operation.initialize);
    unawaited(_ready.then<void>((_) {}, onError: _showError));
  }

  final String path;
  final _pending = <String, Map<String, Object?>>{};
  Future<void> _operations = Future<void>.value();
  late final Future<List<Map<String, Object?>>> _ready;
  Timer? _timer;
  Future<void>? _flushing;
  bool _disposed = false;
  Object? error;

  void record(Iterable<TransferRecord> records) {
    if (_disposed) return;
    for (final record in records) {
      _pending[record.id] = record._values;
    }
    if (_pending.isEmpty || _disposed) return;
    _timer ??= Timer(
      const Duration(milliseconds: 200),
      () => unawaited(flush()),
    );
  }

  Future<void> flush() async {
    do {
      _timer?.cancel();
      _timer = null;
      await (_flushing ??= _drain().whenComplete(() => _flushing = null));
      // A record can arrive while the previous flush awaits another DB operation.
    } while (_pending.isNotEmpty && error == null);
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final batch = List<Map<String, Object?>>.of(_pending.values);
      _pending.clear();
      try {
        await _ready;
        await _request(_Operation.write, batch: batch);
        error = null;
        _notifyHistoryChanged();
      } catch (e) {
        for (final row in batch) {
          _pending.putIfAbsent(row['id'] as String, () => row);
        }
        _showError(e);
        return;
      }
    }
    await _operations;
  }

  Future<List<TransferRecord>> page({
    String? parentId,
    int offset = 0,
    int limit = 50,
  }) async {
    await _ready;
    final rows = await _request(
      _Operation.page,
      id: parentId,
      offset: offset,
      limit: limit,
    );
    return rows.map(TransferRecord.new).toList();
  }

  Future<TransferRecord?> find(String id) async {
    await _ready;
    final rows = await _request(_Operation.find, id: id);
    return rows.isEmpty ? null : TransferRecord(rows.single);
  }

  Future<void> clear({String? id}) async {
    await flush();
    await _ready;
    if (error case final failure?) throw failure;
    await _request(_Operation.clear, id: id);
    _notifyHistoryChanged();
  }

  void _notifyHistoryChanged() {
    if (!_disposed) notifyListeners();
  }

  void _showError(Object failure) {
    if (error?.toString() == failure.toString()) return;
    error = failure;
    _notifyHistoryChanged();
  }

  Future<List<Map<String, Object?>>> _request(
    _Operation operation, {
    List<Map<String, Object?>> batch = const [],
    String? id,
    int offset = 0,
    int limit = 50,
  }) {
    final current = _operations.then(
      (_) => _inWorker(path, operation, batch, id, offset, limit),
    );
    _operations = current.then<void>((_) {}, onError: (Object _) {});
    return current;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flush());
    super.dispose();
  }
}

Future<List<Map<String, Object?>>> _inWorker(
  String path,
  _Operation operation,
  List<Map<String, Object?>> batch,
  String? id,
  int offset,
  int limit,
) => Isolate.run(() => _database(path, operation, batch, id, offset, limit));

List<Map<String, Object?>> _database(
  String path,
  _Operation operation,
  List<Map<String, Object?>> batch,
  String? id,
  int offset,
  int limit,
) {
  if (operation == _Operation.initialize) {
    Directory(p.dirname(path)).createSync(recursive: true);
  }
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout=5000');
    db.execute('PRAGMA foreign_keys=ON');
    switch (operation) {
      case _Operation.initialize:
        db.execute('PRAGMA journal_mode=WAL');
        final version =
            db.select('PRAGMA user_version').single['user_version'] as int;
        if (version > 4) throw StateError('传输记录来自更新版本的 TakeTOS。');
        db.execute('''
          CREATE TABLE IF NOT EXISTS transfer_records (
            id TEXT PRIMARY KEY, parent_id TEXT REFERENCES transfer_records(id) ON DELETE CASCADE,
            kind TEXT NOT NULL, address TEXT NOT NULL, target TEXT NOT NULL,
            object_key TEXT NOT NULL, state TEXT NOT NULL, local_path TEXT NOT NULL,
            saved_path TEXT, detail TEXT, bytes INTEGER NOT NULL, total INTEGER,
            discovered INTEGER, completed INTEGER, failed INTEGER, cancelled INTEGER, child_count INTEGER,
            created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
          ) STRICT;
          CREATE INDEX IF NOT EXISTS transfer_parent_order
            ON transfer_records(parent_id, created_at, id);
        ''');
        if (version < 2) {
          db.execute('BEGIN IMMEDIATE');
          try {
            db.execute('''
              ALTER TABLE transfer_records ADD COLUMN etag TEXT;
              ALTER TABLE transfer_records ADD COLUMN version_id TEXT;
              ALTER TABLE transfer_records ADD COLUMN checkpoint INTEGER;
              ALTER TABLE transfer_records ADD COLUMN publish_path TEXT;
              ALTER TABLE transfer_records ADD COLUMN publish_hash TEXT;
              ALTER TABLE transfer_records ADD COLUMN folder_stage TEXT;
              PRAGMA user_version=2;
            ''');
            db.execute('COMMIT');
          } catch (_) {
            db.execute('ROLLBACK');
            rethrow;
          }
        }
        if (version < 3) {
          db.execute('BEGIN IMMEDIATE');
          try {
            db.execute('''
              ALTER TABLE transfer_records ADD COLUMN upload_state TEXT;
              PRAGMA user_version=3;
            ''');
            db.execute('COMMIT');
          } catch (_) {
            db.execute('ROLLBACK');
            rethrow;
          }
        }
        if (version < 4) {
          db.execute('BEGIN IMMEDIATE');
          try {
            db.execute('''
              ALTER TABLE transfer_records ADD COLUMN scheduled INTEGER;
              ALTER TABLE transfer_records ADD COLUMN skipped INTEGER;
              PRAGMA user_version=4;
            ''');
            db.execute('COMMIT');
          } catch (_) {
            db.execute('ROLLBACK');
            rethrow;
          }
        }
        _initializeSchedules(db);
        db.execute('''
          UPDATE transfer_records SET state = CASE
            WHEN kind='upload' AND state='committing' AND upload_state IS NULL
              THEN 'unknown'
            ELSE 'interrupted'
          END
          WHERE state NOT IN ($_terminal)
        ''');
      case _Operation.write:
        final update = _columns
            .skip(1)
            .map((name) => '$name=excluded.$name')
            .join(',');
        final placeholders = List.filled(_columns.length, '?').join(',');
        final names = _columns.join(',');
        final stmt = db.prepare(
          'INSERT INTO transfer_records ($names) VALUES ($placeholders) '
          'ON CONFLICT(id) DO UPDATE SET $update',
        );
        db.execute('BEGIN IMMEDIATE');
        try {
          for (final group in [false, true]) {
            for (final row in batch.where(
              (row) => (row['parent_id'] != null) == group,
            )) {
              stmt.execute([for (final name in _columns) row[name]]);
            }
          }
          db.execute('COMMIT');
        } catch (_) {
          db.execute('ROLLBACK');
          rethrow;
        } finally {
          stmt.close();
        }
      case _Operation.page:
        final condition = id == null
            ? 'parent_id IS NULL AND state IN ($_terminal)'
            : 'parent_id = ?';
        final order = id == null
            ? 'updated_at DESC, id DESC'
            : 'created_at, id';
        final names = _columns.join(',');
        final found = db.select(
          'SELECT $names FROM transfer_records WHERE $condition '
          'ORDER BY $order LIMIT ? OFFSET ?',
          [?id, limit, offset],
        );
        return [for (final row in found) Map<String, Object?>.of(row)];
      case _Operation.find:
        final found = db.select('SELECT * FROM transfer_records WHERE id=?', [
          id,
        ]);
        return [for (final row in found) Map<String, Object?>.of(row)];
      case _Operation.clear:
        final filter = id == null ? '' : ' AND id = ?';
        db.execute(
          'DELETE FROM transfer_records WHERE parent_id IS NULL AND state IN ($_terminal) '
          "AND ((kind='upload' AND upload_state IS NULL) OR state IN ('complete','cancelled','skipped'))$filter",
          [?id],
        );
      case _Operation.schedules:
      case _Operation.saveSchedule:
      case _Operation.removeSchedule:
      case _Operation.claimScheduleRun:
      case _Operation.finishScheduleRun:
      case _Operation.scheduleRuns:
        return _scheduleDatabase(
          db,
          operation,
          batch.firstOrNull,
          offset,
          limit,
        );
    }
    return const [];
  } finally {
    db.close();
  }
}
