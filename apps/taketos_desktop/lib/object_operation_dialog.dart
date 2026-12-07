part of 'dialogs.dart';

Future<void> showObjectOperation(
  BuildContext context,
  BrowserController browser,
  BrowserTab tab,
  List<ObjectRow> rows,
  ObjectOperation operation, {
  required ValueChanged<Future<void> Function()?> onRunning,
}) {
  final source = FavoritePath(tab.target, tab.prefix);
  final selected = List<ObjectRow>.unmodifiable(rows);
  return showDialog<void>(
    context: context,
    barrierColor: _dialogBarrier,
    barrierDismissible: false,
    builder: (context) => _ObjectOperationDialog(
      browser: browser,
      source: source,
      rows: selected,
      operation: operation,
      onRunning: onRunning,
    ),
  );
}

class _ObjectOperationDialog extends StatefulWidget {
  const _ObjectOperationDialog({
    required this.browser,
    required this.source,
    required this.rows,
    required this.operation,
    required this.onRunning,
  });

  final BrowserController browser;
  final FavoritePath source;
  final List<ObjectRow> rows;
  final ObjectOperation operation;
  final ValueChanged<Future<void> Function()?> onRunning;

  @override
  State<_ObjectOperationDialog> createState() => _ObjectOperationDialogState();
}

class _ObjectOperationDialogState extends State<_ObjectOperationDialog> {
  final _form = GlobalKey<FormState>();
  late final _locations = widget.browser.objectLocations(
    widget.source.target,
    widget.operation,
  );
  late final _renaming = widget.operation == ObjectOperation.rename;
  late final _includesFolders =
      widget.operation == ObjectOperation.copy &&
      widget.rows.any((row) => row.isFolder);
  late final _input = TextEditingController(
    text: _renaming
        ? widget.rows.single.nameAt(widget.source.prefix)
        : widget.source.address,
  );
  final _results = <({String name, ObjectOperationResult result})>[];
  final _counts = <ObjectOperationStatus, int>{};
  TosCancellation? _scanCancellation;
  String? _scanError;
  int _discovered = 0;
  int? _total;
  FavoritePath? _destination;
  String? _current;
  ObjectCopyProgress? _copyProgress;
  bool _running = false;
  bool _stop = false;

  @override
  void dispose() {
    _scanCancellation?.cancel();
    _input.dispose();
    super.dispose();
  }

  FavoritePath _parseDestination(String value) {
    final parsed = parseTosAddress(value);
    final prefix = parsed.key.isEmpty || parsed.key.endsWith('/')
        ? parsed.key
        : '${parsed.key}/';
    final match = _locations
        .where(
          (item) =>
              item.target.bucket == parsed.bucket &&
              item.target.includes(prefix),
        )
        .firstOrNull;
    if (match == null) throw const FormatException('请选择当前连接中的可用目标路径。');
    if (parsed.bucket == widget.source.target.bucket &&
        prefix == widget.source.prefix) {
      throw const FormatException('请选择另一个目录。');
    }
    final location = FavoritePath(match.target, prefix);
    if (_includesFolders &&
        isCopyIntoSelectedFolder(widget.source, widget.rows, location)) {
      throw const FormatException('请选择源目录及其子目录以外的位置。');
    }
    return location;
  }

  String? _validate(String? raw) {
    final value = raw ?? '';
    if (_renaming) {
      if (value.trim().isEmpty ||
          value == '.' ||
          value == '..' ||
          value.contains('/') ||
          value.contains(r'\')) {
        return '请输入有效的文件名。';
      }
      return value == widget.rows.single.nameAt(widget.source.prefix)
          ? '请输入新的文件名。'
          : null;
    }
    try {
      _parseDestination(value);
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  void _requestStop() {
    if (mounted && !_stop) {
      setState(() => _stop = true);
      _scanCancellation?.cancel();
    }
  }

  Future<void> _start() async {
    if (_running || !_form.currentState!.validate()) return;
    final destination = _renaming
        ? widget.source
        : _parseDestination(_input.text);
    final name = _renaming ? _input.text : null;
    setState(() {
      _destination = destination;
      _running = true;
      _total = _includesFolders ? null : widget.rows.length;
    });
    final completion = Completer<void>();
    widget.onRunning(() {
      _requestStop();
      return completion.future;
    });
    try {
      final plan = _includesFolders ? await _prepareCopy(destination) : null;
      if (_stop || !mounted || (_includesFolders && plan == null)) return;
      final total = plan?.length ?? widget.rows.length;
      setState(() => _total = total);
      for (var index = 0; index < total; index++) {
        if (_stop || !mounted) break;
        final item = plan?[index];
        final label =
            item?.label ?? widget.rows[index].nameAt(widget.source.prefix);
        setState(() => _current = label);
        bool shouldStop() => _stop || !mounted;
        void updateProgress(ObjectCopyProgress progress) {
          if (mounted) setState(() => _copyProgress = progress);
        }

        final result = item == null
            ? await widget.browser.operateOnObject(
                widget.operation,
                widget.source.target,
                widget.rows[index],
                destination,
                newName: name,
                shouldStopCopy: shouldStop,
                onCopyProgress: updateProgress,
              )
            : await widget.browser.copyPlannedObject(
                widget.source.target,
                destination.target,
                item,
                shouldStopCopy: shouldStop,
                onCopyProgress: updateProgress,
              );
        if (!mounted) return;
        setState(() {
          _copyProgress = null;
          _results.add((name: label, result: result));
          _counts.update(
            result.status,
            (count) => count + 1,
            ifAbsent: () => 1,
          );
        });
      }
      if (_results.any(
        (entry) => const {
          ObjectOperationStatus.complete,
          ObjectOperationStatus.unknown,
        }.contains(entry.result.status),
      )) {
        await widget.browser.refreshAfterObjectOperation(
          widget.source.target,
          widget.source.prefix,
          destination,
          widget.operation,
        );
      }
    } finally {
      widget.onRunning(null);
      completion.complete();
      if (mounted) setState(() => _running = false);
    }
  }

  Future<List<ObjectCopyItem>?> _prepareCopy(FavoritePath destination) async {
    final cancellation = TosCancellation();
    _scanCancellation = cancellation;
    try {
      return await widget.browser.planFolderCopy(
        widget.source,
        widget.rows,
        destination,
        cancellation: cancellation,
        onDiscovered: (count) {
          if (mounted) setState(() => _discovered = count);
        },
      );
    } on TosCancelled {
      return null;
    } catch (error) {
      if (mounted) setState(() => _scanError = describeError(error));
      return null;
    } finally {
      _scanCancellation = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final done = _destination != null;
    return PopScope(
      canPop: !_running,
      child: _WorkspaceDialog(
        id: 'object-operation',
        title: widget.operation.title,
        width: 512,
        closeEnabled: !_running,
        body: done ? _progress() : _configuration(),
        footer: _dialogFooter([
          if (_running)
            TextButton(
              onPressed: _stop || (_total != null && _results.length == _total)
                  ? null
                  : _requestStop,
              child: Text(
                _copyProgress?.committing == false ? '停止复制' : '停止剩余项目',
              ),
            )
          else if (done)
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            )
          else ...[
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton(onPressed: _start, child: Text(widget.operation.verb)),
          ],
        ]),
      ),
    );
  }

  Widget _configuration() {
    final locations = _locations
        .where((item) => item.address != widget.source.address)
        .toList();
    return SingleChildScrollView(
      padding: _dialogBodyPadding,
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_renaming) ...[
              Text(
                '${widget.rows.length} ${_includesFolders ? '项' : '个文件'} · ${widget.source.address}',
              ),
              const SizedBox(height: 12),
            ],
            _dialogTextBox(
              context,
              _renaming ? '新文件名' : '目标目录',
              _input,
              key: const Key('object-operation-input'),
              autofocus: true,
              validate: _validate,
              onSubmitted: (_) => _start(),
            ),
            if (!_renaming && locations.isNotEmpty) ...[
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: locations.length,
                  itemBuilder: (context, index) {
                    final location = locations[index];
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(7),
                      ),
                      leading: const Icon(Icons.folder_outlined, size: 17),
                      title: Text(
                        location.address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _input.text = location.address,
                      hoverColor: Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: 0.05),
                    );
                  },
                ),
              ),
            ],
            const SizedBox(height: 10),
            _dialogMessage(context, '遇到同名文件时跳过。'),
          ],
        ),
      ),
    );
  }

  Widget _progress() {
    final progress = _copyProgress;
    final total = _total;
    final summary = [
      for (final status in ObjectOperationStatus.values)
        if (_counts.containsKey(status)) '${status.label} ${_counts[status]} 项',
      if (!_running && total != null && _results.length < total)
        '未执行 ${total - _results.length} 项',
    ].join(' · ');
    return Padding(
      padding: _dialogBodyPadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectableText(_destination!.address),
          const SizedBox(height: 8),
          if (_running) ...[
            Text(
              total == null
                  ? '正在扫描源目录 · 已发现 $_discovered 项'
                  : '${_results.length} / $total · ${_current ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (progress != null)
              Text(
                _stop && !progress.committing
                    ? '正在停止分片复制…'
                    : progress.committing
                    ? 'TOS 正在合并分片…'
                    : '分片复制 · ${bytesLabel(progress.copied)} / ${bytesLabel(progress.total)}',
              )
            else if (_stop)
              const Text('等待当前项目结束…'),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              minHeight: 3,
              borderRadius: const BorderRadius.all(Radius.circular(2)),
              value: total == null || total == 0
                  ? null
                  : (_results.length +
                            (progress == null
                                ? 0
                                : progress.copied / progress.total)) /
                        total,
            ),
            const SizedBox(height: 8),
          ],
          if (_scanError case final error?)
            _dialogMessage(context, error, error: true),
          if (!_running && _stop && total == null) const Text('已停止扫描。'),
          if (summary.isNotEmpty) Text(summary),
          if (_results.isNotEmpty)
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _results.length,
                itemBuilder: (context, index) {
                  final entry = _results[index];
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(entry.name),
                    subtitle: entry.result.detail == null
                        ? null
                        : _dialogMessage(
                            context,
                            entry.result.detail!,
                            error:
                                entry.result.status ==
                                    ObjectOperationStatus.failed ||
                                entry.result.status ==
                                    ObjectOperationStatus.unknown,
                          ),
                    trailing: Text(entry.result.status.label),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
