import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:tos/enum.dart';
import 'package:tos/tos.dart';

import 'local_store.dart';
import 'models.dart';

typedef ClientFactory = TosClient Function(
  Connection connection,
  String region,
  String endpoint,
);

class BrowserController extends ChangeNotifier {
  BrowserController(this.store, {ClientFactory? clientFactory})
    : _newClient = clientFactory ?? _createClient;

  final WorkspaceStore store;
  final ClientFactory _newClient;
  final connections = <Connection>[];
  final tabs = <BrowserTab>[];
  final discovered = <String, List<BucketTarget>>{};
  final connectionErrors = <String, Object>{};
  final discovering = <String>{};
  final _clients = <(Connection, String, String), TosClient>{};
  final _requests = <BrowserTab, TosCancellation>{};
  BrowserTab? active;
  Object? settingsError;
  bool restoring = true;
  bool _disposed = false;

  static TosClient _createClient(
    Connection profile,
    String region,
    String endpoint,
  ) {
    final credentials = profile.credentials!;
    return TosClientBuilder()
        .region(region)
        .endpoint(endpoint)
        .ak(credentials.accessKey)
        .sk(credentials.secretKey)
        .securityToken(credentials.token)
        .maxConnections(12)
        .build();
  }

  Connection? connectionFor(String id) =>
      connections.where((item) => item.id == id).firstOrNull;

  TosClient clientFor(BucketTarget target) {
    final profile = connectionFor(target.connectionId);
    if (profile == null || profile.credentials == null) {
      throw StateError('请先连接或更新 TOS 凭证。');
    }
    return _clients.putIfAbsent((
      profile,
      target.region,
      target.endpoint,
    ), () => _newClient(profile, target.region, target.endpoint));
  }

  List<BucketTarget> targetsFor(Connection connection) {
    final known = <String, BucketTarget>{};
    for (final target in [...connection.saved, ...?discovered[connection.id]]) {
      known.putIfAbsent('${target.bucket}/${target.root}', () => target);
    }
    return known.values.toList();
  }

  List<BucketTarget> matchingTargets(String bucket, String key) {
    final results = <BucketTarget>[];
    for (final profile in connections) {
      final known =
          targetsFor(profile)
              .where(
                (target) => target.bucket == bucket && target.includes(key),
              )
              .toList()
            ..sort((a, b) => b.root.length.compareTo(a.root.length));
      if (known.isNotEmpty) results.add(known.first);
    }
    return results;
  }

  Future<void> restore() async {
    try {
      final data = await store.load();
      if (_disposed) return;
      for (final value in data['connections'] as List<dynamic>? ?? const []) {
        final entry = value as Map<String, dynamic>;
        final secret = entry['credentials'] as Map<String, dynamic>?;
        connections.add(
          Connection(
            id: entry['id'] as String,
            name: entry['name'] as String,
            region: entry['region'] as String,
            endpoint: entry['endpoint'] as String,
            credentials: secret == null ? null : Credentials.fromJson(secret),
            remember: secret != null,
            saved: (entry['saved'] as List<dynamic>? ?? const [])
                .map(
                  (item) => BucketTarget.fromJson(item as Map<String, dynamic>),
                )
                .toList(),
          ),
        );
      }
      for (final value in data['tabs'] as List<dynamic>? ?? const []) {
        final tab = value as Map<String, dynamic>;
        final target = BucketTarget.fromJson(
          tab['target'] as Map<String, dynamic>,
        );
        final prefix = tab['prefix'] as String;
        if (connectionFor(target.connectionId) != null &&
            target.includes(prefix)) {
          tabs.add(BrowserTab(target, prefix));
        }
      }
      final index = data['active'] as int? ?? 0;
      if (tabs.isNotEmpty) active = tabs[index.clamp(0, tabs.length - 1)];
    } catch (error) {
      settingsError = error;
    } finally {
      restoring = false;
      _changed();
    }
    if (_disposed) return;
    for (final profile in connections.where(
      (item) => item.credentials != null,
    )) {
      unawaited(discover(profile));
    }
    final current = active;
    if (current != null) unawaited(refresh(current));
  }

  Future<void> saveConnection(Connection profile) async {
    final index = connections.indexWhere((item) => item.id == profile.id);
    if (index < 0) {
      connections.add(profile);
    } else {
      connections[index] = profile;
      for (final tab in tabs.where(
        (tab) => tab.target.connectionId == profile.id,
      )) {
        _requests.remove(tab)?.cancel();
        tab.generation++;
        tab.loading = false;
        tab.loaded = false;
        tab.error = null;
      }
    }
    discovered.remove(profile.id);
    _changed(persist: true);
    if (active?.target.connectionId == profile.id) unawaited(refresh(active!));
    await discover(profile);
  }

  void removeConnection(Connection profile) {
    connections.removeWhere((item) => item.id == profile.id);
    discovered.remove(profile.id);
    connectionErrors.remove(profile.id);
    discovering.remove(profile.id);
    final removed = tabs
        .where((tab) => tab.target.connectionId == profile.id)
        .toList();
    for (final tab in removed) {
      _requests.remove(tab)?.cancel();
      ++tab.generation;
      tabs.remove(tab);
    }
    if (removed.contains(active)) activate(tabs.firstOrNull);
    _changed(persist: true);
  }

  Future<void> discover(Connection profile) async {
    if (profile.credentials == null) return;
    discovering.add(profile.id);
    connectionErrors.remove(profile.id);
    _changed();
    try {
      final target = BucketTarget(
        profile.id,
        '',
        profile.region,
        profile.endpoint,
      );
      final output = await clientFor(target).listBuckets(
        ListBucketsInput()
          ..options = const TosRequestOptions(timeout: Duration(seconds: 30)),
      );
      if (connectionFor(profile.id) != profile) return;
      final buckets = <BucketTarget>[];
      for (final bucket in output.buckets) {
        final region = bucket.location;
        if (!validRegion(region)) continue;
        try {
          buckets.add(
            BucketTarget(
              profile.id,
              bucket.name,
              region,
              endpointFor(bucket.extranetEndpoint, region),
            ),
          );
        } on FormatException {
          // One unsupported endpoint should not hide the remaining buckets.
        }
      }
      discovered[profile.id] = buckets;
    } catch (error) {
      if (connectionFor(profile.id) == profile) {
        connectionErrors[profile.id] = error;
      }
    } finally {
      if (connectionFor(profile.id) == profile) {
        discovering.remove(profile.id);
        _changed();
      }
    }
  }

  BrowserTab saveTarget(BucketTarget target) {
    final connection = connectionFor(target.connectionId)!;
    connection.saved.removeWhere(
      (item) => item.bucket == target.bucket && item.root == target.root,
    );
    connection.saved.add(target);
    return open(target);
  }

  void removeTarget(BucketTarget target) {
    connectionFor(target.connectionId)?.saved
        .removeWhere((item) => item.id == target.id);
    _changed(persist: true);
  }

  BrowserTab open(
    BucketTarget target, {
    String? prefix,
    String? objectKey,
    bool newTab = false,
  }) {
    final location = prefix ?? target.root;
    assert(target.includes(location));
    final existing = newTab
        ? null
        : tabs
              .where(
                (tab) => tab.target.id == target.id && tab.prefix == location,
              )
              .firstOrNull;
    final tab = existing ?? BrowserTab(target, location);
    if (existing == null) tabs.add(tab);
    if (objectKey != null) {
      active = tab;
      tab.search = objectKey.substring(location.length);
      _changed(persist: true);
      unawaited(_load(tab, reveal: objectKey));
    } else {
      activate(tab);
    }
    return tab;
  }

  void activate(BrowserTab? tab) {
    active = tab;
    _changed(persist: true);
    if (tab != null && !tab.loaded && !tab.loading) unawaited(refresh(tab));
  }

  void close(BrowserTab tab) {
    final index = tabs.indexOf(tab);
    tabs.remove(tab);
    ++tab.generation;
    _requests.remove(tab)?.cancel();
    if (active == tab) {
      activate(tabs.isEmpty ? null : tabs[index.clamp(0, tabs.length - 1)]);
    } else {
      _changed(persist: true);
    }
  }

  void go(BrowserTab tab, String prefix) {
    if (tab.prefix == prefix || !tab.target.includes(prefix)) return;
    tab.history.removeRange(tab.index + 1, tab.history.length);
    tab.history.add(prefix);
    tab.index++;
    _navigated(tab);
  }

  void back(BrowserTab tab) {
    if (!tab.canBack) return;
    tab.index--;
    _navigated(tab);
  }

  void forward(BrowserTab tab) {
    if (!tab.canForward) return;
    tab.index++;
    _navigated(tab);
  }

  void _navigated(BrowserTab tab) {
    tab.search = '';
    _changed(persist: true);
    unawaited(refresh(tab));
  }

  void search(BrowserTab tab, String query) {
    tab.search = query;
    unawaited(refresh(tab));
  }

  void selectionChanged(BrowserTab tab, String key, {required bool toggle}) {
    if (!toggle) {
      tab.selected
        ..clear()
        ..add(key);
    } else if (!tab.selected.remove(key)) {
      tab.selected.add(key);
    }
    _changed();
  }

  Future<void> refresh(BrowserTab tab) => _load(tab);
  Future<void> more(BrowserTab tab) => _load(tab, append: true);

  Future<void> _load(
    BrowserTab tab, {
    bool append = false,
    String? reveal,
  }) async {
    if (append && (tab.next.isEmpty || tab.loading)) return;
    final cursor = append ? tab.next : '';
    final generation = ++tab.generation;
    _requests.remove(tab)?.cancel();
    final cancellation = TosCancellation();
    _requests[tab] = cancellation;
    final prefix = tab.prefix;
    if (!append) {
      tab.rows.clear();
      tab.selected.clear();
      tab.next = '';
    }
    tab.loading = true;
    tab.error = null;
    _changed();
    try {
      final output = await clientFor(tab.target).listObjectsType2(
        ListObjectsType2Input(tab.target.bucket, '$prefix${tab.search}', 250)
          ..delimiter = '/'
          ..listOnlyOnce = true
          ..encodingType = 'url'
          ..continuationToken = cursor
          ..options = TosRequestOptions(
            cancellation: cancellation,
            timeout: const Duration(seconds: 30),
          ),
      );
      if (tab.generation != generation || _disposed) return;
      String decode(String key) =>
          output.encodingType == 'url' ? Uri.decodeComponent(key) : key;
      final page = <String, ObjectRow>{};
      for (final entry in output.commonPrefixes) {
        final key = decode(entry.prefix);
        if (key.startsWith(prefix) && key != prefix) {
          page[key] = ObjectRow(key, isFolder: true);
        }
      }
      for (final entry in output.contents) {
        final key = decode(entry.key);
        if (!key.startsWith(prefix) || key == prefix) continue;
        page.putIfAbsent(
          key,
          () => ObjectRow(
            key,
            isFolder: key.endsWith('/'),
            size: entry.size,
            modified: entry.lastModified,
            storage: entry.storageClass == null
                ? null
                : transStorageClassType(entry.storageClass!),
            etag: entry.etag,
          ),
        );
      }
      final existing = tab.rows.map((row) => row.key).toSet();
      tab.rows.addAll(page.values.where((row) => !existing.contains(row.key)));
      if (reveal != null && page.containsKey(reveal)) tab.selected.add(reveal);
      tab.next = output.isTruncated && output.nextContinuationToken != cursor
          ? output.nextContinuationToken
          : '';
    } catch (error) {
      if (tab.generation == generation) tab.error = error;
    } finally {
      if (tab.generation == generation) {
        _requests.remove(tab);
        tab.loading = false;
        tab.loaded = true;
        _changed();
      }
    }
  }

  Future<void> createFolder(BrowserTab tab, String name) async {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains(r'\')) {
      throw const FormatException('请输入单级目录名。');
    }
    await clientFor(tab.target).putObject(
      PutObjectInput(tab.target.bucket, '${tab.prefix}$name/')
        ..contentLength = 0
        ..ifNoneMatch = '*',
    );
    await refresh(tab);
  }

  Future<void> delete(BrowserTab tab, ObjectRow row) async {
    if (row.isFolder) return;
    await clientFor(tab.target).deleteObject(
      DeleteObjectInput(tab.target.bucket, row.key)
        ..options = const TosRequestOptions(retry: false),
    );
    await refresh(tab);
  }

  void _changed({bool persist = false}) {
    if (_disposed) return;
    notifyListeners();
    if (persist) {
      unawaited(
        store
            .save({
              'connections': connections
                  .map<Map<String, Object?>>(
                    (profile) => {
                      ...profile.toJson(),
                      if (profile.remember && profile.credentials != null)
                        'credentials': profile.credentials!.toJson(),
                    },
                  )
                  .toList(),
              'tabs': tabs.map((tab) => tab.toJson()).toList(),
              'active': active == null ? 0 : tabs.indexOf(active!),
            })
            .catchError((Object error) {
              settingsError = error;
              if (!_disposed) notifyListeners();
            }),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final request in _requests.values) {
      request.cancel();
    }
    for (final client in _clients.values) {
      client.close();
    }
    super.dispose();
  }
}
