import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:taketos_desktop/browser.dart';
import 'package:taketos_desktop/local_store.dart';
import 'package:taketos_desktop/main.dart';
import 'package:taketos_desktop/models.dart';
import 'package:taketos_desktop/transfer_history.dart';
import 'package:taketos_desktop/transfer_history_view.dart';
import 'package:tos/common.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

class _MemoryStore implements WorkspaceStore {
  String _json = '{}';

  @override
  Future<Map<String, dynamic>> load() async =>
      jsonDecode(_json) as Map<String, dynamic>;

  @override
  Future<void> save(Map<String, Object?> state) async {
    _json = jsonEncode(state);
  }
}

class _ListingClient extends TosClient {
  final requests = <(String, String)>[];
  final buckets = <ListedBucket>[];
  int listBucketsCalls = 0;
  bool denyBuckets = false;
  FutureOr<ListObjectsType2Output> Function(ListObjectsType2Input)? listing;
  final copies = <CopyObjectInput>[];
  final renames = <RenameObjectInput>[];
  final markers = <PutObjectInput>[];

  @override
  Future<PutObjectOutput> putObject(PutObjectInput input) async {
    markers.add(input);
    return PutObjectOutput()..etag = 'folder';
  }

  bool denyRename = false;
  bool copyConflict = false;

  @override
  Future<CopyObjectOutput> copyObject(CopyObjectInput input) async {
    copies.add(input);
    if (copyConflict && input.srcKey == 'asset.zip') {
      throw TosServerException('PreconditionFailed')..statusCode = 412;
    }
    return CopyObjectOutput()..etag = 'copy';
  }

  @override
  Future<HeadObjectOutput> headObject(HeadObjectInput input) async =>
      HeadObjectOutput()
        ..etag = 'original'
        ..contentLength = 3;

  @override
  Future<RenameObjectOutput> renameObject(RenameObjectInput input) async {
    renames.add(input);
    if (denyRename) {
      throw TosServerException('MethodNotAllowed', '0017-00000604')
        ..statusCode = 405;
    }
    return RenameObjectOutput();
  }

  @override
  Future<ListBucketsOutput> listBuckets(ListBucketsInput input) async {
    listBucketsCalls++;
    if (denyBuckets) {
      throw TosServerException('AccessDenied')..statusCode = 403;
    }
    return ListBucketsOutput()..buckets.addAll(buckets);
  }

  @override
  Future<ListObjectsType2Output> listObjectsType2(
    ListObjectsType2Input input,
  ) async {
    requests.add((input.bucket, input.prefix));
    if (listing case final load?) return load(input);
    return ListObjectsType2Output()
      ..contents.add(
        ListedObject()
          ..key = '${input.prefix}asset.zip'
          ..size = 64,
      )
      ..commonPrefixes.add(
        ListedCommonPrefix()..prefix = '${input.prefix}Meshes/',
      );
  }

  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LiveHistory extends ChangeNotifier implements TransferHistory {
  String childState = 'running';

  TransferRecord _record(String id, String state, {String? parent}) =>
      TransferRecord({
        'id': id,
        'parent_id': parent,
        'kind': parent == null ? 'uploadFolder' : 'upload',
        'address': 'tos://test/$id',
        'local_path': 'test',
        'state': state,
        'bytes': 0,
        'created_at': 0,
        'updated_at': 0,
        'child_count': parent == null ? 1 : 0,
      });

  @override
  Object? get error => null;

  @override
  Future<void> flush() async {}

  @override
  Future<TransferRecord?> find(String id) async => _record('group', 'running');

  @override
  Future<List<TransferRecord>> page({
    String? parentId,
    int offset = 0,
    int limit = 50,
  }) async => [_record('file', childState, parent: 'group')];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'updates an expanded scheduled-run file after its status changes',
    (tester) async {
      final history = _LiveHistory();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TransferHistoryView(
              history: history,
              focusId: 'group',
              onClear: (_) {},
              onResume: (_) async {},
              onDiscard: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('展开目录记录'));
      await tester.pumpAndSettle();
      expect(find.text('tos://test/file'), findsOneWidget);
      history.childState = 'complete';
      history.notifyListeners();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.textContaining('已完成 ·'), findsOneWidget);
      expect(find.text('tos://test/file'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      history.dispose();
    },
  );

  testWidgets(
    'uses the same tab and field styles in scheduled uploads and settings',
    (tester) async {
      tester.view.devicePixelRatio = 1.5;
      tester.view.physicalSize = const Size(1200, 840);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final client = _ListingClient();
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => client,
      )..restoring = false;
      const endpoint = 'https://tos-cn-beijing.volces.com';
      browser.connections.add(
        Connection(
          id: 'one',
          name: '素材',
          region: 'cn-beijing',
          endpoint: endpoint,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      );
      browser.open(const BucketTarget('one', 'alpha', 'cn-beijing', endpoint));
      final db = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('taketos-style-'),
      ))!;
      addTearDown(() async => db.delete(recursive: true));
      final history = (await tester.runAsync(() async {
        final store = TransferHistory(
          '${db.path}${Platform.pathSeparator}history.sqlite3',
        );
        await store.page();
        return store;
      }))!;
      await tester.pumpWidget(TakeTosApp(browser: browser, history: history));
      await tester.pumpAndSettle();

      final sidebar = tester.widget<SegmentedButton<bool>>(
        find.byType(SegmentedButton<bool>),
      );
      await tester.tap(find.byTooltip('定时上传'));
      await tester.pumpAndSettle();
      final manager = find.byKey(const Key('upload-schedules-dialog'));
      final tabs = tester.widget<SegmentedButton<bool>>(
        find.descendant(
          of: manager,
          matching: find.byType(SegmentedButton<bool>),
        ),
      );
      expect(tabs.style!.shape, sidebar.style!.shape);
      expect(tabs.style!.splashFactory, NoSplash.splashFactory);
      await tester.tap(find.text('新建策略'));
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('dialog-field:策略名称'));
      final input = tester.widget<TextField>(
        find.descendant(of: field, matching: find.byType(TextField)),
      );
      final border = input.decoration!.enabledBorder! as OutlineInputBorder;
      expect(border.borderSide.width, closeTo(2 / 3, .001));
      expect(border.borderRadius, BorderRadius.circular(8));
      expect(input.decoration!.labelText, isNull);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: manager, matching: find.byTooltip('关闭')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      final settingsField = find.byKey(const Key('dialog-field:最大上传任务数'));
      final settingsInput = tester.widget<TextField>(
        find.descendant(of: settingsField, matching: find.byType(TextField)),
      );
      expect(settingsInput.decoration!.enabledBorder, border);
      expect(settingsInput.decoration!.fillColor, input.decoration!.fillColor);
      expect(tester.takeException(), isNull);
      await tester.runAsync(history.flush);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('opens the connection form from an empty workspace', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.5;
    tester.view.physicalSize = const Size(1200, 840);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final browser = BrowserController(_MemoryStore());
    await tester.pumpWidget(TakeTosApp(browser: browser));
    await tester.pumpAndSettle();
    expect(find.text('连接到 TOS'), findsOneWidget);
    expect(find.byKey(const Key('tos-address')), findsNothing);
    expect(find.text('传输队列'), findsNothing);
    expect(find.byTooltip('关于 TakeTOS'), findsNothing);
    expect(
      Theme.of(tester.element(find.text('连接到 TOS')))
          .textTheme
          .bodyMedium
          ?.fontFamily,
      'MiSans',
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tos-address')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '新建连接'));
    await tester.pumpAndSettle();
    expect(find.text('保存并连接'), findsOneWidget);
    expect(find.text('Secret Access Key'), findsOneWidget);
    final accessKey = tester.getRect(
      find.byKey(const Key('dialog-field:Access Key ID')),
    );
    final secretKey = tester.getRect(
      find.byKey(const Key('dialog-field:Secret Access Key')),
    );
    expect(accessKey.left, secretKey.left);
    expect(accessKey.right, secretKey.right);
    expect(secretKey.top, greaterThan(accessKey.bottom));

    TextField credentialField(String label) => tester.widget<TextField>(
      find.descendant(
        of: find.byKey(ValueKey('dialog-field:$label')),
        matching: find.byType(TextField),
      ),
    );
    final access = credentialField('Access Key ID');
    expect(access.obscureText, isFalse);
    expect(access.enableSuggestions, isFalse);
    for (final label in ['Secret Access Key', 'STS Token（可选）']) {
      final field = credentialField(label);
      expect(field.obscureText, isTrue);
      expect(field.obscuringCharacter, '·');
    }
    expect(
      tester
          .widget<Dialog>(find.byKey(const Key('ak-connection-dialog')))
          .elevation,
      0,
    );

    final outline = tester.widget<Padding>(
      find.byKey(const Key('ak-connection-outline')),
    );
    expect(outline.padding.horizontal / 2, closeTo(2 / 3, 0.001));
    final region = find.byKey(const Key('dialog-field:地域'));
    final regionInput = tester.widget<TextField>(
      find.descendant(of: region, matching: find.byType(TextField)),
    );
    expect(
      regionInput.decoration!.enabledBorder!.borderSide.width,
      closeTo(2 / 3, 0.001),
    );

    final secureOption = find.widgetWithText(InkWell, 'HTTPS 加密');
    final checkbox = find.descendant(
      of: secureOption,
      matching: find.byType(Checkbox),
    );
    expect(
      tester.widget<InkWell>(secureOption).splashFactory,
      NoSplash.splashFactory,
    );
    expect(
      tester.widget<Checkbox>(checkbox).overlayColor!.resolve({
        WidgetState.hovered,
      }),
      Colors.transparent,
    );
    await tester.tapAt(tester.getCenter(checkbox));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(checkbox).value, isFalse);
    await tester.tap(region);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(checkbox).value, isTrue);

    final selector = find.byKey(const Key('ak-endpoint-selector'));
    final customOption = find.widgetWithText(MenuItemButton, '自定义');
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(customOption).dy,
      greaterThan(tester.getBottomLeft(selector).dy),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(customOption, findsNothing);
    expect(selector, findsOneWidget);

    await tester.tap(selector);
    await tester.pumpAndSettle();
    await tester.tap(customOption);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dialog-field:自定义 Endpoint')), findsOneWidget);
    final saveButton = find.widgetWithText(FilledButton, '保存并连接');
    expect(saveButton.hitTestable(), findsOneWidget);
    final formViewport = find.descendant(
      of: find.byKey(const Key('ak-connection-dialog')),
      matching: find.byType(SingleChildScrollView),
    );
    final remember = find.widgetWithText(InkWell, '记住密钥');
    expect(
      tester.getRect(remember).bottom,
      lessThanOrEqualTo(tester.getRect(formViewport).bottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'keeps the file pane flush and welcome content centered at both desktop widths',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final browser = BrowserController(_MemoryStore())..restoring = false;
      await tester.pumpWidget(TakeTosApp(browser: browser));

      for (final viewport in [const Size(800, 560), const Size(1265, 680)]) {
        tester.view.physicalSize = viewport;
        await tester.pumpAndSettle();
        final filePane = tester.getRect(find.byKey(const Key('file-pane')));
        expect(filePane.top, 0);
        expect(filePane.right, viewport.width);
        expect(filePane.bottom, viewport.height);
        expect(
          tester.getCenter(find.text('TakeTOS')).dy,
          closeTo(tester.getCenter(find.text('文件')).dy, 1),
        );
        final pane = find.byKey(const Key('empty-workspace'));
        final icon = find.descendant(
          of: pane,
          matching: find.byIcon(Icons.cloud_outlined),
        );
        final title = find.text('连接到 TOS');
        final description = find.text('添加一组凭证，即可浏览已授权的桶和目录。');
        final action = find.widgetWithText(FilledButton, '新建连接');
        final center = tester.getCenter(pane);

        for (final item in [icon, title, description, action]) {
          expect(
            tester.getCenter(item).dx,
            closeTo(center.dx, 0.01),
            reason: 'Viewport $viewport',
          );
        }
        final contentTop = tester.getCenter(icon).dy - 19;
        final contentBottom = tester.getBottomLeft(action).dy;
        expect((contentTop + contentBottom) / 2, closeTo(center.dy, 0.01));
      }
    },
  );

  testWidgets(
    'sidebar tabs use matching MiSans labels in a rounded rectangle',
    (tester) async {
      final browser = BrowserController(_MemoryStore())..restoring = false;
      await tester.pumpWidget(TakeTosApp(browser: browser));
      await tester.pumpAndSettle();

      final selector = find.byType(SegmentedButton<bool>);
      final style = tester.widget<SegmentedButton<bool>>(selector).style!;
      expect(
        style.shape!.resolve({}),
        const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(8)),
        ),
      );
      final connections = find.text('存储连接');
      final favorites = find.text('收藏路径');
      TextStyle labelStyle(Finder label) =>
          DefaultTextStyle.of(tester.element(label)).style;
      expect(labelStyle(connections).fontFamily, 'MiSans');
      expect(labelStyle(connections).fontWeight, FontWeight.w600);
      expect(labelStyle(connections), labelStyle(favorites));

      await tester.tap(favorites);
      await tester.pumpAndSettle();
      expect(tester.widget<SegmentedButton<bool>>(selector).selected, {true});
      expect(labelStyle(connections), labelStyle(favorites));
    },
  );

  testWidgets('idle workspace exposes the address and queue on demand', (
    tester,
  ) async {
    final browser = BrowserController(_MemoryStore())..restoring = false;
    browser.connections.add(
      Connection(
        id: 'one',
        name: '资产连接',
        region: 'cn-beijing',
        endpoint: 'https://tos-cn-beijing.volces.com',
      ),
    );
    await tester.pumpWidget(TakeTosApp(browser: browser));
    await tester.pumpAndSettle();

    final address = find.byKey(const Key('tos-address'));
    expect(address, findsNothing);
    await tester.tap(find.byTooltip('打开 TOS 地址 (Ctrl+L)'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(address).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(address, findsNothing);

    await tester.tap(find.byTooltip('打开传输队列'));
    await tester.pumpAndSettle();
    expect(find.text('暂无传输任务'), findsOneWidget);
    await tester.tap(find.byTooltip('收起传输队列'));
    await tester.pumpAndSettle();
    expect(find.text('暂无传输任务'), findsNothing);
  });

  testWidgets('resizes the open transfer queue without collapsing it', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final browser = BrowserController(_MemoryStore())..restoring = false;
    await tester.pumpWidget(TakeTosApp(browser: browser));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开传输队列'));
    await tester.pumpAndSettle();
    final splitter = find.byKey(const Key('transfer-resize-handle'));
    final viewport = find.byKey(const Key('transfer-list-viewport'));
    double height() => tester.getSize(viewport).height;
    final initialHeight = height();
    await tester.drag(splitter, const Offset(0, -95));
    await tester.pumpAndSettle();
    final raisedHeight = height();
    expect(raisedHeight, greaterThan(initialHeight + 50));
    expect(find.text('暂无传输任务'), findsOneWidget);

    await tester.tap(find.byTooltip('收起传输队列'));
    await tester.pumpAndSettle();
    expect(splitter, findsNothing);
    await tester.tap(find.byTooltip('打开传输队列'));
    await tester.pumpAndSettle();
    expect(height(), raisedHeight);

    tester.view.physicalSize = const Size(800, 560);
    await tester.pumpAndSettle();
    expect(height(), lessThan(raisedHeight));
    expect(
      tester.getSize(find.byKey(const Key('empty-workspace'))).height,
      greaterThan(100),
    );
    final resizedHeight = height();
    await tester.drag(splitter, const Offset(0, 70));
    await tester.pumpAndSettle();
    expect(height(), lessThan(resizedHeight - 30));
    expect(tester.takeException(), isNull);
  });

  test('decodes form-encoded TOS object names and common prefixes', () async {
    const folder = 'Weapon Standart+Projectile %2B/';
    const file = '美术 #+.meta';
    final client = _ListingClient()
      ..listing = (input) {
        final output = ListObjectsType2Output()..encodingType = 'url';
        if (input.prefix.isEmpty) {
          output.commonPrefixes.add(
            ListedCommonPrefix()..prefix = Uri.encodeQueryComponent(folder),
          );
        } else {
          expect(input.prefix, folder);
          output.contents.add(
            ListedObject()
              ..key = Uri.encodeQueryComponent('$folder$file')
              ..size = 3,
          );
        }
        return output;
      };
    final browser = BrowserController(
      _MemoryStore(),
      clientFactory: (_, _, _) => client,
    )..restoring = false;
    addTearDown(browser.dispose);
    const url = 'https://tos-cn-beijing.volces.com';
    browser.connections.add(
      Connection(
        id: 'one',
        name: 'Art',
        region: 'cn-beijing',
        endpoint: url,
        credentials: const Credentials('fake', 'fake', ''),
      ),
    );
    final tab = browser.open(
      const BucketTarget('one', 'alpha', 'cn-beijing', url),
    );
    await browser.refresh(tab);
    expect(tab.rows.single.key, folder);
    browser.go(tab, tab.rows.single.key);
    await browser.refresh(tab);
    expect(tab.rows.single.key, '$folder$file');
    expect(
      parseTosAddress(tosAddress(tab.target.bucket, tab.rows.single.key)).key,
      '$folder$file',
    );
  });

  testWidgets('acknowledges a folder download before its first response', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 560);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const picker = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(picker, (call) async {
      expect(call.method, 'getDirectoryPath');
      return r'C:\mock-save';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
    final remote = Completer<ListObjectsType2Output>();
    TosCancellation? token;
    final client = _ListingClient()
      ..listing = (input) {
        if (input.prefix == 'Meshes/') {
          token = input.options!.cancellation;
          return remote.future;
        }
        return ListObjectsType2Output()
          ..commonPrefixes.add(ListedCommonPrefix()..prefix = 'Meshes/');
      };
    final browser = BrowserController(
      _MemoryStore(),
      clientFactory: (_, _, _) => client,
    )..restoring = false;
    const url = 'https://tos-cn-beijing.volces.com';
    browser.connections.add(
      Connection(
        id: 'one',
        name: 'Art',
        region: 'cn-beijing',
        endpoint: url,
        credentials: const Credentials('fake', 'fake', ''),
      ),
    );
    browser.open(const BucketTarget('one', 'alpha', 'cn-beijing', url));
    await tester.pumpWidget(TakeTosApp(browser: browser));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择 Meshes'));
    await tester.pump();
    await tester.tap(find.text('下载'));
    await tester.pump();
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('1 项进行中'), findsOneWidget);
    expect(find.text('正在扫描 TOS 目录 · 已发现 0 个文件'), findsNothing);

    await tester.tap(find.byTooltip('打开传输队列'));
    await tester.pump();
    expect(find.text('tos://alpha/Meshes/'), findsOneWidget);
    expect(find.text('正在扫描 TOS 目录 · 已发现 0 个文件'), findsOneWidget);
    await tester.tap(find.byTooltip('取消整个目录'));
    await tester.pump();
    expect(token?.isCancelled, isTrue);
    expect(find.textContaining('正在取消 ·'), findsOneWidget);
    remote.complete(ListObjectsType2Output());
    await tester.pumpAndSettle();
    expect(find.textContaining('已取消 ·'), findsOneWidget);
    expect(find.text('+1'), findsNothing);
  });

  testWidgets('copies the selected files and shows an item-level conflict', (
    tester,
  ) async {
    final client = _ListingClient()
      ..copyConflict = true
      ..listing = (_) => ListObjectsType2Output()
        ..contents.addAll([
          ListedObject()
            ..key = 'asset.zip'
            ..etag = 'first'
            ..size = 3,
          ListedObject()
            ..key = 'other.zip'
            ..etag = 'second'
            ..size = 7,
        ]);
    final browser = BrowserController(
      _MemoryStore(),
      clientFactory: (_, _, _) => client,
    )..restoring = false;
    const endpoint = 'https://tos-cn-beijing.volces.com';
    browser.connections.add(
      Connection(
        id: 'copy',
        name: 'Copy',
        region: 'cn-beijing',
        endpoint: endpoint,
        credentials: const Credentials('fake', 'fake', ''),
      ),
    );
    browser.open(const BucketTarget('copy', 'alpha', 'cn-beijing', endpoint));
    await tester.pumpWidget(TakeTosApp(browser: browser));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择 asset.zip'));
    await tester.tap(find.byTooltip('选择 other.zip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制到'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('object-operation-input')),
      'tos://alpha/保留%2B/',
    );
    await tester.tap(find.widgetWithText(FilledButton, '复制'));
    await tester.pumpAndSettle();
    expect(client.copies.map((input) => input.key), [
      '保留+/asset.zip',
      '保留+/other.zip',
    ]);
    expect(client.copies.map((input) => input.copySourceIfMatch), [
      'first',
      'second',
    ]);
    expect(client.copies.every((input) => input.ifNoneMatch == '*'), isTrue);
    expect(find.text('已完成 1 项 · 已跳过 1 项'), findsOneWidget);
    expect(find.textContaining('目标已有同名文件'), findsOneWidget);
  });

  testWidgets(
    'copies a folder from the file list and prevents copying into itself',
    (tester) async {
      final client = _ListingClient()
        ..listing = (input) {
          if (input.prefix == 'Meshes/') {
            return ListObjectsType2Output()
              ..contents.add(
                ListedObject()
                  ..key = 'Meshes/model.bin'
                  ..size = 8
                  ..etag = 'model',
              );
          }
          return ListObjectsType2Output()
            ..commonPrefixes.add(ListedCommonPrefix()..prefix = 'Meshes/');
        };
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => client,
      )..restoring = false;
      const endpoint = 'https://tos-cn-beijing.volces.com';
      browser.connections.add(
        Connection(
          id: 'copy',
          name: 'Copy',
          region: 'cn-beijing',
          endpoint: endpoint,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      );
      browser.open(const BucketTarget('copy', 'alpha', 'cn-beijing', endpoint));
      await tester.pumpWidget(TakeTosApp(browser: browser));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('选择 Meshes'));
      await tester.pumpAndSettle();
      expect(find.text('移动到'), findsNothing);
      await tester.tap(find.text('复制到'));
      await tester.pumpAndSettle();
      final input = find.byKey(const Key('object-operation-input'));
      final run = find.widgetWithText(FilledButton, '复制');
      await tester.enterText(input, 'tos://alpha/Meshes/inside/');
      await tester.tap(run);
      await tester.pumpAndSettle();
      expect(find.text('请选择源目录及其子目录以外的位置。'), findsOneWidget);
      expect(client.requests, [('alpha', '')]);
      await tester.enterText(input, 'tos://alpha/exports/');
      await tester.tap(run);
      await tester.pumpAndSettle();
      expect(client.markers.single.key, 'exports/Meshes/');
      expect(client.markers.single.ifNoneMatch, '*');
      expect(client.copies.single.key, 'exports/Meshes/model.bin');
      expect(client.copies.single.copySourceIfMatch, 'model');
      expect(find.text('已完成 2 项'), findsOneWidget);
    },
  );

  test(
    'plans a paginated folder copy with relative paths and empty directories',
    () async {
      const endpoint = 'https://tos-cn-beijing.volces.com';
      const source = BucketTarget(
        'one',
        'alpha',
        'cn-beijing',
        endpoint,
        'prefix/',
      );
      const destination = BucketTarget(
        'one',
        'beta',
        'cn-beijing',
        endpoint,
        'output/',
      );
      const selected = 'prefix/项目/';
      const nested = 'prefix/项目/子 目录+/';
      const empty = 'prefix/项目/空/';
      const next = '不透明+%/?=';
      final pages = <(String, String)>[];
      final client = _ListingClient()
        ..listing = (input) {
          expect(input.bucket, 'alpha');
          expect(input.delimiter, '/');
          expect(input.listOnlyOnce, isTrue);
          expect(input.encodingType, 'url');
          pages.add((input.prefix, input.continuationToken));
          final output = ListObjectsType2Output()..encodingType = 'url';
          if (input.prefix == selected && input.continuationToken.isEmpty) {
            return output
              ..isTruncated = true
              ..nextContinuationToken = next
              ..commonPrefixes.add(
                ListedCommonPrefix()..prefix = Uri.encodeQueryComponent(nested),
              );
          }
          if (input.prefix == selected) {
            return output
              ..commonPrefixes.add(
                ListedCommonPrefix()..prefix = Uri.encodeQueryComponent(empty),
              )
              ..contents.add(
                ListedObject()
                  ..key = Uri.encodeQueryComponent('${selected}a +.bin')
                  ..size = 5
                  ..etag = 'a',
              )
              ..contents.add(
                ListedObject()
                  ..key = Uri.encodeQueryComponent('prefix/项目相似/outside.bin')
                  ..size = 9
                  ..etag = 'outside',
              );
          }
          if (input.prefix == nested) {
            return output
              ..contents.addAll([
                ListedObject()
                  ..key = Uri.encodeQueryComponent(nested)
                  ..size = 0
                  ..etag = 'marker',
                ListedObject()
                  ..key = Uri.encodeQueryComponent('${nested}data.bin')
                  ..size = 6
                  ..etag = 'data',
              ]);
          }
          expect(input.prefix, empty);
          return output;
        };
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => client,
      );
      addTearDown(browser.dispose);
      browser.connections.add(
        Connection(
          id: 'one',
          name: 'One',
          region: 'cn-beijing',
          endpoint: endpoint,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      );
      final plan = await browser.planFolderCopy(
        const FavoritePath(source, 'prefix/'),
        [
          const ObjectRow(selected, isFolder: true),
          const ObjectRow(nested, isFolder: true),
          const ObjectRow('${selected}a +.bin'),
          const ObjectRow('prefix/top.bin', size: 2, etag: 'top'),
        ],
        const FavoritePath(destination, 'output/'),
        cancellation: TosCancellation(),
      );
      expect(pages, [
        (selected, ''),
        (selected, next),
        (nested, ''),
        (empty, ''),
      ]);
      expect(client.copies, isEmpty);
      expect(client.markers, isEmpty);
      expect(plan.map((item) => item.label), [
        'top.bin',
        '项目/',
        '项目/a +.bin',
        '项目/子 目录+/',
        '项目/子 目录+/data.bin',
        '项目/空/',
      ]);
      for (final item in plan) {
        expect(
          (await browser.copyPlannedObject(source, destination, item)).status,
          ObjectOperationStatus.complete,
        );
      }
      expect(client.copies.map((input) => input.key), [
        'output/top.bin',
        'output/项目/a +.bin',
        'output/项目/子 目录+/',
        'output/项目/子 目录+/data.bin',
      ]);
      expect(client.copies.every((input) => input.ifNoneMatch == '*'), isTrue);
      expect(client.markers.map((input) => input.key), [
        'output/项目/',
        'output/项目/空/',
      ]);
    },
  );

  test('rejects a repeated continuation token before writing any directory objects', () async {
    const endpoint = 'https://tos-cn-beijing.volces.com';
    const source = BucketTarget('one', 'alpha', 'cn-beijing', endpoint);
    final client = _ListingClient()
      ..listing = (_) => (ListObjectsType2Output()
        ..isTruncated = true
        ..nextContinuationToken = 'repeat');
    final browser = BrowserController(
      _MemoryStore(),
      clientFactory: (_, _, _) => client,
    );
    addTearDown(browser.dispose);
    browser.connections.add(
      Connection(
        id: 'one',
        name: 'One',
        region: 'cn-beijing',
        endpoint: endpoint,
        credentials: const Credentials('fake', 'fake', ''),
      ),
    );
    await expectLater(
      browser.planFolderCopy(
        const FavoritePath(source, ''),
        [const ObjectRow('source/', isFolder: true)],
        const FavoritePath(source, 'output/'),
        cancellation: TosCancellation(),
      ),
      throwsStateError,
    );
    expect(client.requests.length, 2);
    expect(client.copies, isEmpty);
    expect(client.markers, isEmpty);
  });

  test(
    'moves with native rename and preserves the source when the bucket refuses',
    () async {
      final client = _ListingClient();
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => client,
      );
      addTearDown(browser.dispose);
      const endpoint = 'https://tos-cn-beijing.volces.com';
      const source = BucketTarget('move', 'alpha', 'cn-beijing', endpoint);
      const otherBucket = BucketTarget('move', 'beta', 'cn-beijing', endpoint);
      browser.connections.add(
        Connection(
          id: 'move',
          name: 'Move',
          region: 'cn-beijing',
          endpoint: endpoint,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      );
      const row = ObjectRow('start/asset.zip', etag: '"original"', size: 3);
      final denied = await browser.operateOnObject(
        ObjectOperation.move,
        source,
        row,
        const FavoritePath(otherBucket, 'finish/'),
      );
      expect(denied.status, ObjectOperationStatus.failed);
      expect(client.renames, isEmpty);
      final stale = await browser.operateOnObject(
        ObjectOperation.move,
        source,
        const ObjectRow('start/asset.zip', etag: '"changed"'),
        const FavoritePath(source, 'finish/'),
      );
      expect(stale.status, ObjectOperationStatus.skipped);
      expect(client.renames, isEmpty);
      client.denyRename = true;
      final unsupported = await browser.operateOnObject(
        ObjectOperation.move,
        source,
        row,
        const FavoritePath(source, 'finish/'),
      );
      expect(unsupported.status, ObjectOperationStatus.failed);
      expect(unsupported.detail, contains('RenameObject'));
      expect(client.copies, isEmpty);
      client.denyRename = false;
      final ok = await browser.operateOnObject(
        ObjectOperation.move,
        source,
        row,
        const FavoritePath(source, 'finish/'),
      );
      expect(ok.status, ObjectOperationStatus.complete);
      expect(client.renames.last.destinationKey, 'finish/asset.zip');
      expect(client.renames.last.forbidOverwrite, isTrue);
      expect(client.renames.last.options?.retry, isFalse);
    },
  );

  testWidgets(
    'sorts loaded files and exposes desktop row selection and actions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 560);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final client = _ListingClient()
        ..listing = (input) {
          if (input.continuationToken == 'page-2') {
            return ListObjectsType2Output()
              ..contents.add(
                ListedObject()
                  ..key = 'medium.zip'
                  ..size = 30,
              );
          }
          return ListObjectsType2Output()
            ..isTruncated = true
            ..nextContinuationToken = 'page-2'
            ..commonPrefixes.add(ListedCommonPrefix()..prefix = 'Meshes/')
            ..contents.addAll([
              ListedObject()
                ..key = 'large.zip'
                ..size = 90
                ..lastModified = DateTime.utc(2026, 10, 1),
              ListedObject()
                ..key = 'small.zip'
                ..size = 10
                ..lastModified = DateTime.utc(2026, 12, 1),
            ]);
        };
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => client,
      )..restoring = false;
      const url = 'https://tos-cn-beijing.volces.com';
      browser.connections.add(
        Connection(
          id: 'one',
          name: 'Art',
          region: 'cn-beijing',
          endpoint: url,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      );
      final tab = browser.open(
        const BucketTarget('one', 'alpha', 'cn-beijing', url),
      );
      await tester.pumpWidget(TakeTosApp(browser: browser));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('选择 large.zip'));
      await tester.tap(find.byTooltip('选择 small.zip'));
      await tester.pumpAndSettle();
      expect(tab.selected, {'large.zip', 'small.zip'});
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(find.text('下载 (2)'), findsOneWidget);

      await tester.tap(find.text('大小'));
      await tester.pumpAndSettle();
      expect(tab.rows.map((row) => row.key), [
        'Meshes/',
        'small.zip',
        'large.zip',
      ]);
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(tab.rows.map((row) => row.key), [
        'Meshes/',
        'small.zip',
        'medium.zip',
        'large.zip',
      ]);
      expect(tab.selected, {'large.zip', 'small.zip'});
      await tester.tap(find.text('大小'));
      await tester.pumpAndSettle();
      expect(tab.rows.map((row) => row.key), [
        'Meshes/',
        'large.zip',
        'medium.zip',
        'small.zip',
      ]);

      await tester.tap(find.text('large.zip'));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.text('small.zip'));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(tab.selected, {'large.zip', 'medium.zip', 'small.zip'});
      final all = find.byTooltip('全选已加载项目');
      expect(
        tester
            .widget<Checkbox>(
              find.descendant(of: all, matching: find.byType(Checkbox)),
            )
            .value,
        isNull,
      );
      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(tab.selected, {'Meshes/', 'large.zip', 'medium.zip', 'small.zip'});
      await tester.tap(find.byTooltip('取消全选'));
      await tester.pumpAndSettle();
      expect(tab.selected, isEmpty);

      final row = find.byKey(const ValueKey('Meshes/'));
      final visibleAction = find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (widget) => widget is Opacity && widget.opacity == 1,
        ),
      );
      expect(visibleAction, findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(0, 0));
      await mouse.moveTo(tester.getCenter(find.text('Meshes')));
      await tester.pump();
      expect(visibleAction, findsOneWidget);
      Color? rowColor() => tester
          .widget<Material>(
            find.descendant(
              of: row,
              matching: find.byKey(const Key('file-row-surface')),
            ),
          )
          .color;
      final highlight = Theme.of(tester.element(row))
          .colorScheme
          .primaryContainer;

      await tester.tap(find.byTooltip('操作 Meshes'));
      await tester.pumpAndSettle();
      expect(find.text('在新标签页打开'), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, '下载目录'), findsOneWidget);
      await mouse.moveTo(const Offset(100, 450));
      await tester.pumpAndSettle();
      expect(rowColor(), highlight);
      expect(visibleAction, findsOneWidget);
      expect(tab.selected, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(rowColor(), isNot(highlight));

      final rightClick = await tester.startGesture(
        tester.getCenter(find.text('Meshes')),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await rightClick.up();
      await tester.pumpAndSettle();
      expect(find.text('下载目录'), findsOneWidget);
      await tester.tapAt(const Offset(100, 450));
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(find.text('下载目录'), findsNothing);
      expect(rowColor(), isNot(highlight));

      await tester.tap(find.byTooltip('选择 Meshes'));
      await tester.pumpAndSettle();
      final download = find.ancestor(
        of: find.text('下载'),
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      );
      expect(tester.widget<OutlinedButton>(download).onPressed, isNotNull);

      await tester.tap(find.text('修改时间'));
      await tester.pumpAndSettle();
      expect(tab.rows.map((row) => row.key), [
        'Meshes/',
        'large.zip',
        'small.zip',
        'medium.zip',
      ]);
      await tester.tap(find.text('修改时间'));
      await tester.pumpAndSettle();
      expect(tab.rows.map((row) => row.key), [
        'Meshes/',
        'small.zip',
        'large.zip',
        'medium.zip',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mouse back stays within the selected tab at its history boundary',
    (tester) async {
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => _ListingClient(),
      )..restoring = false;
      const url = 'https://tos-cn-beijing.volces.com';
      browser.connections.add(
        Connection(
          id: 'one',
          name: 'Art',
          region: 'cn-beijing',
          endpoint: url,
          credentials: const Credentials('fake', 'fake', ''),
        ),
      );
      final first = browser.open(
        const BucketTarget('one', 'alpha', 'cn-beijing', url),
      );
      browser.go(first, 'Textures/');
      final second = browser.open(
        const BucketTarget('one', 'bravo', 'cn-beijing', url),
      );
      browser.go(second, 'Models/');
      await tester.pumpWidget(TakeTosApp(browser: browser));
      await tester.pumpAndSettle();
      expect(find.text('asset.zip'), findsOneWidget);

      for (var count = 0; count < 3; count++) {
        final mouse = await tester.startGesture(
          const Offset(500, 250),
          kind: PointerDeviceKind.mouse,
          buttons: kBackMouseButton,
        );
        await mouse.up();
        await tester.pumpAndSettle();
      }
      expect(browser.active, second);
      expect(second.prefix, '');
      expect(first.prefix, 'Textures/');
      expect(browser.tabs, hasLength(2));
      expect(browser.connections.single.credentials, isNotNull);
    },
  );

  testWidgets(
    'AK form reports missing bucket access and reuses a scoped session',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 560);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final client = _ListingClient()..denyBuckets = true;
      final browser = BrowserController(
        _MemoryStore(),
        clientFactory: (_, _, _) => client,
      );
      await tester.pumpWidget(TakeTosApp(browser: browser));
      await tester.pumpAndSettle();

      Future<void> enter(String label, String text) async {
        final field = find.byKey(ValueKey('dialog-field:$label'));
        await tester.ensureVisible(field);
        await tester.enterText(field, text);
        await tester.pumpAndSettle();
      }

      await tester.tap(find.widgetWithText(FilledButton, '新建连接'));
      await tester.pumpAndSettle();
      await enter('Access Key ID', 'test-access-key');
      await enter('Secret Access Key', 'test-secret-key');
      await tester.tap(find.text('保存并连接'));
      await tester.pumpAndSettle();
      expect(find.textContaining('没有列桶权限'), findsOneWidget);
      expect(find.byTooltip('复制错误详情'), findsOneWidget);
      expect(browser.connections, isEmpty);

      await enter('访问路径（可选）', 'tos://demo-assets/releases/');
      await enter('备注（可选）', '发布目录');
      await tester.tap(find.text('保存并连接'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(client.listBucketsCalls, 1);
      expect(client.requests, [('demo-assets', 'releases/')]);
      expect(browser.active?.prefix, 'releases/');
      expect(find.text('asset.zip'), findsOneWidget);

      await tester.tap(find.byTooltip('收藏当前路径'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('取消收藏当前路径'), findsOneWidget);
      browser.go(browser.active!, 'releases/Meshes/');
      await tester.pumpAndSettle();
      await tester.tap(find.text('收藏路径'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'releases'));
      await tester.pumpAndSettle();
      expect(browser.active?.prefix, 'releases/');

      await tester.tap(find.byTooltip('新建连接'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史会话'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.textContaining('tos://demo-assets/releases/'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('connection-history-outline')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, '编辑备注'));
      await tester.pumpAndSettle();
      final prompt = find.byKey(const Key('name-prompt-dialog'));
      expect(prompt, findsOneWidget);
      await tester.enterText(
        find.descendant(of: prompt, matching: find.byType(TextFormField)),
        '发布目录已编辑',
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.text('发布目录已编辑'), findsOneWidget);
      await tester.tap(find.text('使用'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('dialog-field:Access Key ID')),
            )
            .initialValue,
        'test-access-key',
      );
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('dialog-field:Secret Access Key')),
            )
            .initialValue,
        isEmpty,
      );
    },
  );

  test(
    'multiple AK connections isolate credentials and keep multiple bucket tabs',
    () async {
      final global = _ListingClient();
      for (final name in ['art-assets', 'demo-assets']) {
        global.buckets.add(
          ListedBucket()
            ..name = name
            ..location = 'cn-beijing',
        );
      }
      final scoped = _ListingClient()..denyBuckets = true;
      final store = _MemoryStore();
      final browser = BrowserController(
        store,
        clientFactory: (profile, _, _) =>
            profile.id == 'global' ? global : scoped,
      );
      addTearDown(browser.dispose);
      Connection profile(
        String id, {
        String path = '',
        bool autoLogin = false,
      }) => Connection(
        id: id,
        name: id,
        region: 'cn-beijing',
        endpoint: endpointFor('', 'cn-beijing', https: id != 'global'),
        credentials: Credentials('$id-ak', '$id-sk', '$id-token'),
        accessPath: path,
        remember: true,
        autoLogin: autoLogin,
      );

      final first = profile('global');
      await browser.connect(first);
      final targets = browser.targetsFor(first);
      expect(targets.map((target) => target.bucket), [
        'art-assets',
        'demo-assets',
      ]);
      expect(targets.first.endpoint, startsWith('http://'));
      for (final target in targets) {
        browser.open(target);
      }
      browser.go(browser.active!, 'releases/');
      browser.toggleFavorite(browser.active!);
      await browser.connect(
        profile('scoped', path: 'tos://demo-assets/releases/', autoLogin: true),
      );
      expect(browser.connections, hasLength(2));
      expect(browser.tabs, hasLength(3));
      expect(browser.matchingTargets('demo-assets', 'releases/'), hasLength(2));
      expect(scoped.listBucketsCalls, 0);
      expect(scoped.requests, [('demo-assets', 'releases/')]);
      browser.toggleFavorite(browser.active!);
      expect(browser.favorites.map((item) => item.address), [
        'tos://demo-assets/releases/',
        'tos://demo-assets/releases/',
      ]);
      expect(browser.favorites.map((item) => item.target.connectionId), [
        'global',
        'scoped',
      ]);
      browser.removeHistory(first);

      final restoredGlobal = _ListingClient();
      final restoredScoped = _ListingClient()..denyBuckets = true;
      final restarted = BrowserController(
        store,
        clientFactory: (profile, _, _) =>
            profile.id == 'global' ? restoredGlobal : restoredScoped,
      );
      addTearDown(restarted.dispose);
      await restarted.restore();

      expect(restarted.connections.first.credentials, isNull);
      expect(
        restarted.connections.first.rememberedCredentials?.secretKey,
        'global-sk',
      );
      expect(restarted.recentConnections.map((profile) => profile.id), [
        'scoped',
      ]);
      expect(restarted.tabs, hasLength(3));
      expect(restoredGlobal.listBucketsCalls, 0);
      expect(restoredGlobal.requests, isEmpty);
      expect(restoredScoped.listBucketsCalls, 0);
      expect(restoredScoped.requests, [('demo-assets', 'releases/')]);
      expect(restarted.favorites.map((item) => item.target.connectionId), [
        'global',
        'scoped',
      ]);
      restarted.removeConnection(restarted.connections.first);
      expect(restarted.favorites.single.target.connectionId, 'scoped');
    },
  );

  testWidgets(
    'settings validates values and restores a saved transfer preference',
    (tester) async {
      final store = _MemoryStore();
      final browser = BrowserController(store);
      await tester.pumpWidget(TakeTosApp(browser: browser));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('设置'));
      await tester.pumpAndSettle();
      final settings = find.byKey(const Key('transfer-settings-dialog'));
      expect(
        tester.widget<Dialog>(settings).shape,
        const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      );
      final field = find.byKey(const Key('dialog-field:最大上传任务数'));
      await tester.enterText(field, '0');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请输入 1 到 100 之间的整数。'), findsOneWidget);
      await tester.enterText(field, '4');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(browser.transferSettings[TransferOption.uploadTasks], 4);
      final restarted = BrowserController(store);
      addTearDown(restarted.dispose);
      await restarted.restore();
      expect(restarted.transferSettings[TransferOption.uploadTasks], 4);
    },
  );

  test('TOS signature errors show signing guidance and the error code', () {
    final error = TosServerException('SignatureDoesNotMatch', '0002-example')
      ..statusCode = 403
      ..requestId = 'test-request';
    final message = describeError(error);
    expect(message, contains('TOS 签名校验失败'));
    expect(message, contains('EC 0002-example'));
    expect(message, contains('请求 ID test-request'));

    error.signatureComparison = const TosSignatureComparison(
      requestMatches: false,
      signatureMatches: true,
      differences: [TosSigningComponent.query, TosSigningComponent.headers],
    );
    expect(describeError(error), contains('差异涉及查询参数、请求头值'));

    error.signatureComparison = const TosSignatureComparison(
      requestMatches: true,
      signatureMatches: true,
    );
    expect(describeError(error), contains('待签名内容和发出的签名值均一致'));
  });

  test('TOS object paths encode and round-trip special characters', () {
    const key = '模型//a +%#?😀.uasset';
    final uri = tosAddress('art-bucket', key);
    expect(parseTosAddress(uri), (bucket: 'art-bucket', key: key));
    expect(
      () => parseTosAddress('tos://art-bucket/a/%2E%2E/y'),
      throwsFormatException,
    );
  });
}
