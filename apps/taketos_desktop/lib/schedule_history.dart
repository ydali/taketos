part of 'transfer_history.dart';

extension UploadScheduleHistory on TransferHistory {
  Future<List<UploadSchedule>> uploadSchedules() async {
    await _ready;
    final rows = await _request(_Operation.schedules);
    return rows
        .map(
          (row) => UploadSchedule.fromJson(
            jsonDecode(row['config'] as String) as Map<String, dynamic>,
            id: row['id'] as int,
            enabled: row['enabled'] == 1,
            updatedAt: row['updated_at'] as int,
            lastSlot: row['last_slot'] as String?,
          ),
        )
        .toList();
  }

  Future<void> saveUploadSchedule(
    UploadSchedule schedule,
    DateTime updatedAt,
  ) => _updateSchedule(_Operation.saveSchedule, {
    'id': schedule.id,
    'config': jsonEncode(schedule.toJson()),
    'enabled': schedule.enabled ? 1 : 0,
    'updated_at': updatedAt.millisecondsSinceEpoch,
  });

  Future<void> persistScheduledTransfer(TransferRecord record) async {
    await _ready;
    await _request(_Operation.write, batch: [record._values]);
    _notifyHistoryChanged();
  }

  Future<void> removeUploadSchedule(int id) =>
      _updateSchedule(_Operation.removeSchedule, {'id': id});

  Future<UploadScheduleRun?> claimUploadSchedule(
    UploadSchedule schedule,
    DateTime startedAt, {
    String? slot,
  }) async {
    await _ready;
    final rows = await _request(
      _Operation.claimScheduleRun,
      batch: [
        {
          'policy_id': schedule.id,
          'revision': schedule.updatedAt,
          'slot': slot,
          'started_at': startedAt.millisecondsSinceEpoch,
        },
      ],
    );
    if (rows.isNotEmpty) _notifyHistoryChanged();
    return rows.isEmpty ? null : UploadScheduleRun(rows.single);
  }

  Future<void> finishUploadSchedule(int id, String state, String? detail) =>
      _updateSchedule(_Operation.finishScheduleRun, {
        'id': id,
        'state': state,
        'detail': detail,
      });

  Future<List<UploadScheduleRun>> uploadScheduleRuns({
    int offset = 0,
    int limit = 50,
  }) async {
    await _ready;
    final rows = await _request(
      _Operation.scheduleRuns,
      offset: offset,
      limit: limit,
    );
    return rows.map(UploadScheduleRun.new).toList();
  }

  Future<void> _updateSchedule(
    _Operation operation,
    Map<String, Object?> data,
  ) async {
    await _ready;
    await _request(operation, batch: [data]);
    _notifyHistoryChanged();
  }
}

void _initializeSchedules(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS upload_schedules (
      id INTEGER PRIMARY KEY AUTOINCREMENT, config TEXT NOT NULL,
      enabled INTEGER NOT NULL, updated_at INTEGER NOT NULL
    ) STRICT;
    CREATE TABLE IF NOT EXISTS upload_schedule_runs (
      id INTEGER PRIMARY KEY AUTOINCREMENT, policy_id INTEGER NOT NULL,
      policy_name TEXT NOT NULL, slot TEXT, started_at INTEGER NOT NULL,
      transfer_id TEXT UNIQUE, state TEXT NOT NULL, detail TEXT,
      completed INTEGER NOT NULL DEFAULT 0, skipped INTEGER NOT NULL DEFAULT 0,
      failed INTEGER NOT NULL DEFAULT 0, UNIQUE(policy_id, slot)
    ) STRICT;
    CREATE INDEX IF NOT EXISTS upload_run_active ON upload_schedule_runs(policy_id, state);
  ''');
  for (final action in ['INSERT', 'UPDATE']) {
    db.execute('''
      CREATE TRIGGER IF NOT EXISTS schedule_transfer_$action
      AFTER $action ON transfer_records
      WHEN NEW.parent_id IS NULL AND NEW.scheduled = 1
      BEGIN
        UPDATE upload_schedule_runs
        SET state=NEW.state, detail=NEW.detail,
            completed=COALESCE(NEW.completed, NEW.state='complete'),
            skipped=COALESCE(NEW.skipped, NEW.state='skipped'),
            failed=COALESCE(NEW.failed, NEW.state IN ('failed','sourceChanged','uploadExpired','unknown','conflict'))
        WHERE transfer_id=NEW.id;
      END;
    ''');
  }
  db.execute(
    "UPDATE upload_schedule_runs SET state='interrupted' WHERE state='starting'",
  );
}

List<Map<String, Object?>> _scheduleDatabase(
  Database db,
  _Operation operation,
  Map<String, Object?>? data,
  int offset,
  int limit,
) {
  switch (operation) {
    case _Operation.schedules:
      return [
        for (final row in db.select('''
          SELECT *, (
            SELECT max(slot) FROM upload_schedule_runs WHERE policy_id=upload_schedules.id
          ) AS last_slot
          FROM upload_schedules ORDER BY id
        '''))
          Map<String, Object?>.of(row),
      ];
    case _Operation.saveSchedule:
      final payload = data!;
      db.execute(
        '''
        INSERT INTO upload_schedules(id,config,enabled,updated_at) VALUES (?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET
          config=excluded.config, enabled=excluded.enabled, updated_at=excluded.updated_at
      ''',
        [
          payload['id'],
          payload['config'],
          payload['enabled'],
          payload['updated_at'],
        ],
      );
    case _Operation.removeSchedule:
      db.execute('DELETE FROM upload_schedules WHERE id=?', [data!['id']]);
    case _Operation.claimScheduleRun:
      final slot = data!['slot'];
      db.execute('BEGIN IMMEDIATE');
      try {
        db.execute(
          '''
          INSERT OR IGNORE INTO upload_schedule_runs(policy_id,policy_name,slot,started_at,state)
          SELECT id,json_extract(config,'\$.name'),?,?,'starting'
          FROM upload_schedules WHERE id=? AND updated_at=? AND (? IS NULL OR enabled=1)
          AND NOT EXISTS (
            SELECT 1 FROM upload_schedule_runs
            WHERE policy_id=upload_schedules.id AND (
              state NOT IN ($_terminal) OR
              (state IN ('paused','waitingForLogin') AND EXISTS (
                SELECT 1 FROM transfer_records WHERE id=upload_schedule_runs.transfer_id
              )) OR
              (state IN ('interrupted','unknown') AND EXISTS (
                SELECT 1 FROM transfer_records
                WHERE (id=upload_schedule_runs.transfer_id OR parent_id=upload_schedule_runs.transfer_id)
                AND upload_state IS NOT NULL
              ))
            )
          )
        ''',
          [slot, data['started_at'], data['policy_id'], data['revision'], slot],
        );
        final inserted = db.updatedRows == 1;
        final id = db.lastInsertRowId;
        if (inserted) {
          db.execute(
            'UPDATE upload_schedule_runs SET transfer_id=? WHERE id=?',
            ['scheduled-upload-$id', id],
          );
        }
        db.execute('COMMIT');
        return inserted
            ? [
                Map<String, Object?>.of(
                  db.select('SELECT * FROM upload_schedule_runs WHERE id=?', [
                    id,
                  ]).single,
                ),
              ]
            : const [];
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    case _Operation.finishScheduleRun:
      db.execute(
        '''
        UPDATE upload_schedule_runs SET state=?, detail=?
        WHERE id=? AND state='starting'
      ''',
        [data!['state'], data['detail'], data['id']],
      );
    case _Operation.scheduleRuns:
      return [
        for (final row in db.select(
          '''
          SELECT *, EXISTS(
            SELECT 1 FROM transfer_records WHERE id=upload_schedule_runs.transfer_id
          ) AS has_transfer
          FROM upload_schedule_runs ORDER BY id DESC LIMIT ? OFFSET ?
          ''',
          [limit, offset],
        ))
          Map<String, Object?>.of(row),
      ];
    default:
      throw ArgumentError.value(operation);
  }
  return const [];
}
