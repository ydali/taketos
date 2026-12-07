import 'models.dart';

class UploadSchedule {
  const UploadSchedule({
    this.id,
    required this.name,
    required this.sourcePath,
    required this.destination,
    required this.hour,
    required this.minute,
    this.enabled = true,
    this.updatedAt = 0,
    this.lastSlot,
  });

  final int? id;
  final String name;
  final String sourcePath;
  final FavoritePath destination;
  final int hour;
  final int minute;
  final bool enabled;
  final int updatedAt;
  final String? lastSlot;

  UploadSchedule withEnabled(bool value) => UploadSchedule(
    id: id,
    name: name,
    sourcePath: sourcePath,
    destination: destination,
    hour: hour,
    minute: minute,
    enabled: value,
    updatedAt: updatedAt,
    lastSlot: lastSlot,
  );

  DateTime at(DateTime date) =>
      DateTime(date.year, date.month, date.day, hour, minute);

  Map<String, Object?> toJson() => {
    'name': name,
    'source': sourcePath,
    'destination': destination.toJson(),
    'hour': hour,
    'minute': minute,
  };

  factory UploadSchedule.fromJson(
    Map<String, dynamic> json, {
    required int id,
    required bool enabled,
    required int updatedAt,
    String? lastSlot,
  }) => UploadSchedule(
    id: id,
    name: json['name'] as String,
    sourcePath: json['source'] as String,
    destination: FavoritePath.fromJson(
      json['destination'] as Map<String, dynamic>,
    ),
    hour: json['hour'] as int,
    minute: json['minute'] as int,
    enabled: enabled,
    updatedAt: updatedAt,
    lastSlot: lastSlot,
  );
}

class UploadScheduleRun {
  const UploadScheduleRun(this._row);
  final Map<String, Object?> _row;

  int get id => _row['id'] as int;
  String get name => _row['policy_name'] as String;
  bool get manual => _row['slot'] == null;
  String get state => _row['state'] as String;
  String? get detail => _row['detail'] as String?;
  int get completed => _row['completed'] as int;
  int get skipped => _row['skipped'] as int;
  int get failed => _row['failed'] as int;
  DateTime get startedAt =>
      DateTime.fromMillisecondsSinceEpoch(_row['started_at'] as int);
  bool get hasTransfer => _row['has_transfer'] == 1;
  String get transferId => 'scheduled-upload-$id';
  String get statusLabel => switch (state) {
    'starting' || 'queued' => '等待',
    'scanning' || 'preparing' => '准备中',
    'connecting' || 'running' || 'committing' => '上传中',
    'pausing' || 'paused' => '已暂停',
    'cancelling' || 'cancelled' => '已取消',
    'skipped' => '已跳过',
    'complete' => '已完成',
    'waitingForLogin' => '等待登录',
    'interrupted' => '已中断',
    'unknown' => '待确认',
    _ => '失败',
  };
}
