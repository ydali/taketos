import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:tos/enum.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

import 'local_store.dart';
import 'models.dart';
import 'transfers.dart' show maxObjectBytes, partSizeFor;

part 'object_operations.dart';
part 'multipart_copy.dart';
part 'folder_copy.dart';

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
  final _recentIds = <String>[];
  final tabs = <BrowserTab>[];
  final favorites = <FavoritePath>[];
  final discovered = <String, List<BucketTarget>>{};
  final connectionErrors = <String, Object>{};
  final discovering = <String>{};
  final _clients = <(Connection, String, String), TosClient>{};
  final _requests = <BrowserTab, TosCancellation>{};
  BrowserTab? active;
  Object? settingsError;
  TransferSettings transferSettings = const TransferSettings();

  void updateTransferSettings(TransferSettings settings) {
    transferSettings = settings;
    _changed(persist: true);
  }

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

  List<Connection> get recentConnections =>
      _recentIds.map(connectionFor).whereType<Connection>().toList();

  void removeHistory(Connection profile) {
    _recentIds.remove(profile.id);
    _changed(persist: true);
  }

  void renameHistory(Connection profile, String name) {
    if (connectionFor(profile.id) != profile) return;
    profile.name = name.isEmpty ? '-' : name;
    _changed(persist: true);
  }

  FavoritePath? favoriteFor(BrowserTab tab) =>
      favorites.where((favorite) => favorite.matches(tab)).firstOrNull;

  void toggleFavorite(BrowserTab tab) {
    final existing = favoriteFor(tab);
    if (existing == null) {
      favorites.add(FavoritePath(tab.target, tab.prefix));
      _changed(persist: true);
    } else {
      removeFavorite(existing);
    }
  }

  void removeFavorite(FavoritePath favorite) {
    if (favorites.remove(favorite)) _changed(persist: true);
  }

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
      transferSettings = TransferSettings.fromJson(
        data['transferSettings'] as Map<String, dynamic>?,
      );
      for (final value in data['connections'] as List<dynamic>? ?? const []) {
        final entry = value as Map<String, dynamic>;
        final secret = entry['credentials'] as Map<String, dynamic>?;
        final stored = secret == null ? null : Credentials.fromJson(secret);
        final autoLogin = entry['autoLogin'] as bool? ?? (stored != null);
        connections.add(
          Connection(
            id: entry['id'] as String,
            name: entry['name'] as String,
            region: entry['region'] as String,
            endpoint: entry['endpoint'] as String,
            credentials: autoLogin ? stored : null,
            storedCredentials: stored,
            remember: stored != null,
            autoLogin: autoLogin,
            accessKeyId: entry['accessKeyId'] as String?,
            accessPath: entry['accessPath'] as String? ?? '',
            customEndpoint: entry['customEndpoint'] as bool?,
            saved: (entry['saved'] as List<dynamic>? ?? const [])
                .map(
                  (item) => BucketTarget.fromJson(item as Map<String, dynamic>),
                )
                .toList(),
          ),
        );
      }
      _recentIds.addAll(
        (data['recentConnections'] as List<dynamic>?)?.cast<String>() ??
            connections.reversed.map((profile) => profile.id),
      );
      for (final value in data['favorites'] as List<dynamic>? ?? const []) {
        final favorite = FavoritePath.fromJson(value as Map<String, dynamic>);
        if (connectionFor(favorite.target.connectionId) != null &&
            favorite.target.includes(favorite.prefix)) {
          favorites.add(favorite);
        }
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
    for (final profile in connections) {
      if (profile.credentials == null) continue;
      final target = profile.initialTarget;
      if (target == null) {
        unawaited(discover(profile));
      } else if (!tabs.any((tab) => tab.target.id == target.id)) {
        final tab = BrowserTab(target, target.root);
        tabs.add(tab);
        active ??= tab;
      }
    }
    final current = active;
    if (current != null &&
        connectionFor(current.target.connectionId)?.credentials != null) {
      unawaited(refresh(current));
    } else {
      _changed();
    }
  }

  Future<void> connect(Connection profile) async {
    final target = profile.initialTarget;
    final client = _newClient(profile, profile.region, profile.endpoint);
    List<BucketTarget>? buckets;
    BrowserTab? preview;
    try {
      if (target == null) {
        buckets = await _listBuckets(profile, client);
      } else {
        final output = await client.listObjectsType2(
          _listingInput(target, target.root),
        );
        final tab = BrowserTab(target, target.root);
        _applyListing(tab, output, cursor: '');
        preview = tab;
      }
      if (_disposed) return;
    } on TosServerException catch (error) {
      if (target == null && error.code == 'AccessDenied') {
        throw StateError(
          '没有列桶权限，请填写已授权的桶或目录作为访问路径。\n'
          '${describeError(error)}',
        );
      }
      rethrow;
    } finally {
      if (_disposed || (buckets == null && preview == null)) client.close();
    }
    _clients[(profile, profile.region, profile.endpoint)] = client;
    final index = connections.indexWhere((item) => item.id == profile.id);
    final previous = index == -1 ? null : connections[index];

    BucketTarget rebase(BucketTarget entry) =>
        previous != null &&
            entry.endpoint == previous.endpoint &&
            entry.region == previous.region
        ? BucketTarget(
            entry.connectionId,
            entry.bucket,
            profile.region,
            profile.endpoint,
            entry.root,
          )
        : entry;

    for (var i = 0; i < profile.saved.length; i++) {
      profile.saved[i] = rebase(profile.saved[i]);
    }
    if (index < 0) {
      connections.add(profile);
    } else {
      connections[index] = profile;
      for (var i = 0; i < favorites.length; i++) {
        final favorite = favorites[i];
        if (favorite.target.connectionId != profile.id) continue;
        final target = rebase(favorite.target);
        if (target != favorite.target) {
          favorites[i] = FavoritePath(target, favorite.prefix);
        }
      }
      for (final tab in tabs.where(
        (tab) => tab.target.connectionId == profile.id,
      )) {
        _requests.remove(tab)?.cancel();
        tab.generation++;
        tab.target = rebase(tab.target);
        tab.loading = false;
        tab.loaded = false;
        tab.error = null;
        tab.rows.clear();
        tab.selected.clear();
        tab.next = '';
      }
    }
    _recentIds
      ..remove(profile.id)
      ..insert(0, profile.id);
    final counts = <String, int>{};
    _recentIds.removeWhere((id) {
      final entry = connectionFor(id);
      if (entry == null) return true;
      final ak = entry.accessKeyId.isEmpty ? id : entry.accessKeyId;
      if (!counts.containsKey(ak) && counts.length >= 100) return true;
      final count = counts.update(ak, (value) => value + 1, ifAbsent: () => 1);
      return count > 500;
    });
    discovering.remove(profile.id);
    connectionErrors.remove(profile.id);
    discovered.remove(profile.id);
    if (buckets != null) discovered[profile.id] = buckets;
    if (target != null) {
      profile.saved.removeWhere(
        (entry) => entry.bucket == target.bucket && entry.root == target.root,
      );
      profile.saved.add(target);
      final tab =
          tabs
              .where(
                (entry) =>
                    entry.target.id == target.id && entry.prefix == target.root,
              )
              .firstOrNull ??
          preview!;
      if (!tabs.contains(tab)) tabs.add(tab);
      if (!identical(tab, preview)) tab.rows.addAll(preview!.rows);
      tab.search = '';
      tab.next = preview!.next;
      tab.loaded = true;
      activate(tab);
    } else {
      _changed(persist: true);
      if (active?.target.connectionId == profile.id) {
        unawaited(refresh(active!));
      }
    }
  }

  void removeConnection(Connection profile) {
    connections.removeWhere((item) => item.id == profile.id);
    favorites.removeWhere(
      (favorite) => favorite.target.connectionId == profile.id,
    );
    _recentIds.remove(profile.id);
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
    if (profile.credentials == null || !discovering.add(profile.id)) return;
    connectionErrors.remove(profile.id);
    _changed();
    try {
      final target = BucketTarget(
        profile.id,
        '',
        profile.region,
        profile.endpoint,
      );
      final buckets = await _listBuckets(profile, clientFor(target));
      if (connectionFor(profile.id) == profile) {
        discovered[profile.id] = buckets;
      }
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

  Future<List<BucketTarget>> _listBuckets(
    Connection profile,
    TosClient client,
  ) async {
    final output = await client.listBuckets(
      ListBucketsInput()
        ..options = const TosRequestOptions(timeout: Duration(seconds: 30)),
    );
    final buckets = <BucketTarget>[];
    for (final bucket in output.buckets) {
      final region = bucket.location;
      if (!validRegion(region) ||
          (profile.customEndpoint && region != profile.region)) {
        continue;
      }
      try {
        final endpoint = profile.customEndpoint
            ? profile.endpoint
            : endpointFor(
                profile.https ? bucket.extranetEndpoint : '',
                region,
                https: profile.https,
              );
        buckets.add(BucketTarget(profile.id, bucket.name, region, endpoint));
      } on FormatException {
        // One unsupported endpoint should not hide the remaining buckets.
      }
    }
    return buckets;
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

  void selectionChanged(
    BrowserTab tab,
    String key, {
    required bool toggle,
    bool extend = false,
  }) {
    if (extend && tab.selectionAnchor != null) {
      final start = tab.rows.indexWhere(
        (row) => row.key == tab.selectionAnchor,
      );
      final end = tab.rows.indexWhere((row) => row.key == key);
      if (start >= 0 && end >= 0) {
        if (!toggle) tab.selected.clear();
        final first = start < end ? start : end;
        final last = start < end ? end : start;
        tab.selected.addAll(
          tab.rows.getRange(first, last + 1).map((row) => row.key),
        );
        _changed();
        return;
      }
    }
    tab.selectionAnchor = key;
    if (!toggle) {
      tab.selected
        ..clear()
        ..add(key);
    } else if (!tab.selected.remove(key)) {
      tab.selected.add(key);
    }
    _changed();
  }

  void selectLoadedRows(BrowserTab tab, {required bool selected}) {
    tab.selected.clear();
    tab.selectionAnchor = null;
    if (selected) tab.selected.addAll(tab.rows.map((row) => row.key));
    _changed();
  }

  void sortRows(BrowserTab tab, FileSortColumn column) {
    tab.sortAscending = tab.sortColumn != column || !tab.sortAscending;
    tab.sortColumn = column;
    _sortRows(tab);
    _changed();
  }

  void _sortRows(BrowserTab tab) {
    final column = tab.sortColumn;
    if (column == null) return;
    final direction = tab.sortAscending ? 1 : -1;

    int byName(ObjectRow a, ObjectRow b) {
      final name = a
          .nameAt(tab.prefix)
          .toLowerCase()
          .compareTo(b.nameAt(tab.prefix).toLowerCase());
      return name == 0 ? a.key.compareTo(b.key) : name;
    }

    int compareValues<T>(T? a, T? b, int Function(T, T) compare) {
      if (a == null) return b == null ? 0 : 1;
      if (b == null) return -1;
      return direction * compare(a, b);
    }

    tab.rows.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      if (column == FileSortColumn.name) return direction * byName(a, b);
      if (a.isFolder) return byName(a, b);
      final order = switch (column) {
        FileSortColumn.name => 0,
        FileSortColumn.size => compareValues(
          a.size,
          b.size,
          (x, y) => x.compareTo(y),
        ),
        FileSortColumn.modified => compareValues(
          a.modified,
          b.modified,
          (x, y) => x.compareTo(y),
        ),
      };
      return order == 0 ? byName(a, b) : order;
    });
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
      tab.selectionAnchor = null;
      tab.next = '';
    }
    tab.loading = true;
    tab.error = null;
    _changed();
    try {
      final output = await clientFor(tab.target).listObjectsType2(
        _listingInput(
          tab.target,
          '$prefix${tab.search}',
          cursor: cursor,
          cancellation: cancellation,
        ),
      );
      if (tab.generation != generation || _disposed) return;
      _applyListing(tab, output, cursor: cursor, reveal: reveal);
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

  ListObjectsType2Input _listingInput(
    BucketTarget target,
    String prefix, {
    String cursor = '',
    TosCancellation? cancellation,
  }) => ListObjectsType2Input(target.bucket, prefix, 250)
    ..delimiter = '/'
    ..listOnlyOnce = true
    ..encodingType = 'url'
    ..continuationToken = cursor
    ..options = TosRequestOptions(
      cancellation: cancellation,
      timeout: const Duration(seconds: 30),
    );

  void _applyListing(
    BrowserTab tab,
    ListObjectsType2Output output, {
    required String cursor,
    String? reveal,
  }) {
    final prefix = tab.prefix;
    final page = <String, ObjectRow>{};
    for (final entry in output.commonPrefixes) {
      final key = decodeListedTosKey(entry.prefix, output.encodingType);
      if (key.startsWith(prefix) && key != prefix) {
        page[key] = ObjectRow(key, isFolder: true);
      }
    }
    for (final entry in output.contents) {
      final key = decodeListedTosKey(entry.key, output.encodingType);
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
    _sortRows(tab);
    if (reveal != null && page.containsKey(reveal)) tab.selected.add(reveal);
    tab.next = output.isTruncated && output.nextContinuationToken != cursor
        ? output.nextContinuationToken
        : '';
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
                      if (profile.rememberedCredentials case final secret?)
                        'credentials': secret.toJson(),
                    },
                  )
                  .toList(),
              'recentConnections': List<String>.of(_recentIds),
              'transferSettings': transferSettings.toJson(),
              'favorites': favorites
                  .map((favorite) => favorite.toJson())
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
