import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'browser.dart';
import 'dialogs.dart';
import 'models.dart';
import 'transfers.dart';

class WorkspaceScreen extends StatefulWidget {
  const WorkspaceScreen({super.key, required this.browser});
  final BrowserController browser;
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
  late final AppLifecycleListener _lifecycle;
  BrowserTab? _lastTab;
  String? _lastPrefix;
  String? _lastSearch;
  Timer? _searchTimer;
  bool _queueOpen = false;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _transfers = TransferQueue(
      onUploaded: (task) {
        for (final tab in browser.tabs.where(
          (tab) =>
              tab.target.connectionId == task.target.connectionId &&
              tab.target.bucket == task.target.bucket &&
              task.key.substring(0, task.key.lastIndexOf('/') + 1) ==
                  tab.prefix,
        )) {
          unawaited(browser.refresh(tab));
        }
      },
    );
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        if (!_transfers.hasPending || !mounted) return AppExitResponse.exit;
        if (!await confirm(
          context,
          '退出 TakeTOS？',
          '退出前会取消队列中的任务并尝试清理未合并的分片。',
          '取消任务并退出',
        )) {
          return AppExitResponse.cancel;
        }
        await _transfers.cancelPending();
        if (_transfers.hasPending && mounted) {
          return await confirm(
                context,
                '仍有待确认的传输',
                '有分片未能清理，或服务端是否已合并仍需确认。',
                '仍然退出',
              )
              ? AppExitResponse.exit
              : AppExitResponse.cancel;
        }
        return AppExitResponse.exit;
      },
    );
    browser.addListener(_syncFields);
    _syncFields();
  }

  void _syncFields() {
    final tab = browser.active;
    if (_lastTab != tab || _lastPrefix != tab?.prefix) {
      _searchTimer?.cancel();
      _address.text = tab == null
          ? ''
          : tosAddress(tab.target.bucket, tab.prefix);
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

  Future<void> _edit([Connection? existing]) async {
    final updated = await editConnection(context, existing);
    if (updated != null && mounted) await browser.saveConnection(updated);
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
      if (browser.connections.isEmpty) {
        await _edit();
        if (!mounted || browser.connections.isEmpty) return;
      }
      final profile = browser.connections.length == 1
          ? browser.connections.single
          : await _choose(
              '选择连接',
              browser.connections,
              (profile) => profile.name,
            );
      if (!mounted) return;
      if (profile == null) return;
      final directory = parsed.key.isEmpty || parsed.key.endsWith('/')
          ? parsed.key
          : parsed.key.substring(0, parsed.key.lastIndexOf('/') + 1);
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
                '${browser.connectionFor(target.connectionId)?.name ?? ''} · ${target.region}',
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
    if (browser.connections.isEmpty) {
      unawaited(_edit());
      return;
    }
    _addressFocus.requestFocus();
    _address.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _address.text.length,
    );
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

  Future<void> _enqueueUpload(
    BucketTarget target,
    String prefix,
    Iterable<String> paths,
  ) async {
    if (paths.isEmpty) return;
    final client = browser.clientFor(target);
    final tasks = <TransferTask>[];
    var skipped = 0;
    for (final path in paths) {
      if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
        skipped++;
        continue;
      }
      tasks.add(
        TransferTask.upload(target, '$prefix${p.basename(path)}', path, client),
      );
    }
    if (!mounted) return;
    if (skipped != 0) _toast('已跳过 $skipped 个目录或不可用文件。');
    if (tasks.isNotEmpty) {
      setState(() => _queueOpen = true);
      _transfers.add(tasks);
    }
  }

  Future<void> _download(BrowserTab tab, Iterable<ObjectRow> rows) =>
      _report(() async {
        final selected = rows.where((row) => !row.isFolder).toList();
        if (selected.isEmpty) return;
        final client = browser.clientFor(tab.target);
        final folder = await getDirectoryPath(confirmButtonText: '下载到这里');
        if (folder == null || !mounted) return;
        setState(() => _queueOpen = true);
        _transfers.add(
          selected.map(
            (row) => TransferTask.download(
              tab.target,
              row.key,
              folder,
              client,
              row.size,
            ),
          ),
        );
      });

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
              body: Row(
                children: [
                  SizedBox(width: 238, child: _sidebar(context)),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: Column(
                      children: [
                        _tabs(context),
                        _locationBar(context, active),
                        if (browser.settingsError != null)
                          _notice(
                            context,
                            '本地配置读写失败',
                            describeError(browser.settingsError!),
                          ),
                        Expanded(
                          child: active == null
                              ? _emptyWorkspace(context)
                              : _browserView(context, active),
                        ),
                        _transferPanel(context),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _sidebar(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 15, 12, 17),
            child: Row(
              children: [
                Container(
                  width: 33,
                  height: 33,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.cloud_queue_rounded,
                    size: 20,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 11),
                const Text(
                  'TakeTOS',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(17, 2, 9, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '存储连接',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '新建连接',
                  onPressed: _edit,
                  icon: const Icon(Icons.add, size: 19),
                ),
              ],
            ),
          ),
          Expanded(
            child: browser.restoring
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    children: [
                      if (browser.connections.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(9, 8, 9, 4),
                          child: Text(
                            '已连接的账号和桶会显示在这里。',
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      for (final profile in browser.connections)
                        _connection(context, profile),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _connection(BuildContext context, Connection profile) {
    final colors = Theme.of(context).colorScheme;
    final targets = browser.targetsFor(profile);
    final error = browser.connectionErrors[profile.id];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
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
                  profile.name,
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
    return Tooltip(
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
                  const PopupMenuItem(value: 'forget', child: Text('从侧栏移除路径')),
              ],
            );
            if (!mounted) return;
            if (choice == 'tab') browser.open(target, newTab: true);
            if (choice == 'copy') await _copy(target.address);
            if (choice == 'forget') browser.removeTarget(target);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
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
    );
  }

  RelativeRect _menuPosition(Offset point) => RelativeRect.fromSize(
    Rect.fromLTWH(point.dx, point.dy, 1, 1),
    MediaQuery.sizeOf(context),
  );

  Widget _tabs(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: 49,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      padding: const EdgeInsets.fromLTRB(11, 7, 9, 0),
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final tab in browser.tabs)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: _tab(context, tab),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: _focusAddress,
            tooltip: '打开 TOS 地址 (Ctrl+L)',
            icon: const Icon(Icons.add, size: 19),
          ),
        ],
      ),
    );
  }

  Widget _tab(BuildContext context, BrowserTab tab) {
    final colors = Theme.of(context).colorScheme;
    final selected = browser.active == tab;
    final folder = tab.prefix
        .split('/')
        .where((part) => part.isNotEmpty)
        .lastOrNull;
    return Tooltip(
      message: tosAddress(tab.target.bucket, tab.prefix),
      child: Material(
        color: selected ? colors.surface : Colors.transparent,
        shape: RoundedRectangleBorder(
          side: BorderSide(
            color: selected ? colors.outlineVariant : Colors.transparent,
          ),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
        ),
        child: InkWell(
          onTap: () => browser.activate(tab),
          child: SizedBox(
            width: 188,
            child: Row(
              children: [
                const SizedBox(width: 11),
                Icon(
                  folder == null
                      ? Icons.storage_rounded
                      : Icons.folder_outlined,
                  size: 16,
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 7),
                Expanded(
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
                  visualDensity: VisualDensity.compact,
                  onPressed: () => browser.close(tab),
                  icon: const Icon(Icons.close, size: 15),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _locationBar(BuildContext context, BrowserTab? tab) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 18, 7),
      child: Row(
        children: [
          IconButton(
            tooltip: '后退 (Alt+左箭头)',
            onPressed: tab?.canBack == true ? () => browser.back(tab!) : null,
            icon: const Icon(Icons.arrow_back, size: 18),
          ),
          IconButton(
            tooltip: '前进 (Alt+右箭头)',
            onPressed: tab?.canForward == true
                ? () => browser.forward(tab!)
                : null,
            icon: const Icon(Icons.arrow_forward, size: 18),
          ),
          IconButton(
            tooltip: '刷新 (F5)',
            onPressed: tab == null ? null : () => browser.refresh(tab),
            icon: const Icon(Icons.refresh, size: 18),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: TextField(
              key: const Key('tos-address'),
              controller: _address,
              focusNode: _addressFocus,
              onSubmitted: _openAddress,
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                hintText: '粘贴 TOS 地址并回车',
                prefixIcon: Icon(Icons.link, size: 18),
              ),
            ),
          ),
          if (tab != null) ...[
            const SizedBox(width: 8),
            IconButton(
              tooltip: '复制当前目录地址',
              onPressed: () => _copy(tosAddress(tab.target.bucket, tab.prefix)),
              icon: Icon(
                Icons.content_copy_rounded,
                size: 17,
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _emptyWorkspace(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Icon(
              Icons.folder_open_rounded,
              size: 28,
              color: colors.primary,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            browser.connections.isEmpty ? '连接到 TOS' : '打开一个存储桶',
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            browser.connections.isEmpty
                ? '添加凭证后即可浏览和传输资产。'
                : '从侧栏选一个桶，或在地址栏打开 TOS 路径。',
            style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
          ),
          const SizedBox(height: 19),
          FilledButton.icon(
            onPressed: browser.connections.isEmpty ? _edit : _focusAddress,
            icon: Icon(
              browser.connections.isEmpty ? Icons.add : Icons.link,
              size: 17,
            ),
            label: Text(browser.connections.isEmpty ? '新建连接' : '打开 TOS 地址'),
          ),
        ],
      ),
    );
  }

  Widget _browserView(BuildContext context, BrowserTab tab) {
    final colors = Theme.of(context).colorScheme;
    final selection = tab.rows
        .where((row) => tab.selected.contains(row.key) && !row.isFolder)
        .toList();
    final profile = browser.connectionFor(tab.target.connectionId);
    final connected = profile?.credentials != null;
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
                padding: const EdgeInsets.fromLTRB(22, 6, 22, 8),
                child: Row(
                  children: [
                    Expanded(child: _breadcrumbs(context, tab)),
                    const SizedBox(width: 14),
                    Text(
                      tab.target.region,
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(21, 0, 21, 13),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return Wrap(
                      spacing: 8,
                      runSpacing: 7,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: connected
                              ? () => _selectUpload(tab)
                              : null,
                          icon: const Icon(Icons.upload_outlined, size: 17),
                          label: const Text('上传'),
                        ),
                        OutlinedButton.icon(
                          onPressed: selection.isEmpty
                              ? null
                              : () => _download(tab, selection),
                          icon: const Icon(Icons.download_outlined, size: 17),
                          label: Text(
                            selection.length > 1
                                ? '下载 (${selection.length})'
                                : '下载',
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: connected ? () => _newFolder(tab) : null,
                          icon: const Icon(
                            Icons.create_new_folder_outlined,
                            size: 17,
                          ),
                          label: const Text('新建目录'),
                        ),
                        SizedBox(
                          width: constraints.maxWidth >= 560 ? 200 : 165,
                          child: TextField(
                            controller: _search,
                            focusNode: _searchFocus,
                            style: const TextStyle(fontSize: 12),
                            decoration: const InputDecoration(
                              hintText: '按文件名前缀查找',
                              prefixIcon: Icon(Icons.search, size: 17),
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
                        ),
                      ],
                    );
                  },
                ),
              ),
              if (tab.loading)
                const LinearProgressIndicator(minHeight: 2)
              else
                const Divider(),
              _columnHeader(colors),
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
                  '${tab.rows.length} 项${tab.selected.isEmpty ? '' : ' · 已选 ${tab.selected.length} 项'}',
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

  Widget _breadcrumbs(BuildContext context, BrowserTab tab) {
    final colors = Theme.of(context).colorScheme;
    final parts = tab.prefix.substring(tab.target.root.length).split('/');
    var prefix = tab.target.root;
    final trail = <({String label, String prefix})>[
      (
        label: tab.target.root.isEmpty
            ? tab.target.bucket
            : '${tab.target.bucket}/${tab.target.root}',
        prefix: prefix,
      ),
    ];
    for (final part in parts.take(parts.length - 1)) {
      prefix = '$prefix$part/';
      trail.add((label: part.isEmpty ? '/' : part, prefix: prefix));
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final crumb in trail) ...[
            if (crumb != trail.first)
              Icon(
                Icons.chevron_right,
                size: 15,
                color: colors.onSurfaceVariant,
              ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: crumb == trail.last
                    ? colors.onSurface
                    : colors.onSurfaceVariant,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(0, 31),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => browser.go(tab, crumb.prefix),
              child: Text(
                crumb.label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: crumb == trail.last
                      ? FontWeight.w700
                      : FontWeight.w400,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _columnHeader(ColorScheme colors) => ColoredBox(
    color: colors.surfaceContainerLow,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(23, 9, 23, 9),
      child: DefaultTextStyle(
        style: TextStyle(
          color: colors.onSurfaceVariant,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
        child: const _FileColumns(
          name: Text('名称'),
          size: Text('大小'),
          modified: Text('修改时间'),
          storage: Text('存储类型'),
        ),
      ),
    ),
  );

  Widget _fileList(BuildContext context, BrowserTab tab) {
    if (tab.rows.isEmpty &&
        !tab.loading &&
        tab.error == null &&
        tab.next.isEmpty) {
      return Center(child: Text(tab.search.isEmpty ? '此目录暂无文件' : '没有匹配的名称'));
    }
    return ListView.builder(
      key: PageStorageKey((tab, tab.prefix)),
      itemCount: tab.rows.length + (tab.next.isEmpty ? 0 : 1),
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
        final selected = tab.selected.contains(row.key);
        final colors = Theme.of(context).colorScheme;
        return Material(
          color: selected ? colors.primaryContainer : colors.surface,
          child: InkWell(
            onTap: () => browser.selectionChanged(
              tab,
              row.key,
              toggle: HardwareKeyboard.instance.isControlPressed,
            ),
            onDoubleTap: row.isFolder ? () => browser.go(tab, row.key) : null,
            onSecondaryTapDown: (event) =>
                _rowMenu(tab, row, event.globalPosition),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(23, 7, 23, 7),
              child: DefaultTextStyle(
                style: TextStyle(
                  fontSize: 12,
                  color: colors.onSurfaceVariant,
                  fontFamily: 'Segoe UI',
                ),
                child: _FileColumns(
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
                      const SizedBox(width: 9),
                      Expanded(
                        child: Tooltip(
                          message: row.nameAt(tab.prefix),
                          child: Text(
                            row.nameAt(tab.prefix),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  size: Text(bytesLabel(row.isFolder ? null : row.size)),
                  modified: Text(
                    row.modified?.toLocal().toString().substring(0, 16) ?? '—',
                    maxLines: 1,
                  ),
                  storage: Text(
                    row.storage ?? '—',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _rowMenu(BrowserTab tab, ObjectRow row, Offset position) async {
    final choice = await showMenu<String>(
      context: context,
      position: _menuPosition(position),
      items: [
        if (row.isFolder)
          const PopupMenuItem(value: 'open', child: Text('打开目录')),
        if (row.isFolder)
          const PopupMenuItem(value: 'tab', child: Text('在新标签页打开')),
        if (!row.isFolder)
          const PopupMenuItem(value: 'download', child: Text('下载')),
        const PopupMenuItem(value: 'copy', child: Text('复制 TOS 地址')),
        if (!row.isFolder)
          const PopupMenuItem(value: 'delete', child: Text('删除文件')),
      ],
    );
    if (!mounted) return;
    switch (choice) {
      case 'open':
        browser.go(tab, row.key);
      case 'tab':
        browser.open(tab.target, prefix: row.key, newTab: true);
      case 'download':
        await _download(tab, [row]);
      case 'copy':
        await _copy(tosAddress(tab.target.bucket, row.key));
      case 'delete':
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

  Widget _transferPanel(BuildContext context) => ListenableBuilder(
    listenable: _transfers,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final tasks = _transfers.tasks;
      final running = tasks
          .where(
            (task) =>
                task.state == TransferState.running ||
                task.state == TransferState.committing ||
                task.state == TransferState.queued,
          )
          .length;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          border: Border(top: BorderSide(color: colors.outlineVariant)),
        ),
        child: Column(
          children: [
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
                          if (tasks.isNotEmpty) ...[
                            const SizedBox(width: 9),
                            Text(
                              running == 0
                                  ? '${tasks.length} 项'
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
                if (_queueOpen &&
                    tasks.any(
                      (task) =>
                          task.state == TransferState.complete ||
                          task.state == TransferState.cancelled,
                    ))
                  TextButton(
                    onPressed: _transfers.removeFinished,
                    child: const Text('清空已结束'),
                  ),
                const SizedBox(width: 13),
              ],
            ),
            if (_queueOpen)
              SizedBox(
                height: (MediaQuery.sizeOf(context).height * .28).clamp(
                  80,
                  208,
                ),
                child: tasks.isEmpty
                    ? const Center(child: Text('暂无传输任务'))
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(19, 2, 19, 7),
                        itemCount: tasks.length,
                        separatorBuilder: (_, _) => const Divider(),
                        itemBuilder: (context, index) =>
                            _task(context, tasks[index]),
                      ),
              ),
          ],
        ),
      );
    },
  );

  Widget _task(BuildContext context, TransferTask task) {
    final colors = Theme.of(context).colorScheme;
    final state = switch (task.state) {
      TransferState.queued => '等待',
      TransferState.running => '传输中',
      TransferState.committing => '正在提交',
      TransferState.conflict => '同名文件',
      TransferState.failed => '失败',
      TransferState.cancelling => '正在取消',
      TransferState.cancelled => '已取消',
      TransferState.complete => '已完成',
      TransferState.unknown => '结果待确认',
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
                    task.address,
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
                if (task.state == TransferState.running ||
                    task.state == TransferState.committing)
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
          if (task.state == TransferState.conflict)
            TextButton(
              onPressed: () => _resolve(task),
              child: const Text('处理同名文件'),
            ),
          if (task.state == TransferState.failed)
            TextButton(
              onPressed: () => _report(() async {
                _transfers.retry(task, browser.clientFor(task.target));
              }),
              child: const Text('重试'),
            ),
          if (task.canCancel)
            IconButton(
              tooltip: '取消任务',
              onPressed: () => _transfers.cancel(task),
              icon: const Icon(Icons.close, size: 17),
            ),
        ],
      ),
    );
  }
}

class _FileColumns extends StatelessWidget {
  const _FileColumns({
    required this.name,
    required this.size,
    required this.modified,
    required this.storage,
  });
  final Widget name;
  final Widget size;
  final Widget modified;
  final Widget storage;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Row(
      children: [
        Expanded(child: name),
        const SizedBox(width: 9),
        SizedBox(width: 76, child: size),
        if (constraints.maxWidth >= 385) SizedBox(width: 130, child: modified),
        if (constraints.maxWidth >= 570) SizedBox(width: 91, child: storage),
      ],
    ),
  );
}
