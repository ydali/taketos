import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'browser.dart';
import 'dialogs.dart';
import 'models.dart';
import 'scheduled_upload.dart';
import 'transfer_history.dart';
import 'transfer_history_view.dart';
import 'transfers.dart';

class WorkspaceScreen extends StatefulWidget {
  const WorkspaceScreen({
    super.key,
    required this.browser,
    this.history,
    this.useTray = false,
  });

  final BrowserController browser;
  final TransferHistory? history;
  final bool useTray;
  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  BrowserController get browser => widget.browser;
  final _address = TextEditingController();
  final _search = TextEditingController();
  final _addressFocus = FocusNode();
  final _searchFocus = FocusNode();
  late final TransferQueue _transfers;
  UploadScheduler? _scheduler;
  late final AppLifecycleListener _lifecycle;
  BrowserTab? _lastTab;
  String? _lastPrefix;
  String? _lastSearch;
  Timer? _searchTimer;
  bool _queueOpen = false;
  bool _showHistory = false;
  String? _historyFocus;
  bool _hasUnreadTransfers = false;
  Object? _lastHistoryError;
  bool _quitPending = false;
  static const _tray = MethodChannel('taketos/tray');
  final _endedTransfers = <TransferRecord>[];
  Timer? _transferNotice;
  double? _transferListHeight;
  bool _showFavorites = false;
  bool _addressVisible = false;
  static final _addressEscapes = RegExp(r'[\x00-\x20\x7f%?#]');
  bool _dragging = false;
  bool _choosingDownloadLocation = false;
  int _downloadReceipt = 0;
  int _downloadReceiptCount = 0;
  final _expandedTransfers = <FolderTransfer>{};
  final _pendingUploadRefreshes = <BrowserTab, String>{};
  Timer? _uploadRefresh;
  Future<void> Function()? _stopFileOperation;

  @override
  void initState() {
    super.initState();
    _transfers = TransferQueue(
      history: widget.history,
      onEnded: widget.history != null || widget.useTray
          ? _notifyCompletedTransfer
          : null,
      onUploaded: _refreshAfterUpload,
    );
    if (widget.history case final history?) {
      _scheduler = UploadScheduler(
        history,
        _transfers,
        browser.clientFor,
        connectionsReady: () => !browser.restoring,
      )..start();
    }
    _lifecycle = AppLifecycleListener(onExitRequested: _prepareExit);
    if (widget.useTray) _tray.setMethodCallHandler(_handleTrayCall);
    widget.history?.addListener(_historyChanged);
    browser.addListener(_syncFields);
    _syncFields();
  }

  Future<AppExitResponse> _prepareExit() async {
    if (_quitPending || !mounted) return AppExitResponse.cancel;
    _quitPending = true;
    var exiting = false;
    try {
      await _scheduler?.suspend();
      if (!mounted) return AppExitResponse.cancel;
      final stopFileOperation = _stopFileOperation;
      final hasTransfers = _transfers.hasPending;
      if (hasTransfers || stopFileOperation != null) {
        if (!await confirm(
          context,
          '退出 TakeTOS？',
          [
            if (hasTransfers) '退出会保存传输断点并暂停任务。',
            if (stopFileOperation != null) '正在执行的文件操作会先收尾，剩余项目将停止。',
          ].join('\n'),
          '退出',
        )) {
          return AppExitResponse.cancel;
        }
        await Future.wait([
          if (stopFileOperation != null) stopFileOperation(),
          if (hasTransfers) _transfers.pauseTransfersForExit(),
        ]);
        if (_transfers.hasPending &&
            mounted &&
            !await confirm(
              context,
              '仍有待确认的传输',
              '有分片未能清理，或服务端是否已合并仍需确认。',
              '仍然退出',
            )) {
          return AppExitResponse.cancel;
        }
      }
      await widget.history?.flush();
      if (widget.history?.error != null &&
          mounted &&
          !await confirm(
            context,
            '传输记录尚未保存',
            '写入失败。若退出，本次未保存的记录可能会丢失。',
            '仍然退出',
          )) {
        return AppExitResponse.cancel;
      }
      exiting = true;
      return AppExitResponse.exit;
    } finally {
      if (!exiting) _scheduler?.resume();
      _quitPending = false;
    }
  }

  Future<void> _handleTrayCall(MethodCall call) async {
    if (!mounted) return;
    switch (call.method) {
      case 'openHistory':
        setState(() {
          _queueOpen = true;
          _showHistory = true;
          _historyFocus = null;
          _hasUnreadTransfers = false;
        });
      case 'requestQuit':
        if (await _prepareExit() == AppExitResponse.exit && mounted) {
          await _tray.invokeMethod<void>('exit');
        }
    }
  }

  void _historyChanged() {
    final error = widget.history?.error;
    final previous = _lastHistoryError;
    _lastHistoryError = error;
    if (error != null && previous == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _toast('传输记录保存失败，可在历史面板查看。');
      });
    }
  }

  void _notifyCompletedTransfer(TransferRecord record) {
    if (!mounted) return;
    if ((!_queueOpen || !_showHistory) && !_hasUnreadTransfers) {
      setState(() => _hasUnreadTransfers = true);
    }
    if (!widget.useTray) return;
    _endedTransfers.add(record);
    _transferNotice ??= Timer(const Duration(milliseconds: 750), () {
      _transferNotice = null;
      final records = List<TransferRecord>.of(_endedTransfers);
      _endedTransfers.clear();
      final last = records.last;
      final message = records.length > 1
          ? '${records.length} 项传输已结束，点击查看记录'
          : last.isFolder
          ? '目录${last.isUpload ? '上传' : '下载'}${last.statusLabel} · 完成 ${last.completed} 个，失败 ${last.failed} 个'
          : '传输${last.statusLabel}，点击查看记录';
      unawaited(_report(() => _tray.invokeMethod<void>('notify', message)));
    });
  }

  void _refreshAfterUpload(TransferTask task) {
    for (final tab in browser.tabs) {
      if (tab.target.connectionId == task.target.connectionId &&
          tab.target.bucket == task.target.bucket &&
          task.key.startsWith(tab.prefix)) {
        _pendingUploadRefreshes[tab] = tab.prefix;
      }
    }
    _scheduleUploadRefresh();
  }

  void _scheduleUploadRefresh() {
    if (_uploadRefresh != null || _pendingUploadRefreshes.isEmpty) return;
    _pendingUploadRefreshes.removeWhere(
      (tab, prefix) => !browser.tabs.contains(tab) || tab.prefix != prefix,
    );
    if (!_pendingUploadRefreshes.keys.any(_canRefreshAfterUpload)) return;
    _uploadRefresh = Timer(const Duration(milliseconds: 600), () {
      _uploadRefresh = null;
      for (final entry in _pendingUploadRefreshes.entries.toList()) {
        final tab = entry.key;
        if (!browser.tabs.contains(tab) || tab.prefix != entry.value) {
          _pendingUploadRefreshes.remove(tab);
        } else if (_canRefreshAfterUpload(tab)) {
          _pendingUploadRefreshes.remove(tab);
          unawaited(browser.refresh(tab));
        }
      }
    });
  }

  bool _canRefreshAfterUpload(BrowserTab tab) =>
      !tab.loading && tab.selected.isEmpty;

  void _syncFields() {
    _transfers.configure(browser.transferSettings);
    _scheduleUploadRefresh();
    final tab = browser.active;
    if (_lastTab != tab || _lastPrefix != tab?.prefix) {
      _addressVisible = false;
      _searchTimer?.cancel();
      _address.text = tab == null
          ? ''
          : 'tos://${tab.target.bucket}/${tab.prefix.replaceAllMapped(_addressEscapes, (match) => Uri.encodeComponent(match[0]!))}';
      _search.text = tab?.search ?? '';
      _lastTab = tab;
      _lastPrefix = tab?.prefix;
      _lastSearch = tab?.search;
    }
    if (_lastSearch != tab?.search) {
      _lastSearch = tab?.search;
      if (_search.text != tab?.search) _search.text = tab?.search ?? '';
    }
  }

  @override
  void dispose() {
    browser.removeListener(_syncFields);
    _searchTimer?.cancel();
    _address.dispose();
    _search.dispose();
    _addressFocus.dispose();
    _searchFocus.dispose();
    _lifecycle.dispose();
    _transferNotice?.cancel();
    _uploadRefresh?.cancel();
    widget.history?.removeListener(_historyChanged);
    if (widget.useTray) _tray.setMethodCallHandler(null);
    _scheduler?.dispose();
    _transfers.dispose();
    super.dispose();
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _report(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      _toast(describeError(error));
    }
  }

  Future<void> _edit([Connection? existing]) =>
      editConnection(context, browser, original: existing);

  Future<void> _openSchedules() async {
    final scheduler = _scheduler;
    if (scheduler == null) return;
    final tab = browser.active;
    final id = await showUploadSchedules(
      context,
      scheduler,
      tab == null ? null : FavoritePath(tab.target, tab.prefix),
    );
    if (id != null && mounted) {
      setState(() {
        _queueOpen = true;
        _showHistory = true;
        _historyFocus = id;
        _hasUnreadTransfers = false;
      });
    }
  }

  Future<void> _openSettings() async {
    final updated = await editTransferSettings(
      context,
      browser.transferSettings,
    );
    if (updated != null && mounted) browser.updateTransferSettings(updated);
  }

  Future<void> _addPath(Connection profile, {String? initial}) async {
    final target = await addBucketDialog(context, profile, initial: initial);
    if (target != null &&
        mounted &&
        browser.connectionFor(profile.id) != null) {
      browser.saveTarget(target);
    }
  }

  Future<void> _openAddress(String text) => _report(() async {
    final parsed = parseTosAddress(text);
    final matches = browser.matchingTargets(parsed.bucket, parsed.key);
    if (matches.isEmpty) {
      final directory = parsed.key.isEmpty || parsed.key.endsWith('/')
          ? parsed.key
          : parsed.key.substring(0, parsed.key.lastIndexOf('/') + 1);
      if (browser.connections.isEmpty) {
        await editConnection(
          context,
          browser,
          initialPath: tosAddress(parsed.bucket, directory),
        );
        if (!mounted || directory == parsed.key) return;
        final target = browser
            .matchingTargets(parsed.bucket, parsed.key)
            .firstOrNull;
        if (target != null) {
          browser.open(target, prefix: directory, objectKey: parsed.key);
        }
        return;
      }
      final profile = browser.connections.length == 1
          ? browser.connections.single
          : await _choose(
              '选择连接',
              browser.connections,
              (profile) => profile.displayName,
            );
      if (!mounted) return;
      if (profile == null) return;
      await _addPath(profile, initial: tosAddress(parsed.bucket, directory));
      final newlyAdded = browser.matchingTargets(parsed.bucket, parsed.key);
      if (!mounted || newlyAdded.isEmpty || directory == parsed.key) return;
      browser.open(newlyAdded.first, prefix: directory, objectKey: parsed.key);
      return;
    }
    final target = matches.length == 1
        ? matches.single
        : await _choose(
            '选择桶的连接',
            matches,
            (target) =>
                '${browser.connectionFor(target.connectionId)?.displayName ?? ''} · ${target.region}',
          );
    if (target == null || !mounted) return;
    _addressFocus.unfocus();
    if (parsed.key.isEmpty || parsed.key.endsWith('/')) {
      browser.open(target, prefix: parsed.key);
    } else {
      final parent = parsed.key.substring(0, parsed.key.lastIndexOf('/') + 1);
      browser.open(target, prefix: parent, objectKey: parsed.key);
    }
  });

  Future<T?> _choose<T>(
    String title,
    List<T> choices,
    String Function(T) label,
  ) => showDialog<T>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(title),
      children: [
        for (final item in choices)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, item),
            child: Text(label(item)),
          ),
      ],
    ),
  );

  void _focusAddress() {
    void focus() {
      if (!mounted) return;
      _addressFocus.requestFocus();
      _address.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _address.text.length,
      );
    }

    if (browser.active == null && !_addressVisible) {
      setState(() => _addressVisible = true);
      WidgetsBinding.instance.addPostFrameCallback((_) => focus());
    } else {
      focus();
    }
  }

  Future<void> _selectUpload(BrowserTab tab) async {
    final prefix = tab.prefix;
    await _report(() async {
      final files = await openFiles();
      if (mounted) {
        await _enqueueUpload(
          tab.target,
          prefix,
          files.map((file) => file.path),
        );
      }
    });
  }

  Future<void> _selectUploadFolder(BrowserTab tab) async {
    final prefix = tab.prefix;
    await _report(() async {
      final path = await getDirectoryPath(confirmButtonText: '上传此目录');
      if (path != null && mounted) {
        await _enqueueUpload(tab.target, prefix, [path]);
      }
    });
  }

  Future<void> _enqueueUpload(
    BucketTarget target,
    String prefix,
    Iterable<String> paths,
  ) async {
    if (paths.isEmpty) return;
    final result = await _transfers.addUploadPaths(
      target,
      prefix,
      paths,
      browser.clientFor(target),
    );
    if (!mounted) return;
    if (result.skipped != 0) _toast('已跳过 ${result.skipped} 个不可用路径。');
    if (result.added > 0) {
      setState(() {
        _queueOpen = true;
        _showHistory = false;
      });
    }
  }

  Future<void> _download(BrowserTab tab, List<ObjectRow> rows) async {
    if (rows.isEmpty || _choosingDownloadLocation) return;
    setState(() => _choosingDownloadLocation = true);
    try {
      await _report(() async {
        final target = tab.target;
        final folder = await getDirectoryPath(confirmButtonText: '下载到这里');
        if (folder == null || !mounted) return;
        _transfers.addDownloads(
          target,
          rows,
          folder,
          browser.clientFor(target),
        );
        setState(() {
          _downloadReceipt++;
          _downloadReceiptCount = rows.length;
        });
      });
    } finally {
      if (mounted) setState(() => _choosingDownloadLocation = false);
    }
  }

  Future<void> _newFolder(BrowserTab tab) => _report(() async {
    final name = await askName(context, '新建目录', '');
    if (name != null && mounted) await browser.createFolder(tab, name);
  });

  Future<void> _delete(BrowserTab tab, ObjectRow row) => _report(() async {
    if (await confirm(
          context,
          '删除文件？',
          tosAddress(tab.target.bucket, row.key),
          '删除',
        ) &&
        mounted) {
      await browser.delete(tab, row);
    }
  });

  Future<void> _copy(String address) async {
    await Clipboard.setData(ClipboardData(text: address));
    _toast('已复制 TOS 地址');
  }

  Future<void> _resolve(TransferTask task) => _report(() async {
    final choice = await _choose('目标文件已存在', const [
      '跳过',
      '改名上传',
      '确认覆盖',
    ], (value) => value);
    if (choice == null || !mounted) return;
    if (choice == '跳过') {
      await _transfers.cancel(task);
      return;
    }
    final client = browser.clientFor(task.target);
    if (choice == '改名上传') {
      final name = await askName(context, '改名上传', task.key.split('/').last);
      if (name != null && mounted) {
        await _transfers.renameAndRetry(task, client, name);
      }
      return;
    }
    final etag = await _transfers.currentETag(task, client);
    if (!mounted) return;
    if (etag == null || await confirm(context, '覆盖当前对象？', task.address, '覆盖')) {
      _transfers.retry(task, client, overwriteETag: etag ?? '');
    }
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: browser,
    builder: (context, _) {
      final active = browser.active;
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
            if (active != null) browser.back(active);
          },
          const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () {
            if (active != null) browser.forward(active);
          },
          const SingleActivator(LogicalKeyboardKey.keyL, control: true):
              _focusAddress,
          const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
            if (active != null) browser.close(active);
          },
          const SingleActivator(LogicalKeyboardKey.f5): () {
            if (active != null) unawaited(browser.refresh(active));
          },
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
            if (active != null) _searchFocus.requestFocus();
          },
          if (active == null && _addressVisible)
            const SingleActivator(LogicalKeyboardKey.escape): () {
              _addressFocus.unfocus();
              setState(() => _addressVisible = false);
            },
        },
        child: Focus(
          autofocus: true,
          child: Listener(
            key: const Key('workspace-input'),
            onPointerDown: (event) {
              if (event.kind != PointerDeviceKind.mouse || active == null) {
                return;
              }
              if (event.buttons & kBackMouseButton != 0) browser.back(active);
              if (event.buttons & kForwardMouseButton != 0) {
                browser.forward(active);
              }
            },
            child: Scaffold(
              body: LayoutBuilder(
                builder: (context, constraints) {
                  final colors = Theme.of(context).colorScheme;
                  return Row(
                    children: [
                      SizedBox(
                        width: constraints.maxWidth < 900 ? 184 : 224,
                        child: _sidebar(context),
                      ),
                      Expanded(
                        child: Material(
                          key: const Key('file-pane'),
                          color: colors.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: const BorderRadius.horizontal(
                              left: Radius.circular(14),
                            ),
                            side: BorderSide(color: colors.outlineVariant),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            children: [
                              _tabs(context),
                              if (active != null || _addressVisible)
                                _locationBar(context, active),
                              if (browser.settingsError != null)
                                _notice(
                                  context,
                                  '本地配置读写失败',
                                  describeError(browser.settingsError!),
                                ),
                              Expanded(
                                child: LayoutBuilder(
                                  builder: (context, layout) => Column(
                                    children: [
                                      Expanded(
                                        child: active == null
                                            ? _emptyWorkspace(context)
                                            : _browserView(context, active),
                                      ),
                                      _transferPanel(context, layout.maxHeight),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _sidebar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 42,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Image.asset(
                    'assets/branding/app_icon.png',
                    width: 28,
                    height: 28,
                    excludeFromSemantics: true,
                  ),
                  const SizedBox(width: 9),
                  const Expanded(
                    child: Text(
                      'TakeTOS',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '新建连接',
                    onPressed: browser.restoring ? null : _edit,
                    icon: const Icon(Icons.add_rounded, size: 17),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('存储连接')),
              ButtonSegment(value: true, label: Text('收藏路径')),
            ],
            selected: {_showFavorites},
            showSelectedIcon: false,
            style: desktopSegmentedStyle(context),
            onSelectionChanged: (value) =>
                setState(() => _showFavorites = value.single),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: browser.restoring
                ? const Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: EdgeInsets.all(10),
                      child: SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : _showFavorites && browser.favorites.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                    child: Text(
                      '用地址栏旁的星标收藏当前目录。',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: _showFavorites
                        ? browser.favorites.length
                        : browser.connections.length,
                    itemBuilder: (context, index) => _showFavorites
                        ? _favorite(context, browser.favorites[index])
                        : _connection(context, browser.connections[index]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _favorite(BuildContext context, FavoritePath favorite) {
    final colors = Theme.of(context).colorScheme;
    final profile = browser.connectionFor(favorite.target.connectionId)!;
    final active = browser.active;
    return Tooltip(
      message: '${profile.displayName}\n${favorite.address}',
      child: ListTile(
        minTileHeight: 44,
        contentPadding: const EdgeInsets.symmetric(horizontal: 6),
        minLeadingWidth: 16,
        horizontalTitleGap: 6,
        leading: const Icon(Icons.folder_outlined, size: 16),
        title: Text(
          favorite.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13),
        ),
        subtitle: Text(
          favorite.prefix.isEmpty
              ? profile.displayName
              : '${profile.displayName} · ${favorite.target.bucket}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11),
        ),
        selected: active != null && favorite.matches(active),
        selectedTileColor: colors.primaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        onTap: () => browser.open(favorite.target, prefix: favorite.prefix),
        trailing: IconButton(
          tooltip: '移除此收藏',
          onPressed: () => browser.removeFavorite(favorite),
          icon: const Icon(Icons.close_rounded, size: 15),
        ),
      ),
    );
  }

  Widget _connection(BuildContext context, Connection profile) {
    final colors = Theme.of(context).colorScheme;
    final targets = browser.targetsFor(profile);
    final error = browser.connectionErrors[profile.id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(width: 8),
              Icon(
                Icons.dns_outlined,
                size: 16,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  profile.displayName,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (browser.discovering.contains(profile.id))
                const SizedBox.square(
                  dimension: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.4),
                ),
              PopupMenuButton<String>(
                tooltip: '连接操作',
                icon: const Icon(Icons.more_horiz, size: 18),
                onSelected: (action) async {
                  switch (action) {
                    case 'path':
                      await _addPath(profile);
                    case 'refresh':
                      await browser.discover(profile);
                    case 'edit':
                      await _edit(profile);
                    case 'remove':
                      if (await confirm(
                            context,
                            '移除此连接？',
                            '该连接的已保存路径和打开的标签页将关闭。',
                            '移除',
                          ) &&
                          mounted) {
                        browser.removeConnection(profile);
                      }
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'path', child: Text('添加桶或授权目录')),
                  PopupMenuItem(value: 'refresh', child: Text('刷新桶列表')),
                  PopupMenuItem(value: 'edit', child: Text('编辑连接或更新凭证')),
                  PopupMenuItem(value: 'remove', child: Text('移除连接')),
                ],
              ),
            ],
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Tooltip(
                message: describeError(error),
                child: Text(
                  '未能自动列桶，可手动添加路径。',
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          if (profile.credentials == null)
            TextButton(
              onPressed: () => _edit(profile),
              child: const Text('输入连接凭证'),
            ),
          for (final target in targets) _target(context, profile, target),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _addPath(profile),
              icon: const Icon(Icons.add, size: 15),
              label: const Text('添加路径', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _target(
    BuildContext context,
    Connection profile,
    BucketTarget target,
  ) {
    final colors = Theme.of(context).colorScheme;
    final selected = browser.active?.target.id == target.id;
    final label = target.root.isEmpty
        ? target.bucket
        : '${target.bucket}/${target.root}';
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Tooltip(
        message: '${target.address}\n${target.region}',
        child: Material(
          color: selected ? colors.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          child: InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () => browser.open(target),
            onSecondaryTapDown: (event) async {
              final choice = await showMenu<String>(
                context: context,
                position: _menuPosition(event.globalPosition),
                items: [
                  const PopupMenuItem(value: 'tab', child: Text('在新标签页打开')),
                  const PopupMenuItem(value: 'copy', child: Text('复制 TOS 地址')),
                  if (profile.saved.any((entry) => entry.id == target.id))
                    const PopupMenuItem(
                      value: 'forget',
                      child: Text('从侧栏移除路径'),
                    ),
                ],
              );
              if (!mounted) return;
              if (choice == 'tab') browser.open(target, newTab: true);
              if (choice == 'copy') await _copy(target.address);
              if (choice == 'forget') browser.removeTarget(target);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    target.root.isEmpty
                        ? Icons.storage_rounded
                        : Icons.folder_outlined,
                    size: 16,
                    color: selected
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  RelativeRect _menuPosition(Offset point) => RelativeRect.fromSize(
    Rect.fromLTWH(point.dx, point.dy, 1, 1),
    MediaQuery.sizeOf(context),
  );

  Widget _tabs(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(
        children: [
          Expanded(
            child: browser.tabs.isEmpty
                ? Row(
                    children: [
                      Icon(
                        Icons.folder_outlined,
                        size: 17,
                        color: colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        '文件',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  )
                : SizedBox(
                    height: 30,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: browser.tabs.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 5),
                      itemBuilder: (context, index) =>
                          _tab(context, browser.tabs[index]),
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          if (browser.active == null)
            IconButton(
              onPressed: _focusAddress,
              tooltip: '打开 TOS 地址 (Ctrl+L)',
              icon: const Icon(Icons.link_rounded, size: 18),
            ),
          if (_scheduler != null)
            IconButton(
              tooltip: '定时上传',
              onPressed: browser.restoring ? null : _openSchedules,
              icon: const Icon(Icons.schedule_outlined, size: 18),
            ),
          _transferButton(context),
          IconButton(
            tooltip: '设置',
            onPressed: browser.restoring ? null : _openSettings,
            icon: const Icon(Icons.settings_outlined, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _transferButton(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        ListenableBuilder(
          listenable: _transfers,
          builder: (context, child) => IconButton(
            tooltip: _queueOpen ? '收起传输队列' : '打开传输队列',
            isSelected: _queueOpen,
            onPressed: () => setState(() => _queueOpen = !_queueOpen),
            icon: Badge(
              isLabelVisible: _transfers.activeCount > 0 || _hasUnreadTransfers,
              backgroundColor: colors.primary,
              child: child,
            ),
          ),
          child: const Icon(Icons.swap_vert_rounded, size: 19),
        ),
        if (_downloadReceiptCount != 0)
          Positioned(
            right: 26,
            top: 3,
            child: IgnorePointer(
              child: TweenAnimationBuilder<double>(
                key: ValueKey(_downloadReceipt),
                duration: const Duration(milliseconds: 1050),
                tween: Tween(begin: 0, end: 1),
                onEnd: () => setState(() => _downloadReceiptCount = 0),
                builder: (context, progress, child) => Opacity(
                  opacity: (1 - (progress - .65) / .35).clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, -7 * progress),
                    child: child,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    child: Text(
                      '+$_downloadReceiptCount',
                      style: TextStyle(
                        color: colors.onPrimaryContainer,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _tab(BuildContext context, BrowserTab tab) {
    final colors = Theme.of(context).colorScheme;
    final selected = browser.active == tab;
    final folder = tab.prefix
        .split('/')
        .where((part) => part.isNotEmpty)
        .lastOrNull;
    final radius = BorderRadius.circular(7);
    return Tooltip(
      message:
          '${tosAddress(tab.target.bucket, tab.prefix)}\n${tab.target.region}',
      child: Material(
        color: selected ? colors.primaryContainer : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: () => browser.activate(tab),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 110, maxWidth: 216),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(width: 9),
                Icon(
                  folder == null
                      ? Icons.storage_rounded
                      : Icons.folder_outlined,
                  size: 15,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    folder == null
                        ? tab.target.bucket
                        : '$folder · ${tab.target.bucket}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭标签页',
                  onPressed: () => browser.close(tab),
                  icon: const Icon(Icons.close_rounded, size: 14),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _locationBar(BuildContext context, BrowserTab? tab) {
    final starred = tab != null && browser.favoriteFor(tab) != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 3),
      child: Row(
        children: [
          if (tab != null) ...[
            IconButton(
              tooltip: '后退 (Alt+左箭头)',
              onPressed: tab.canBack ? () => browser.back(tab) : null,
              icon: const Icon(Icons.chevron_left_rounded, size: 19),
            ),
            IconButton(
              tooltip: '前进 (Alt+右箭头)',
              onPressed: tab.canForward ? () => browser.forward(tab) : null,
              icon: const Icon(Icons.chevron_right_rounded, size: 19),
            ),
            IconButton(
              tooltip: '刷新 (F5)',
              onPressed: () => browser.refresh(tab),
              icon: const Icon(Icons.refresh_rounded, size: 17),
            ),
            const SizedBox(width: 7),
          ],
          Expanded(
            child: TextField(
              key: const Key('tos-address'),
              controller: _address,
              focusNode: _addressFocus,
              onSubmitted: _openAddress,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                hintText: '输入或粘贴 tos:// 地址',
                prefixIcon: tab != null && tab.prefix != tab.target.root
                    ? _ancestorMenu(tab)
                    : const Icon(Icons.link_rounded, size: 15),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 32,
                  minHeight: 32,
                ),
                suffixIcon: tab == null
                    ? null
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: starred ? '取消收藏当前路径' : '收藏当前路径',
                            isSelected: starred,
                            onPressed: () => browser.toggleFavorite(tab),
                            icon: const Icon(
                              Icons.star_border_rounded,
                              size: 18,
                            ),
                            selectedIcon: const Icon(
                              Icons.star_rounded,
                              size: 18,
                            ),
                          ),
                          IconButton(
                            tooltip: '复制当前目录地址',
                            onPressed: () => _copy(
                              tosAddress(tab.target.bucket, tab.prefix),
                            ),
                            icon: const Icon(
                              Icons.content_copy_rounded,
                              size: 15,
                            ),
                          ),
                        ],
                      ),
                suffixIconConstraints: const BoxConstraints(minHeight: 32),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyWorkspace(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final newConnection = browser.connections.isEmpty;
    return Center(
      key: const Key('empty-workspace'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: colors.primaryContainer,
                ),
                child: Icon(
                  newConnection ? Icons.cloud_outlined : Icons.folder_outlined,
                  color: colors.onPrimaryContainer,
                  size: 21,
                ),
              ),
              const SizedBox(height: 13),
              Text(
                newConnection ? '连接到 TOS' : '打开存储桶',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w600,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                newConnection
                    ? '添加一组凭证，即可浏览已授权的桶和目录。'
                    : '从左侧选择一个存储桶，或直接打开 TOS 地址。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: 15),
              FilledButton.icon(
                onPressed: newConnection ? _edit : _focusAddress,
                icon: Icon(
                  newConnection ? Icons.add_rounded : Icons.link_rounded,
                  size: 16,
                ),
                label: Text(newConnection ? '新建连接' : '打开 TOS 地址'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _browserView(BuildContext context, BrowserTab tab) {
    final colors = Theme.of(context).colorScheme;
    final selection = tab.rows
        .where((row) => tab.selected.contains(row.key))
        .toList();
    final profile = browser.connectionFor(tab.target.connectionId);
    final connected = profile?.credentials != null;
    final manageSelection = connected && selection.isNotEmpty;
    return DropTarget(
      onDragEntered: (_) {
        if (connected) setState(() => _dragging = true);
      },
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        if (connected) {
          unawaited(
            _report(
              () => _enqueueUpload(
                tab.target,
                tab.prefix,
                details.files.map((file) => file.path),
              ),
            ),
          );
        }
      },
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 3, 14, 6),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final actions = Wrap(
                      spacing: 8,
                      runSpacing: 7,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: connected
                              ? () => _selectUpload(tab)
                              : null,
                          icon: const Icon(Icons.upload_outlined, size: 17),
                          label: const Text('上传'),
                        ),
                        TextButton.icon(
                          onPressed: connected
                              ? () => _selectUploadFolder(tab)
                              : null,
                          icon: const Icon(
                            Icons.drive_folder_upload_outlined,
                            size: 17,
                          ),
                          label: const Text('上传目录'),
                        ),
                        OutlinedButton.icon(
                          onPressed:
                              selection.isEmpty ||
                                  !connected ||
                                  _choosingDownloadLocation
                              ? null
                              : () => _download(tab, selection),
                          icon: const Icon(Icons.download_outlined, size: 17),
                          label: Text(
                            _choosingDownloadLocation
                                ? '选择保存位置…'
                                : selection.length > 1
                                ? '下载 (${selection.length})'
                                : '下载',
                          ),
                        ),
                        TextButton.icon(
                          onPressed: connected ? () => _newFolder(tab) : null,
                          icon: const Icon(
                            Icons.create_new_folder_outlined,
                            size: 17,
                          ),
                          label: const Text('新建目录'),
                        ),
                        if (manageSelection)
                          for (final operation in [
                            ObjectOperation.copy,
                            if (selection.every((row) => !row.isFolder))
                              ObjectOperation.move,
                          ])
                            TextButton.icon(
                              onPressed: () =>
                                  _operateOnFiles(tab, selection, operation),
                              icon: Icon(
                                operation == ObjectOperation.copy
                                    ? Icons.copy_outlined
                                    : Icons.drive_file_move_outlined,
                                size: 16,
                              ),
                              label: Text(operation.title),
                            ),
                        if (tab.selected.isNotEmpty) ...[
                          Text(
                            '已选 ${tab.selected.length} 项',
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          IconButton(
                            tooltip: '清除选择',
                            onPressed: () =>
                                browser.selectLoadedRows(tab, selected: false),
                            icon: const Icon(Icons.close_rounded, size: 15),
                          ),
                        ],
                      ],
                    );
                    final search = SizedBox(
                      width: constraints.maxWidth >= 600 ? 212 : 165,
                      child: TextField(
                        controller: _search,
                        focusNode: _searchFocus,
                        style: const TextStyle(fontSize: 12),
                        decoration: const InputDecoration(
                          hintText: '按名称前缀查找',
                          prefixIcon: Icon(Icons.search_rounded, size: 16),
                          prefixIconConstraints: BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                        ),
                        onChanged: (query) {
                          _searchTimer?.cancel();
                          _searchTimer = Timer(
                            const Duration(milliseconds: 300),
                            () {
                              if (browser.active == tab) {
                                browser.search(tab, query);
                              }
                            },
                          );
                        },
                      ),
                    );
                    if (constraints.maxWidth >= 510) {
                      return Row(
                        children: [
                          Expanded(child: actions),
                          const SizedBox(width: 10),
                          search,
                        ],
                      );
                    }
                    return Wrap(
                      spacing: 8,
                      runSpacing: 7,
                      children: [actions, search],
                    );
                  },
                ),
              ),
              if (tab.loading)
                const LinearProgressIndicator(minHeight: 2)
              else
                const Divider(),
              _columnHeader(context, tab),
              const Divider(),
              if (tab.error != null)
                _notice(
                  context,
                  '无法读取当前目录',
                  describeError(tab.error!),
                  action: TextButton(
                    onPressed: profile == null ? null : () => _edit(profile),
                    child: const Text('编辑连接'),
                  ),
                ),
              Expanded(child: _fileList(context, tab)),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 7,
                ),
                child: Text(
                  tab.next.isEmpty
                      ? '${tab.rows.length} 项'
                      : '已加载 ${tab.rows.length} 项',
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
          if (_dragging)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: colors.primaryContainer.withValues(alpha: .88),
                  alignment: Alignment.center,
                  child: Text(
                    '拖放文件到此目录',
                    style: TextStyle(
                      fontSize: 22,
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _ancestorMenu(BrowserTab tab) {
    final parts = tab.prefix.substring(tab.target.root.length).split('/');
    var prefix = tab.target.root;
    final ancestors = <String, String>{
      prefix: prefix.isEmpty
          ? tab.target.bucket
          : '${tab.target.bucket}/$prefix',
    };
    for (final part in parts.take(parts.length - 2)) {
      prefix = '$prefix$part/';
      ancestors[prefix] = part.isEmpty ? '/' : part;
    }
    return PopupMenuButton<String>(
      tooltip: '转到上级目录',
      position: PopupMenuPosition.under,
      icon: const Icon(Icons.account_tree_outlined, size: 15),
      onSelected: (prefix) => browser.go(tab, prefix),
      itemBuilder: (_) => [
        for (final entry in ancestors.entries)
          PopupMenuItem(value: entry.key, child: Text(entry.value)),
      ],
    );
  }

  Widget _columnHeader(BuildContext context, BrowserTab tab) {
    final colors = Theme.of(context).colorScheme;
    final allSelected =
        tab.rows.isNotEmpty && tab.selected.length == tab.rows.length;
    return ColoredBox(
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13),
        child: _FileColumns(
          selection: _FileCheckbox(
            tooltip: allSelected ? '取消全选' : '全选已加载项目',
            tristate: true,
            value: tab.selected.isEmpty ? false : (allSelected ? true : null),
            onChanged: tab.rows.isEmpty
                ? null
                : (_) => browser.selectLoadedRows(tab, selected: !allSelected),
          ),
          name: _sortHeader(context, tab, FileSortColumn.name, '名称'),
          size: _sortHeader(context, tab, FileSortColumn.size, '大小'),
          modified: _sortHeader(context, tab, FileSortColumn.modified, '修改时间'),
          storage: Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Text(
              '存储类型',
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          action: const SizedBox.shrink(),
        ),
      ),
    );
  }

  Widget _sortHeader(
    BuildContext context,
    BrowserTab tab,
    FileSortColumn column,
    String label,
  ) {
    final colors = Theme.of(context).colorScheme;
    final active = tab.sortColumn == column;
    return Align(
      alignment: column == FileSortColumn.size
          ? Alignment.centerRight
          : Alignment.centerLeft,
      child: Tooltip(
        message: active
            ? '按$label${tab.sortAscending ? '升序' : '降序'}排列，点击切换'
            : '按$label排序',
        child: TextButton(
          onPressed: () => browser.sortRows(tab, column),
          style: TextButton.styleFrom(
            foregroundColor: active ? colors.primary : colors.onSurfaceVariant,
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            textStyle: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label),
              const SizedBox(width: 3),
              Icon(
                active
                    ? (tab.sortAscending
                          ? Icons.arrow_upward
                          : Icons.arrow_downward)
                    : Icons.unfold_more_rounded,
                size: 12,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fileList(BuildContext context, BrowserTab tab) {
    if (tab.rows.isEmpty &&
        !tab.loading &&
        tab.error == null &&
        tab.next.isEmpty) {
      return Center(child: Text(tab.search.isEmpty ? '此目录暂无文件' : '没有匹配的名称'));
    }
    final textScaler = MediaQuery.textScalerOf(context);
    Map<String, int>? rowIndices;
    return ListView.builder(
      key: PageStorageKey((tab, tab.prefix)),
      // Let the list calculate scroll offsets without laying out rows. Keep
      // intrinsic sizing when larger system text needs extra room.
      itemExtent: textScaler.scale(13) <= 13 ? _FileRow.extent : null,
      itemCount: tab.rows.length + (tab.next.isEmpty ? 0 : 1),
      findChildIndexCallback: (key) {
        final indices = rowIndices ??= {
          for (var i = 0; i < tab.rows.length; i++) tab.rows[i].key: i,
        };
        return indices[(key as ValueKey<String>).value];
      },
      itemBuilder: (context, index) {
        if (index == tab.rows.length) {
          return Center(
            child: TextButton(
              onPressed: tab.loading ? null : () => browser.more(tab),
              child: Text(tab.loading ? '正在加载…' : '加载更多'),
            ),
          );
        }
        final row = tab.rows[index];
        return _FileRow(
          key: ValueKey(row.key),
          row: row,
          prefix: tab.prefix,
          selected: tab.selected.contains(row.key),
          onSelect: (checkbox) {
            final keyboard = HardwareKeyboard.instance;
            browser.selectionChanged(
              tab,
              row.key,
              toggle: checkbox || keyboard.isControlPressed,
              extend: keyboard.isShiftPressed,
            );
          },
          onOpen: row.isFolder ? () => browser.go(tab, row.key) : null,
          shaded: index.isOdd,
          fileOperationsEnabled:
              browser.connectionFor(tab.target.connectionId)?.credentials !=
              null,
          downloadEnabled:
              !_choosingDownloadLocation &&
              browser.connectionFor(tab.target.connectionId)?.credentials !=
                  null,
          onAction: (action) => _rowAction(tab, row, action),
        );
      },
    );
  }

  Future<void> _operateOnFiles(
    BrowserTab tab,
    List<ObjectRow> rows,
    ObjectOperation operation,
  ) => showObjectOperation(
    context,
    browser,
    tab,
    rows,
    operation,
    onRunning: (stopAndWait) => _stopFileOperation = stopAndWait,
  );

  Future<void> _rowAction(
    BrowserTab tab,
    ObjectRow row,
    _RowAction action,
  ) async {
    switch (action) {
      case _RowAction.open:
        browser.go(tab, row.key);
      case _RowAction.tab:
        browser.open(tab.target, prefix: row.key, newTab: true);
      case _RowAction.download:
        await _download(tab, [row]);
      case _RowAction.copyTo || _RowAction.moveTo || _RowAction.rename:
        await _operateOnFiles(
          tab,
          [row],
          switch (action) {
            _RowAction.copyTo => ObjectOperation.copy,
            _RowAction.moveTo => ObjectOperation.move,
            _ => ObjectOperation.rename,
          },
        );
      case _RowAction.copy:
        await _copy(tosAddress(tab.target.bucket, row.key));
      case _RowAction.delete:
        await _delete(tab, row);
    }
  }

  Widget _notice(
    BuildContext context,
    String title,
    String message, {
    Widget? action,
  }) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.info_outline, color: colors.onErrorContainer, size: 16),
            const SizedBox(width: 10),
            Expanded(
              child: SelectableText(
                '$title\n$message',
                style: TextStyle(fontSize: 12, color: colors.onErrorContainer),
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }

  Widget _transferPanel(BuildContext context, double availableHeight) =>
      ListenableBuilder(
        listenable: _transfers,
        builder: (context, _) {
          final colors = Theme.of(context).colorScheme;
          final entries = _transfers.entries;
          if (entries.isEmpty && !_queueOpen) return const SizedBox.shrink();
          final running = _transfers.activeCount;
          // Leave room for the file toolbar, columns and a few rows above the panel.
          final maxHeight = (availableHeight - 210).clamp(0.0, double.infinity);
          final minHeight = maxHeight.clamp(0.0, 88.0);
          final initialHeight = (availableHeight * .32).clamp(0.0, 240.0);
          final height = (_transferListHeight ?? initialHeight).clamp(
            minHeight,
            maxHeight,
          );
          void resizeBy(double delta) {
            setState(() {
              final current = (_transferListHeight ?? height).clamp(
                minHeight,
                maxHeight,
              );
              _transferListHeight = (current + delta).clamp(
                minHeight,
                maxHeight,
              );
            });
          }

          return DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              border: Border(top: BorderSide(color: colors.outlineVariant)),
            ),
            child: Column(
              children: [
                if (_queueOpen && maxHeight > minHeight)
                  MouseRegion(
                    cursor: SystemMouseCursors.resizeUpDown,
                    child: Semantics(
                      label: '调整传输队列高度',
                      onIncrease: () => resizeBy(24),
                      onDecrease: () => resizeBy(-24),
                      child: GestureDetector(
                        key: const Key('transfer-resize-handle'),
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragStart: (_) =>
                            _transferListHeight = height,
                        onVerticalDragUpdate: (event) =>
                            resizeBy(-event.delta.dy),
                        child: SizedBox(
                          width: double.infinity,
                          height: 12,
                          child: Center(
                            child: Container(
                              width: 30,
                              height: 3,
                              decoration: BoxDecoration(
                                color: colors.outline,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _queueOpen = !_queueOpen),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _queueOpen
                                    ? Icons.expand_more
                                    : Icons.chevron_right,
                                size: 18,
                              ),
                              const SizedBox(width: 7),
                              const Text(
                                '传输队列',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (entries.isNotEmpty) ...[
                                const SizedBox(width: 9),
                                Text(
                                  running == 0
                                      ? '${entries.length} 项'
                                      : '$running 项进行中',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_queueOpen && _showHistory && _historyFocus != null)
                      TextButton(
                        onPressed: () => setState(() => _historyFocus = null),
                        child: const Text('全部历史'),
                      ),
                    if (_queueOpen && widget.history != null)
                      TextButton(
                        onPressed: () => setState(() {
                          _showHistory = !_showHistory;
                          _historyFocus = null;
                          if (_showHistory) _hasUnreadTransfers = false;
                        }),
                        child: Text(
                          _showHistory
                              ? '返回队列'
                              : _hasUnreadTransfers
                              ? '历史 · 有新记录'
                              : '历史',
                        ),
                      ),
                    if (_queueOpen &&
                        !_showHistory &&
                        entries.any((entry) => entry.isFinished))
                      TextButton(
                        onPressed: () {
                          _expandedTransfers.removeWhere(
                            (folder) => folder.isFinished,
                          );
                          _transfers.removeFinished();
                        },
                        child: const Text('移出已结束'),
                      ),
                    const SizedBox(width: 13),
                  ],
                ),
                if (_queueOpen)
                  SizedBox(
                    key: const Key('transfer-list-viewport'),
                    height: height,
                    child: _showHistory && widget.history != null
                        ? TransferHistoryView(
                            key: ValueKey(_historyFocus),
                            focusId: _historyFocus,
                            history: widget.history!,
                            onResume: (record) => _report(() async {
                              if (await _transfers.resumeRecord(
                                    record,
                                    browser.clientFor,
                                    restart: record.mustRestartUpload,
                                  ) &&
                                  mounted) {
                                setState(() => _showHistory = false);
                              }
                            }),
                            onDiscard: (record) => _report(
                              () => _transfers.discardRecord(
                                record,
                                clientFor: browser.clientFor,
                              ),
                            ),
                            onClear: (id) {
                              _expandedTransfers.removeWhere(
                                (folder) =>
                                    !folder.isActive &&
                                    (id == null || folder.id == id),
                              );
                              _transfers.forgetHistory(id);
                            },
                          )
                        : entries.isEmpty
                        ? const Center(child: Text('暂无传输任务'))
                        : _transferList(context, entries),
                  ),
              ],
            ),
          );
        },
      );

  Widget _transferList(BuildContext context, List<TransferEntry> entries) {
    // Index only the top-level tasks; child rows are built on demand even for
    // an expanded folder containing tens of thousands of files.
    final starts = <int>[];
    var length = 0;
    for (final entry in entries) {
      starts.add(length++);
      if (entry is FolderTransfer && _expandedTransfers.contains(entry)) {
        length += entry.files.length;
      }
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(19, 2, 19, 7),
      itemCount: length,
      itemBuilder: (context, index) {
        var lower = 0;
        var upper = starts.length;
        while (lower + 1 < upper) {
          final middle = (lower + upper) ~/ 2;
          if (starts[middle] <= index) {
            lower = middle;
          } else {
            upper = middle;
          }
        }
        final entry = entries[lower];
        final offset = index - starts[lower];
        final row = switch (entry) {
          TransferTask() => _task(context, entry),
          FolderTransfer() when offset == 0 => _folderTask(context, entry),
          FolderTransfer() => Padding(
            padding: const EdgeInsets.only(left: 28),
            child: _task(
              context,
              entry.files[offset - 1],
              relativeTo: entry.prefix,
            ),
          ),
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [if (index != 0) const Divider(), row],
        );
      },
    );
  }

  Widget _folderTask(BuildContext context, FolderTransfer folder) {
    final colors = Theme.of(context).colorScheme;
    final expanded = _expandedTransfers.contains(folder);
    final state = folder.state;
    final description = switch (state) {
      TransferState.scanning =>
        '正在扫描${folder.uploading ? '本地' : ' TOS '}目录 · 已发现 ${folder.discovered} 个文件',
      TransferState.preparing =>
        folder.uploading
            ? '正在保存上传清单 · ${folder.discovered} 项'
            : '正在准备本地目录 · ${folder.discovered} 个文件',
      TransferState.queued when folder.files.isEmpty => '等待扫描目录',
      TransferState.complete when folder.files.isEmpty => '已保存空目录',
      _ =>
        '${_transferStateLabel(state)} · ${folder.completed} / ${folder.discovered} 项'
            ' · ${bytesLabel(folder.bytes)} / ${bytesLabel(folder.total)}'
            '${folder.failed > 0 ? ' · ${folder.failed} 项待处理' : ''}'
            '${folder.skipped > 0 ? ' · ${folder.skipped} 项跳过' : ''}'
            '${folder.cancelled > 0 ? ' · ${folder.cancelled} 项已取消' : ''}'
            '${folder.detail == null ? '' : '\n${folder.detail}'}',
    };
    final progress = state == TransferState.running && folder.total > 0
        ? (folder.bytes / folder.total).clamp(0.0, 1.0)
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 27,
            child: IconButton(
              tooltip: expanded ? '收起目录任务' : '展开目录任务',
              onPressed: folder.files.isEmpty
                  ? null
                  : () {
                      setState(() {
                        if (expanded) {
                          _expandedTransfers.remove(folder);
                        } else {
                          _expandedTransfers.add(folder);
                        }
                      });
                    },
              icon: Icon(
                expanded ? Icons.expand_more : Icons.chevron_right,
                size: 16,
              ),
            ),
          ),
          Icon(
            folder.uploading
                ? Icons.drive_folder_upload_outlined
                : Icons.folder_outlined,
            color: colors.primary,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: folder.address,
                  child: Text(
                    folder.address,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  description,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (folder.isActive && state != TransferState.queued)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 2,
                    ),
                  ),
              ],
            ),
          ),
          if (folder.canResume)
            TextButton(
              onPressed: () => _report(() async {
                if (folder.uploading &&
                    folder.failed > 0 &&
                    !_expandedTransfers.contains(folder)) {
                  setState(() => _expandedTransfers.add(folder));
                }
                await _transfers.resumeTransfer(
                  folder,
                  browser.clientFor(folder.target),
                );
              }),
              child: Text(
                folder.state == TransferState.paused ? '继续' : '重试失败项',
              ),
            ),
          if (folder.canPause)
            IconButton(
              tooltip: '暂停整个目录',
              onPressed: () => _transfers.pause(folder),
              icon: const Icon(Icons.pause_rounded, size: 17),
            ),
          if (folder.canCancel)
            IconButton(
              tooltip: '取消整个目录',
              onPressed: () => _report(() async {
                if (folder.uploading &&
                    !await confirm(
                      context,
                      '取消目录上传？',
                      '已经上传的对象会保留，未完成的分片会清理。',
                      '取消上传',
                    )) {
                  return;
                }
                if (mounted) await _transfers.cancelFolder(folder);
              }),
              icon: const Icon(Icons.close, size: 17),
            ),
        ],
      ),
    );
  }

  String _transferStateLabel(TransferState state) => switch (state) {
    TransferState.queued => '等待',
    TransferState.scanning => '正在扫描',
    TransferState.preparing => '正在准备',
    TransferState.connecting => '正在连接 TOS',
    TransferState.running => '传输中',
    TransferState.committing => '正在提交',
    TransferState.conflict => '同名文件',
    TransferState.failed => '失败',
    TransferState.cancelling => '正在取消',
    TransferState.pausing => '正在暂停',
    TransferState.paused => '已暂停',
    TransferState.sourceChanged => '源对象已变化',
    TransferState.uploadExpired => '上传会话已失效',
    TransferState.waitingForLogin => '等待登录',
    TransferState.cancelled => '已取消',
    TransferState.complete => '已完成',
    TransferState.skipped => '已跳过',
    TransferState.unknown => '结果待确认',
  };

  Widget _task(BuildContext context, TransferTask task, {String? relativeTo}) {
    final colors = Theme.of(context).colorScheme;
    final state = switch (task.state) {
      TransferState.sourceChanged when task.uploading => '源文件已变化',
      TransferState.preparing when task.uploading => '正在校验源文件',
      _ => _transferStateLabel(task.state),
    };
    final total = task.total;
    final progress = total == null || total <= 0
        ? null
        : (task.bytes / total).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(
            task.uploading ? Icons.upload_outlined : Icons.download_outlined,
            size: 19,
            color: colors.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tooltip(
                  message: task.savedPath ?? task.address,
                  child: Text(
                    relativeTo == null
                        ? task.address
                        : task.key.substring(relativeTo.length),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  task.detail ??
                      '$state · ${bytesLabel(task.bytes)} / ${bytesLabel(total)}'
                          '${task.speed > 0 && task.state == TransferState.running ? ' · ${bytesLabel(task.speed.round())}/s' : ''}',
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 11,
                  ),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
                if (task.state == TransferState.connecting ||
                    task.state == TransferState.running ||
                    task.state == TransferState.committing)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: LinearProgressIndicator(
                      value: task.state == TransferState.connecting
                          ? null
                          : progress,
                      minHeight: 2,
                    ),
                  ),
              ],
            ),
          ),
          if (task.state == TransferState.conflict)
            TextButton(
              onPressed: () => _resolve(task),
              child: const Text('处理同名文件'),
            ),
          if ((task.state == TransferState.failed && task.canRetry) ||
              task.canResume)
            TextButton(
              onPressed: () => _report(() async {
                _transfers.retry(task, browser.clientFor(task.target));
              }),
              child: Text(
                task.canCheckUpload
                    ? '检查上传结果'
                    : task.state == TransferState.paused
                    ? '继续'
                    : '重试',
              ),
            ),
          if (task.canRestart)
            TextButton(
              onPressed: () => _report(() async {
                if (!await confirm(
                      context,
                      task.uploading ? '重新上传？' : '从头下载？',
                      task.uploading ? '原分片会话将清理，将按本地文件重新上传。' : '此文件的下载断点将清除。',
                      task.uploading ? '重新上传' : '重新下载',
                    ) ||
                    !mounted) {
                  return;
                }
                final client = browser.clientFor(task.target);
                if (task.uploading) {
                  await _transfers.restartUpload(task, client);
                } else {
                  _transfers.restartDownload(task, client);
                }
              }),
              child: Text(task.uploading ? '重新上传' : '重新下载'),
            ),
          if (task.canPause)
            IconButton(
              tooltip: '暂停任务',
              onPressed: () => _transfers.pause(task),
              icon: const Icon(Icons.pause_rounded, size: 17),
            ),
          if (task.canCancel)
            IconButton(
              tooltip: '取消任务',
              onPressed: () => _report(() async {
                if (task.canCheckUpload &&
                    !await confirm(
                      context,
                      '放弃上传？',
                      '将清理未提交的分片，已提交的对象会保留。',
                      '放弃上传',
                    )) {
                  return;
                }
                if (mounted) await _transfers.cancel(task);
              }),
              icon: const Icon(Icons.close, size: 17),
            ),
        ],
      ),
    );
  }
}

class _FileColumns extends StatelessWidget {
  const _FileColumns({
    required this.selection,
    required this.name,
    required this.size,
    required this.modified,
    required this.storage,
    required this.action,
    this.onTap,
    this.onDoubleTap,
  });
  final Widget selection;
  final Widget name;
  final Widget size;
  final Widget modified;
  final Widget storage;
  final Widget action;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final cells = Row(
        children: [
          Expanded(child: name),
          const SizedBox(width: 9),
          SizedBox(width: 70, child: size),
          if (constraints.maxWidth >= 385) ...[
            const SizedBox(width: 12),
            SizedBox(width: 123, child: modified),
          ],
          if (constraints.maxWidth >= 570) SizedBox(width: 90, child: storage),
        ],
      );
      return Row(
        children: [
          SizedBox(width: 28, child: selection),
          const SizedBox(width: 5),
          Expanded(
            child: onTap == null
                ? cells
                : SizedBox(
                    height: 30,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      hoverColor: Colors.transparent,
                      onTap: onTap,
                      onDoubleTap: onDoubleTap,
                      child: cells,
                    ),
                  ),
          ),
          const SizedBox(width: 4),
          SizedBox(width: 30, child: action),
        ],
      );
    },
  );
}

class _FileCheckbox extends StatelessWidget {
  const _FileCheckbox({
    required this.tooltip,
    required this.value,
    required this.onChanged,
    this.tristate = false,
  });

  final String tooltip;
  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final bool tristate;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Checkbox(
      value: value,
      tristate: tristate,
      semanticLabel: tooltip,
      onChanged: onChanged,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(3)),
      side: BorderSide(color: Theme.of(context).colorScheme.outline),
      splashRadius: 0,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    ),
  );
}

enum _RowAction {
  open('打开目录', Icons.folder_open_outlined),
  tab('在新标签页打开', Icons.tab_outlined),
  download('下载', Icons.download_outlined),
  copyTo('复制到', Icons.copy_outlined),
  moveTo('移动到', Icons.drive_file_move_outlined),
  rename('重命名', Icons.edit_outlined),
  copy('复制 TOS 地址', Icons.content_copy_outlined),
  delete('删除文件', Icons.delete_outline);

  const _RowAction(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _FileRow extends StatefulWidget {
  static const double extent = 36;

  const _FileRow({
    required super.key,
    required this.row,
    required this.prefix,
    required this.selected,
    required this.onSelect,
    required this.onOpen,
    required this.shaded,
    required this.downloadEnabled,
    required this.fileOperationsEnabled,
    required this.onAction,
  });

  final ObjectRow row;
  final String prefix;
  final bool selected;
  final ValueChanged<bool> onSelect;
  final VoidCallback? onOpen;
  final bool shaded;
  final bool downloadEnabled;
  final bool fileOperationsEnabled;
  final ValueChanged<_RowAction> onAction;

  @override
  State<_FileRow> createState() => _FileRowState();
}

class _FileRowState extends State<_FileRow> {
  bool _hovered = false;
  bool _focused = false;
  bool _menuOpen = false;

  @override
  Widget build(BuildContext context) {
    final folder = widget.row.isFolder;
    return MenuAnchor(
      consumeOutsideTap: true,
      style: desktopMenuStyle(context),
      onOpen: () => setState(() => _menuOpen = true),
      onClose: () {
        if (mounted) setState(() => _menuOpen = false);
      },
      menuChildren: [
        for (final action in _RowAction.values)
          if (switch (action) {
            _RowAction.open || _RowAction.tab => folder,
            _RowAction.delete => !folder,
            _RowAction.copyTo => widget.fileOperationsEnabled,
            _RowAction.moveTo ||
            _RowAction.rename => !folder && widget.fileOperationsEnabled,
            _ => true,
          })
            MenuItemButton(
              style: desktopMenuItemStyle(context),
              autofocus:
                  action ==
                  (folder
                      ? _RowAction.open
                      : widget.downloadEnabled
                      ? _RowAction.download
                      : _RowAction.copy),
              leadingIcon: Icon(action.icon, size: 16),
              onPressed:
                  action == _RowAction.download && !widget.downloadEnabled
                  ? null
                  : () => widget.onAction(action),
              child: Text(
                action == _RowAction.download && folder ? '下载目录' : action.label,
              ),
            ),
      ],
      builder: (context, menu, _) => _content(context, menu),
    );
  }

  Widget _content(BuildContext context, MenuController menu) {
    final colors = Theme.of(context).colorScheme;
    final row = widget.row;
    final name = row.nameAt(widget.prefix);
    final background = Color.alphaBlend(
      colors.onSurface.withValues(
        alpha: _hovered
            ? .05
            : widget.shaded
            ? .025
            : 0,
      ),
      colors.surface,
    );
    void openMenu(Offset position) {
      final box = context.findRenderObject()! as RenderBox;
      menu.open(position: box.globalToLocal(position));
    }

    const radius = BorderRadius.all(Radius.circular(7));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (value) => setState(() => _focused = value),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Material(
            key: const Key('file-row-surface'),
            color: widget.selected || _menuOpen
                ? colors.primaryContainer
                : background,
            borderRadius: radius,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onSecondaryTapDown: (event) => openMenu(event.globalPosition),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: DefaultTextStyle(
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                    fontFamily: 'MiSans',
                    fontFamilyFallback: const ['Microsoft YaHei UI', 'Segoe UI'],
                  ),
                  child: _FileColumns(
                    onTap: () => widget.onSelect(false),
                    onDoubleTap: widget.onOpen,
                    selection: _FileCheckbox(
                      tooltip: widget.selected ? '取消选择 $name' : '选择 $name',
                      value: widget.selected,
                      onChanged: (_) => widget.onSelect(true),
                    ),
                    name: Row(
                      children: [
                        Icon(
                          row.isFolder
                              ? Icons.folder_outlined
                              : Icons.description_outlined,
                          color: row.isFolder
                              ? colors.primary
                              : colors.onSurfaceVariant,
                          size: 17,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Tooltip(
                            message: name,
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.onSurface,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    size: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Text(
                        row.isFolder ? '' : bytesLabel(row.size),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    modified: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        row.isFolder
                            ? ''
                            : row.modified?.toLocal().toString().substring(
                                    0,
                                    16,
                                  ) ??
                                  '—',
                        maxLines: 1,
                      ),
                    ),
                    storage: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        row.isFolder ? '' : row.storage ?? '—',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    action: Opacity(
                      opacity: _hovered || _focused || _menuOpen ? 1 : 0,
                      child: Builder(
                        builder: (context) => IconButton(
                          tooltip: '操作 $name',
                          onPressed: () {
                            final box =
                                context.findRenderObject()! as RenderBox;
                            if (menu.isOpen) {
                              menu.close();
                            } else {
                              openMenu(
                                box.localToGlobal(
                                  box.size.bottomLeft(Offset.zero),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.more_horiz, size: 17),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
