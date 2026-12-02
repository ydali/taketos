import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taketos_desktop/browser.dart';
import 'package:taketos_desktop/local_store.dart';
import 'package:taketos_desktop/main.dart';
import 'package:taketos_desktop/models.dart';
import 'package:tos/common.dart';
import 'package:tos/tos.dart';

class _MemoryStore implements WorkspaceStore {
  @override
  Future<Map<String, dynamic>> load() async => {};
  @override
  Future<void> save(Map<String, Object?> state) async {}
}

class _ListingClient extends TosClient {
  @override
  Future<ListObjectsType2Output> listObjectsType2(
    ListObjectsType2Input input,
  ) async => ListObjectsType2Output()
    ..contents.add(
      ListedObject()
        ..key = '${input.prefix}asset.zip'
        ..size = 64,
    )
    ..commonPrefixes.add(
      ListedCommonPrefix()..prefix = '${input.prefix}Meshes/',
    );
  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('opens the connection form from an empty workspace', (
    tester,
  ) async {
    final browser = BrowserController(_MemoryStore());
    await tester.pumpWidget(TakeTosApp(browser: browser));
    await tester.pumpAndSettle();
    expect(find.text('连接到 TOS'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '新建连接'));
    await tester.pumpAndSettle();
    expect(find.text('保存并连接'), findsOneWidget);
    expect(find.text('Secret Access Key'), findsOneWidget);
  });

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
