part of 'dialogs.dart';

Future<String?> showUploadSchedules(
  BuildContext context,
  UploadScheduler scheduler,
  FavoritePath? destination,
) => showDialog<String>(
  context: context,
  barrierColor: _dialogBarrier,
  builder: (context) =>
      _ScheduleDialog(scheduler: scheduler, destination: destination),
);

class _ScheduleDialog extends StatefulWidget {
  const _ScheduleDialog({required this.scheduler, this.destination});
  final UploadScheduler scheduler;
  final FavoritePath? destination;

  @override
  State<_ScheduleDialog> createState() => _ScheduleDialogState();
}

class _ScheduleDialogState extends State<_ScheduleDialog> {
  UploadScheduler get scheduler => widget.scheduler;
  bool _showRuns = false;
  bool _busy = false;
  String? _error;
  int _limit = 50;
  Timer? _refresh;
  Future<List<UploadScheduleRun>>? _runs;

  @override
  void initState() {
    super.initState();
    scheduler.history.addListener(_historyChanged);
  }

  @override
  void dispose() {
    scheduler.history.removeListener(_historyChanged);
    _refresh?.cancel();
    super.dispose();
  }

  void _historyChanged() {
    if (!_showRuns) return;
    _refresh ??= Timer(const Duration(milliseconds: 250), () {
      _refresh = null;
      if (mounted && _showRuns) _loadRuns();
    });
  }

  void _loadRuns() => setState(() {
    _runs = scheduler.history.uploadScheduleRuns(limit: _limit + 1);
  });

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = describeError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([UploadSchedule? schedule]) async {
    final destination = schedule?.destination ?? widget.destination;
    if (destination == null) return;
    await showDialog<void>(
      context: context,
      barrierColor: _dialogBarrier,
      builder: (context) => _EditUploadSchedule(
        destination: destination,
        original: schedule,
        onSave: scheduler.save,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _WorkspaceDialog(
    id: 'upload-schedules',
    title: '定时上传',
    width: 740,
    body: Padding(
      padding: _dialogBodyPadding,
      child: SizedBox(
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('上传策略')),
                    ButtonSegment(value: true, label: Text('运行记录')),
                  ],
                  selected: {_showRuns},
                  showSelectedIcon: false,
                  style: desktopSegmentedStyle(context),
                  onSelectionChanged: (values) {
                    if (values.single) {
                      _showRuns = true;
                      _loadRuns();
                    } else {
                      setState(() => _showRuns = false);
                    }
                  },
                ),
                if (!_showRuns)
                  FilledButton.tonalIcon(
                    onPressed: _busy || widget.destination == null
                        ? null
                        : () => _edit(),
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('新建策略'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (!_showRuns)
              _dialogMessage(context, '按本地时间运行。托盘驻留时会触发，错过的时段会跳过。'),
            if (_error case final error?)
              _dialogMessage(context, error, error: true),
            const SizedBox(height: 6),
            Expanded(
              child: _showRuns
                  ? _runList()
                  : ListenableBuilder(
                      listenable: scheduler,
                      builder: (_, _) => _policies(),
                    ),
            ),
          ],
        ),
      ),
    ),
    footer: _dialogFooter([
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ]),
  );

  Widget _policies() {
    if (scheduler.error case final error?) {
      return ListTile(
        title: Text(describeError(error)),
        trailing: TextButton(
          onPressed: () => _perform(scheduler.refresh),
          child: const Text('重试'),
        ),
      );
    }
    if (scheduler.schedules.isEmpty) {
      return Center(
        child: Text(widget.destination == null ? '打开目标桶后可新建策略。' : '暂无上传策略'),
      );
    }
    return ListView.separated(
      itemCount: scheduler.schedules.length,
      separatorBuilder: (context, _) => _dialogRule(context),
      itemBuilder: (context, index) {
        final schedule = scheduler.schedules[index];
        final next = scheduler.nextRun(schedule);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            schedule.name,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          subtitle: _dialogMessage(
            context,
            '${schedule.sourcePath}\n${schedule.destination.address}\n'
            '每天 ${_scheduleClock(schedule.hour, schedule.minute)} · '
            '${next == null ? '已停用' : '下次 ${_scheduleDate(next)}'}',
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _dialogCheckOption(
                context,
                '启用',
                schedule.enabled,
                _busy
                    ? null
                    : (value) =>
                          _perform(() => scheduler.setEnabled(schedule, value)),
              ),
              MenuAnchor(
                alignmentOffset: const Offset(0, 5),
                style: desktopMenuStyle(
                  context,
                  alignment: AlignmentDirectional.bottomEnd,
                ),
                menuChildren: [
                  MenuItemButton(
                    onPressed: _busy
                        ? null
                        : () => _perform(() async {
                            if (!await scheduler.runNow(schedule)) {
                              throw StateError('已有未结束的任务，或策略已变更。');
                            }
                            if (mounted) {
                              _showRuns = true;
                              _loadRuns();
                            }
                          }),
                    style: desktopMenuItemStyle(context),
                    leadingIcon: const Icon(
                      Icons.play_arrow_outlined,
                      size: 16,
                    ),
                    child: const Text('立即运行'),
                  ),
                  MenuItemButton(
                    onPressed: _busy ? null : () => _edit(schedule),
                    style: desktopMenuItemStyle(context),
                    leadingIcon: const Icon(Icons.edit_outlined, size: 16),
                    child: const Text('编辑'),
                  ),
                  MenuItemButton(
                    onPressed: _busy
                        ? null
                        : () => _perform(() async {
                            if (await confirm(
                              context,
                              '删除此策略？',
                              '已有的运行记录会保留。',
                              '删除',
                            )) {
                              await scheduler.remove(schedule);
                            }
                          }),
                    style: desktopMenuItemStyle(context),
                    leadingIcon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 16,
                    ),
                    child: const Text('删除策略'),
                  ),
                ],
                builder: (_, menu, _) => IconButton(
                  tooltip: '策略操作',
                  icon: const Icon(Icons.more_horiz_rounded, size: 18),
                  onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _runList() => FutureBuilder<List<UploadScheduleRun>>(
    future: _runs,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(child: Text(describeError(snapshot.error!)));
      }
      final runs = snapshot.data;
      if (runs == null) return const Center(child: CircularProgressIndicator());
      if (runs.isEmpty) return const Center(child: Text('暂无运行记录'));
      final count = runs.length > _limit ? _limit : runs.length;
      return ListView.builder(
        itemCount: count + (runs.length > count ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == count) {
            return TextButton(
              onPressed: () {
                _limit += 50;
                _loadRuns();
              },
              child: const Text('加载更多'),
            );
          }
          final run = runs[index];
          return ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              run.name,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            subtitle: _dialogMessage(
              context,
              '${_scheduleDate(run.startedAt)} · ${run.manual ? '手动' : '定时'} · ${run.statusLabel}'
              ' · 完成 ${run.completed} · 跳过 ${run.skipped} · 失败 ${run.failed}'
              '${run.detail == null ? '' : '\n${run.detail}'}',
            ),
            trailing: run.hasTransfer
                ? TextButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.pop(context, run.transferId),
                    child: const Text('查看传输'),
                  )
                : null,
          );
        },
      );
    },
  );
}

class _EditUploadSchedule extends StatefulWidget {
  const _EditUploadSchedule({
    required this.destination,
    required this.onSave,
    this.original,
  });
  final FavoritePath destination;
  final UploadSchedule? original;
  final Future<void> Function(UploadSchedule) onSave;

  @override
  State<_EditUploadSchedule> createState() => _EditUploadScheduleState();
}

class _EditUploadScheduleState extends State<_EditUploadSchedule> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.original?.name);
  late final _target = TextEditingController(text: widget.destination.address);
  late final _time = TextEditingController(
    text: widget.original == null
        ? '09:00'
        : _scheduleClock(widget.original!.hour, widget.original!.minute),
  );
  late String? _source = widget.original?.sourcePath;
  bool _choosing = false;
  bool _missingSource = false;
  bool _saving = false;
  String? _error;
  bool get _busy => _choosing || _saving;
  static final _timePattern = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$');

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    _time.dispose();
    super.dispose();
  }

  Future<void> _pick(bool folder) async {
    if (_busy) return;
    setState(() {
      _choosing = true;
      _error = null;
    });
    try {
      final selected = folder
          ? await getDirectoryPath()
          : (await openFile())?.path;
      if (selected != null && mounted) {
        setState(() {
          _source = selected;
          _missingSource = false;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = describeError(error));
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  FavoritePath _parseTarget(String input) {
    final address = parseTosAddress(input);
    final target = widget.destination.target;
    final prefix = address.key.isEmpty || address.key.endsWith('/')
        ? address.key
        : '${address.key}/';
    if (address.bucket != target.bucket || !target.includes(prefix)) {
      throw const FormatException('请填写当前存储连接授权范围内的目标目录。');
    }
    return FavoritePath(target, prefix);
  }

  Future<void> _save() async {
    if (_busy) return;
    final valid = _form.currentState!.validate();
    if (_source == null) setState(() => _missingSource = true);
    if (!valid || _source == null) return;
    final clock = _timePattern.firstMatch(_time.text.trim())!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(
        UploadSchedule(
          id: widget.original?.id,
          name: _name.text,
          sourcePath: _source!,
          destination: _parseTarget(_target.text),
          hour: int.parse(clock[1]!),
          minute: int.parse(clock[2]!),
          enabled: widget.original?.enabled ?? true,
        ),
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _error = describeError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => _WorkspaceDialog(
    id: 'edit-upload-schedule',
    closeEnabled: !_saving,
    title: widget.original == null ? '新建上传策略' : '编辑上传策略',
    width: 510,
    body: SingleChildScrollView(
      padding: _dialogBodyPadding,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _dialogTextBox(
              context,
              '策略名称',
              _name,
              autofocus: true,
              enabled: !_saving,
              validate: (value) => value!.trim().isEmpty ? '请填写名称。' : null,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _pick(false),
                  child: const Text('选择文件'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _pick(true),
                  child: const Text('选择目录'),
                ),
              ],
            ),
            SelectableText(_source ?? '请选择上传源。'),
            if (_missingSource)
              Text(
                '请选择一个文件或目录。',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            const SizedBox(height: 12),
            _dialogTextBox(
              context,
              '目标 TOS 目录',
              _target,
              enabled: !_saving,
              validate: (value) {
                try {
                  _parseTarget(value ?? '');
                  return null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
            ),
            const SizedBox(height: 12),
            _dialogTextBox(
              context,
              '每天运行时间',
              _time,
              hint: 'HH:mm',
              enabled: !_saving,
              validate: (value) => _timePattern.hasMatch(value!.trim())
                  ? null
                  : '请输入 00:00 至 23:59。',
            ),
            const SizedBox(height: 12),
            _dialogMessage(context, '只上传目标中缺少的对象，已有同名文件会跳过。'),
            if (_error case final error?) ...[
              const SizedBox(height: 8),
              _dialogMessage(context, error, error: true),
            ],
          ],
        ),
      ),
    ),
    footer: _dialogFooter([
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      const SizedBox(width: 8),
      FilledButton(
        onPressed: _busy ? null : _save,
        child: Text(_saving ? '保存中…' : '保存'),
      ),
    ]),
  );
}

String _scheduleClock(int hour, int minute) =>
    '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

String _scheduleDate(DateTime time) =>
    '${time.month} 月 ${time.day} 日 ${_scheduleClock(time.hour, time.minute)}';
