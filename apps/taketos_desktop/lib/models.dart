import 'package:tos/exception.dart';

class Credentials {
  const Credentials(this.accessKey, this.secretKey, this.token);
  final String accessKey;
  final String secretKey;
  final String token;

  Map<String, String> toJson() => {
    'ak': accessKey,
    'sk': secretKey,
    'token': token,
  };
  factory Credentials.fromJson(Map<String, dynamic> json) => Credentials(
    json['ak'] as String,
    json['sk'] as String,
    json['token'] as String,
  );
}

class Connection {
  Connection({
    required this.id,
    required this.name,
    required this.region,
    required this.endpoint,
    this.credentials,
    this.remember = false,
    List<BucketTarget>? saved,
  }) : saved = saved ?? [];

  final String id;
  final String name;
  final String region;
  final String endpoint;
  final Credentials? credentials;
  final bool remember;
  final List<BucketTarget> saved;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'region': region,
    'endpoint': endpoint,
    'saved': saved.map((target) => target.toJson()).toList(),
  };
}

class BucketTarget {
  const BucketTarget(
    this.connectionId,
    this.bucket,
    this.region,
    this.endpoint, [
    this.root = '',
  ]);
  final String connectionId;
  final String bucket;
  final String region;
  final String endpoint;
  final String root;
  String get id => '$connectionId/$bucket/$region/$endpoint/$root';
  String get address => tosAddress(bucket, root);
  bool includes(String key) => key.startsWith(root);

  Map<String, String> toJson() => {
    'connection': connectionId,
    'bucket': bucket,
    'region': region,
    'endpoint': endpoint,
    'root': root,
  };
  factory BucketTarget.fromJson(Map<String, dynamic> json) => BucketTarget(
    json['connection'] as String,
    json['bucket'] as String,
    json['region'] as String,
    json['endpoint'] as String,
    json['root'] as String,
  );
}

class ObjectRow {
  const ObjectRow(
    this.key, {
    this.isFolder = false,
    this.size,
    this.modified,
    this.storage,
    this.etag,
  });
  final String key;
  final bool isFolder;
  final int? size;
  final DateTime? modified;
  final String? storage;
  final String? etag;

  String nameAt(String prefix) {
    final name = key.startsWith(prefix) ? key.substring(prefix.length) : key;
    return isFolder && name.endsWith('/')
        ? name.substring(0, name.length - 1)
        : name;
  }
}

class BrowserTab {
  BrowserTab(this.target, String initial) : history = [initial];
  final BucketTarget target;
  final List<String> history;
  int index = 0;
  int generation = 0;
  String search = '';
  bool loading = false;
  bool loaded = false;
  String next = '';
  Object? error;
  final rows = <ObjectRow>[];
  final selected = <String>{};
  String get prefix => history[index];
  bool get canBack => index > 0;
  bool get canForward => index + 1 < history.length;

  Map<String, Object> toJson() => {'target': target.toJson(), 'prefix': prefix};
}

String defaultEndpoint(String region) => 'https://tos-$region.volces.com';

String endpointFor(String input, String region) {
  final value = input.trim();
  final uri = Uri.parse(
    value.isEmpty
        ? defaultEndpoint(region)
        : value.contains('://')
        ? value
        : 'https://$value',
  );
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host)) {
    throw const FormatException('请输入有效的 HTTPS 地域 Endpoint。');
  }
  return uri.origin;
}

bool validRegion(String value) =>
    RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)+$').hasMatch(value);

String tosAddress(String bucket, String key) =>
    'tos://$bucket/${key.split('/').map(Uri.encodeComponent).join('/')}';

({String bucket, String key}) parseTosAddress(String value) {
  final match = RegExp(r'^tos://([a-z0-9][a-z0-9-]{1,61}[a-z0-9])(?:/(.*))?$')
      .firstMatch(value.trim());
  if (match == null) throw const FormatException('请输入 tos://桶名/路径/。');
  final key = (match[2] ?? '').split('/').map(Uri.decodeComponent).join('/');
  if (key.split('/').any((segment) => segment == '.' || segment == '..')) {
    throw const FormatException('该路径包含无法安全访问的点路径段。');
  }
  return (bucket: match[1]!, key: key);
}

String describeError(Object error) {
  if (error is TosServerException) {
    final message = switch (error.code) {
      'ExpiredToken' || 'InvalidSecurityToken' => 'STS 凭证已过期或无效，请编辑连接。',
      'AccessDenied' => '没有此操作的 TOS 权限。',
      _ => error.statusCode == 403 ? '访问被拒绝，请检查权限或凭证。' : error.message,
    };
    final details = [
      'HTTP ${error.statusCode}',
      if (error.code.isNotEmpty) error.code,
      if (error.requestId.isNotEmpty) '请求 ID ${error.requestId}',
    ];
    return '$message\n${details.join(' · ')}';
  }
  if (error is TosClientException) {
    final cause = error.cause;
    return error.message.isNotEmpty
        ? error.message
        : cause?.toString() ?? 'TOS 请求失败。';
  }
  return error.toString();
}

String bytesLabel(int? size) {
  if (size == null || size < 0) return '—';
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var value = size.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}
