import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'dialogs.dart';
import 'models.dart';
import 'transfer_history.dart';

class TransferHistoryView extends StatefulWidget {
  const TransferHistoryView({
    super.key,
    required this.history,
    required this.onClear,
    required this.onResume,
    required this.onDiscard,
    this.focusId,
  });

  final TransferHistory history;
  final String? focusId;
  final void Function(String?) onClear;
  final Future<void> Function(TransferRecord) onResume;
  final Future<void> Function(TransferRecord) onDiscard;

  @override
  State<TransferHistoryView> createState() => _TransferHistoryViewState();
}

class _TransferHistoryViewState extends State<TransferHistoryView> {
  static const _pageSize = 50;
  List<TransferRecord> _records = [];
  List<TransferRecord> _children = [];
  String? _expanded;
  bool _loading = true;
  bool _childLoading = false;
  bool _hasMore = false;
  bool _moreChildren = false;
  Object? _error;
  int _limit = _pageSize;
  int _revision = 0;
  int _childRevision = 0;
  int _childLimit = _pageSize;
  Timer? _refresh;
  final _working = <String>{};

  @override
  void initState() {
    super.initState();
    widget.history.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    widget.history.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    _refresh ??= Timer(const Duration(milliseconds: 300), () {
      _refresh = null;
      unawaited(_load());
    });
  }

  Future<void> _load() async {
    final revision = ++_revision;
    try {
      await widget.history.flush();
      final id = widget.focusId;
      final records = id == null
          ? await widget.history.page(limit: _limit + 1)
          : [?await widget.history.find(id)];
      if (!mounted || revision != _revision) return;
      setState(() {
        _hasMore = records.length > _limit;
        _records = records.take(_limit).toList();
        _error = widget.history.error;
        _loading = false;
      });
      if (_expanded case final id?) {
        if (_records.any((record) => record.id == id)) {
          unawaited(_loadChildren(id, showProgress: false));
        }
      }
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _loadChildren(String id, {bool showProgress = true}) async {
    final revision = ++_childRevision;
    if (showProgress) setState(() => _childLoading = true);
    try {
      final children = await widget.history.page(
        parentId: id,
        limit: _childLimit + 1,
      );
      if (!mounted || _expanded != id || revision != _childRevision) return;
      setState(() {
        _children = children.take(_childLimit).toList();
        _moreChildren = children.length > _childLimit;
        _childLoading = false;
      });
    } catch (error) {
      if (!mounted || _expanded != id || revision != _childRevision) return;
      setState(() => _childLoading = false);
      if (showProgress) _toast(describeError(error));
    }
  }

  void _toggle(TransferRecord record) {
    final expand = _expanded != record.id;
    setState(() {
      _childRevision++;
      _childLimit = _pageSize;
      _expanded = expand ? record.id : null;
      _children = [];
      _moreChildren = false;
      _childLoading = false;
    });
    if (expand) unawaited(_loadChildren(record.id));
  }

  Future<void> _clear([String? id]) async {
    if (!await confirm(
      context,
      id == null ? '清理传输历史？' : '移除这条记录？',
      '仅清理传输记录，已保存的文件会保留。',
      '清理',
    )) {
      return;
    }
    if (!mounted) return;
    try {
      await widget.history.clear(id: id);
      if (!mounted) return;
      widget.onClear(id);
      if (id == null || _expanded == id) {
        setState(() {
          _expanded = null;
          _children = [];
        });
      }
      await _load();
    } catch (error) {
      _toast(describeError(error));
    }
  }

  void _toast(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _runRecordAction(
    TransferRecord record, {
    required bool discard,
  }) async {
    if (_working.contains(record.id)) return;
    if (!mounted || !_working.add(record.id)) return;
    try {
      if (discard) {
        if (!await confirm(
          context,
          record.isUpload ? '放弃上传？' : '放弃下载？',
          record.isUpload ? '将清理未提交的分片，已提交的对象会保留。' : '未完成文件的断点将被清理，已保存的文件会保留。',
          record.isUpload ? '放弃上传' : '放弃下载',
        )) {
          return;
        }
      } else if (record.mustRestartUpload) {
        if (!await confirm(context, '重新上传？', '原分片会话将清理，将按本地文件重新上传。', '重新上传')) {
          return;
        }
      }
      if (!mounted) return;
      setState(() {});
      await (discard ? widget.onDiscard(record) : widget.onResume(record));
    } finally {
      if (mounted) setState(() => _working.remove(record.id));
    }
  }

  Future<void> _openLocation(TransferRecord record) async {
    final saved = record.savedPath;
    final path = record.isFolder
        ? saved ?? record.localPath
        : record.kind == 'upload'
        ? p.dirname(record.localPath)
        : saved == null
        ? record.localPath
        : p.dirname(saved);
    try {
      if (!await Directory(path).exists()) {
        _toast('保存位置已移动或删除。');
        return;
      }
      await Process.start('explorer.exe', [
        path,
      ], mode: ProcessStartMode.detached);
    } catch (error) {
      _toast(describeError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_records.isEmpty && _error == null) {
      return const Center(child: Text('暂无传输记录'));
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(19, 2, 19, 7),
      children: [
        if (_error case final failure?)
          ListTile(
            dense: true,
            title: const Text('传输记录读写失败'),
            subtitle: Text(describeError(failure)),
            trailing: TextButton(onPressed: _load, child: const Text('重试')),
          ),
        if (widget.focusId == null && _records.any((record) => record.canClear))
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: _clear, child: const Text('清理历史')),
          ),
        for (final record in _records) ...[
          _row(context, record),
          if (_expanded == record.id) ...[
            for (final child in _children)
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: _row(context, child),
              ),
            if (_childLoading)
              const LinearProgressIndicator(minHeight: 2)
            else if (_moreChildren)
              TextButton(
                onPressed: () {
                  _childLimit += _pageSize;
                  unawaited(_loadChildren(record.id));
                },
                child: const Text('加载更多文件'),
              ),
          ],
          const Divider(),
        ],
        if (_hasMore)
          TextButton(
            onPressed: () {
              _limit += _pageSize;
              unawaited(_load());
            },
            child: const Text('加载更早的记录'),
          ),
      ],
    );
  }

  Widget _row(BuildContext context, TransferRecord record) {
    final expanded = _expanded == record.id;
    final colors = Theme.of(context).colorScheme;
    final summary = [
      record.statusLabel,
      if (record.isFolder)
        '完成 ${record.completed} · 失败 ${record.failed} · 取消 ${record.cancelled}',
      if (record.skipped > 0) '跳过 ${record.skipped}',
      if (record.total != null)
        '${bytesLabel(record.bytes)} / ${bytesLabel(record.total)}',
      record.updatedAt.toString().substring(0, 16),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          if (record.isFolder && record.childCount > 0)
            IconButton(
              tooltip: expanded ? '收起目录记录' : '展开目录记录',
              onPressed: () => _toggle(record),
              icon: Icon(
                expanded ? Icons.expand_more : Icons.chevron_right,
                size: 17,
              ),
            )
          else
            const SizedBox(width: 9),
          Icon(
            record.isFolder
                ? (record.isUploadFolder
                      ? Icons.drive_folder_upload_outlined
                      : Icons.folder_outlined)
                : record.kind == 'upload'
                ? Icons.upload_outlined
                : Icons.download_outlined,
            size: 18,
            color: colors.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: record.address,
                  child: Text(
                    record.address,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  summary,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (record.detail case final detail?)
                  Tooltip(
                    message: detail,
                    child: Text(
                      detail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color:
                            record.state == 'failed' ||
                                record.state == 'unknown' ||
                                record.state == 'sourceChanged'
                            ? colors.error
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '打开所在位置',
            onPressed: () => _openLocation(record),
            icon: const Icon(Icons.folder_open_outlined, size: 17),
          ),
          if (record.parentId == null && record.canResume)
            if (_working.contains(record.id))
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: SizedBox.square(
                  dimension: 15,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else ...[
              TextButton(
                onPressed: () => _runRecordAction(record, discard: false),
                child: Text(
                  record.isUpload
                      ? record.canCheckUpload
                            ? '检查上传结果'
                            : record.mustRestartUpload
                            ? '重新上传'
                            : record.state == 'conflict'
                            ? '处理同名文件'
                            : '继续上传'
                      : record.state == 'failed'
                      ? '重试失败项'
                      : '继续下载',
                ),
              ),
              IconButton(
                tooltip: record.isUpload ? '放弃上传' : '放弃下载',
                onPressed: () => _runRecordAction(record, discard: true),
                icon: const Icon(Icons.stop_circle_outlined, size: 17),
              ),
            ],
          if (record.parentId == null && record.canClear && !record.canResume)
            IconButton(
              tooltip: '移除这条记录',
              onPressed: () => _clear(record.id),
              icon: const Icon(Icons.delete_outline_rounded, size: 17),
            ),
        ],
      ),
    );
  }
}
