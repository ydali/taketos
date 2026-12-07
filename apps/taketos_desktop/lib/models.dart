import 'package:tos/exception.dart';

enum TransferOption {
  uploadTasks('最大上传任务数', 2, 1, 100),
  uploadParts('上传分片并发数', 3, 1, 100),
  downloadTasks('最大下载任务数', 2, 1, 100),
  timeout('请求超时', 120, 30, 3600, '秒'),
  partSize('上传分片大小', 64, 5, 1024, 'MiB'),
  retries('重试次数', 3, 0, 20);

  const TransferOption(
    this.label,
    this.initial,
    this.min,
    this.max, [
    this.unit,
  ]);
  final String label;
  final int initial;
  final int min;
  final int max;
  final String? unit;

  bool accepts(int? value) => value != null && value >= min && value <= max;
}

class TransferSettings {
  const TransferSettings([this._values = const {}]);
  final Map<TransferOption, int> _values;

  int operator [](TransferOption option) => _values[option] ?? option.initial;
  Duration get timeout => Duration(seconds: this[TransferOption.timeout]);

  Map<String, int> toJson() => {
    for (final option in TransferOption.values) option.name: this[option],
  };

  factory TransferSettings.fromJson(Map<String, dynamic>? json) {
    final values = <TransferOption, int>{};
    for (final option in TransferOption.values) {
      final value = json?[option.name];
      if (value is int && option.accepts(value)) values[option] = value;
    }
    return TransferSettings(values);
  }
}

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
    this.autoLogin = false,
    this.accessPath = '',
    bool? customEndpoint,
    String? accessKeyId,
    Credentials? storedCredentials,
    List<BucketTarget>? saved,
  }) : customEndpoint =
           customEndpoint ??
           endpoint !=
               '${endpoint.startsWith('http://') ? 'http' : 'https'}://tos-$region.volces.com',
       accessKeyId =
           accessKeyId ??
           credentials?.accessKey ??
           storedCredentials?.accessKey ??
           '',
       _storedCredentials = storedCredentials,
       saved = saved ?? [];

  final String id;
  String name;
  final String region;
  final String endpoint;
  final Credentials? credentials;
  final bool remember;
  final bool autoLogin;
  final bool customEndpoint;
  final String accessKeyId;
  final String accessPath;
  final Credentials? _storedCredentials;
  final List<BucketTarget> saved;

  bool get https => endpoint.startsWith('https://');

  String get displayName {
    if (name != '-' && name.isNotEmpty) return name;
    if (accessKeyId.length <= 4) return 'AK 连接';
    final suffix = accessKeyId.substring(accessKeyId.length - 4);
    return 'AK ••••$suffix';
  }

  Credentials? get rememberedCredentials =>
      remember ? credentials ?? _storedCredentials : null;

  BucketTarget? get initialTarget {
    if (accessPath.isEmpty) return null;
    final parsed = parseTosAddress(accessPath);
    return BucketTarget(id, parsed.bucket, region, endpoint, parsed.key);
  }

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'region': region,
    'endpoint': endpoint,
    'accessKeyId': accessKeyId,
    'accessPath': accessPath,
    'customEndpoint': customEndpoint,
    'autoLogin': autoLogin,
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

class FavoritePath {
  const FavoritePath(this.target, this.prefix);
  final BucketTarget target;
  final String prefix;

  String get address => tosAddress(target.bucket, prefix);
  String get label =>
      prefix.split('/').where((part) => part.isNotEmpty).lastOrNull ??
      target.bucket;

  bool matches(BrowserTab tab) =>
      target.connectionId == tab.target.connectionId &&
      target.region == tab.target.region &&
      target.endpoint == tab.target.endpoint &&
      target.bucket == tab.target.bucket &&
      prefix == tab.prefix;

  Map<String, Object> toJson() => {'target': target.toJson(), 'prefix': prefix};

  factory FavoritePath.fromJson(Map<String, dynamic> json) => FavoritePath(
    BucketTarget.fromJson(json['target'] as Map<String, dynamic>),
    json['prefix'] as String,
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

enum FileSortColumn { name, size, modified }

class BrowserTab {
  BrowserTab(this.target, String initial) : history = [initial];
  BucketTarget target;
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
  String? selectionAnchor;
  FileSortColumn? sortColumn;
  bool sortAscending = true;
  String get prefix => history[index];
  bool get canBack => index > 0;
  bool get canForward => index + 1 < history.length;

  Map<String, Object> toJson() => {'target': target.toJson(), 'prefix': prefix};
}

String endpointFor(String input, String region, {bool? https}) {
  final value = input.trim();
  final uri = Uri.parse(
    value.isEmpty
        ? 'https://tos-$region.volces.com'
        : value.contains('://')
        ? value
        : 'https://$value',
  );
  if ((uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.port < 1 ||
      uri.port > 65535 ||
      !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host)) {
    throw const FormatException('请输入有效的 Endpoint 域名或 HTTP(S) 地址。');
  }
  return (https == null ? uri : uri.replace(scheme: https ? 'https' : 'http'))
      .origin;
}

bool validRegion(String value) =>
    RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)+$').hasMatch(value);

// TOS listing responses use form encoding: a bare '+' represents a space.
String decodeListedTosKey(String value, String encodingType) =>
    encodingType == 'url' ? Uri.decodeQueryComponent(value) : value;

String tosAddress(String bucket, String key) =>
    'tos://$bucket/${key.split('/').map(Uri.encodeComponent).join('/')}';

({String bucket, String key}) parseTosAddress(String value) {
  final match = RegExp(r'^tos://([a-z0-9][a-z0-9-]{1,61}[a-z0-9])(?:/(.*))?$')
      .firstMatch(value.trim());
  if (match == null) throw const FormatException('请输入 tos://桶名/路径/。');
  final String key;
  try {
    // Pasted addresses can mix literal Unicode with percent escapes.
    final path = (match[2] ?? '').replaceAllMapped(
      RegExp(r'[^\x00-\x7f]+', unicode: true),
      (raw) => Uri.encodeComponent(raw[0]!),
    );
    key = path.split('/').map(Uri.decodeComponent).join('/');
  } on ArgumentError {
    throw const FormatException('路径中的百分号需要编码成 %25。');
  }
  if (key.split('/').any((segment) => segment == '.' || segment == '..')) {
    throw const FormatException('该路径包含无法安全访问的点路径段。');
  }
  return (bucket: match[1]!, key: key);
}

String describeError(Object error) {
  if (error is TosServerException) {
    final message = switch (error.code) {
      'PermanentRedirect' => '请确认所选地域与桶所在地域一致。',
      'SignatureDoesNotMatch' => _describeSignatureError(error),
      'ExpiredToken' || 'InvalidSecurityToken' => 'STS 凭证已过期或无效，请编辑连接。',
      'AccessDenied' => '没有此操作的 TOS 权限。',
      _ => error.statusCode == 403 ? '访问被拒绝，请检查权限或凭证。' : error.message,
    };
    final details = [
      'HTTP ${error.statusCode}',
      if (error.code.isNotEmpty) error.code,
      if (error.ec.isNotEmpty) 'EC ${error.ec}',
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

String _describeSignatureError(TosServerException error) {
  const title = 'TOS 签名校验失败。';
  final comparison = error.signatureComparison;
  if (comparison?.requestMatches == false) {
    final components = comparison!.differences
        .map(
          (part) => switch (part) {
            TosSigningComponent.timestamp => '请求时间',
            TosSigningComponent.scope => '签名地域或凭证范围',
            TosSigningComponent.method => '请求方法',
            TosSigningComponent.path => '请求路径',
            TosSigningComponent.query => '查询参数',
            TosSigningComponent.headers => '请求头值',
            TosSigningComponent.signedHeaders => '参与签名的头字段',
            TosSigningComponent.payload => '请求体摘要',
          },
        )
        .join('、');
    return '$title'
        '本机与服务端的待签名内容不同。'
        '${components.isEmpty ? '' : '差异涉及$components。'}'
        '请复制错误详情。';
  }
  if (comparison?.signatureMatches == false) {
    return '$title'
        '服务端记录的签名值与本机发出的不同。请复制错误详情。';
  }
  if (comparison?.requestMatches == true) {
    final detail = comparison?.signatureMatches == true
        ? '已核对待签名内容和发出的签名值均一致，但服务端拒绝该签名。'
        : '已核对待签名内容一致，但服务端拒绝该签名。';
    return '$title$detail 请复制错误详情。';
  }
  return '$title'
      '服务端未返回可核对的签名摘要。请复制错误详情。';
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
