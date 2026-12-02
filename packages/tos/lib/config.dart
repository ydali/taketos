part of 'tos.dart';

class _ConfigHolder {
  String userAgent =
      've-tos-dart-sdk/$sdkVersion (${Platform.operatingSystem}/${Platform.operatingSystemVersion};${Platform.version})';
  String? region;
  int maxRetryCount = defaultMaxRetryCount;
  int requestTimeout = defaultRequestTimeout;
  int connectionTimeout = defaultConnectionTimeout;
  int maxConnections = defaultMaxConnections;
  int idleConnectionTime = defaultIdleTimeout;
  bool enableVerifySsl = defaultEnableVerifySsl;
  bool autoRecognizeContentType = defaultAutoRecognizeContentType;
  bool isCustomDomain = defaultIsCustomDomain;
  String? proxyHost;
  int proxyPort = -1;
  String? proxyUsername;
  String? proxyPassword;
  String? schema;
  String? domain;

  void check(String? endpoint, String? region) {
    if (region == null || region.isEmpty) {
      throw TosClientException.withMessage('no region specified');
    }

    var ep = endpoint?.trim();
    if (ep == null || ep.isEmpty) {
      ep = regionMap[region];
    }

    if (ep == null || ep.isEmpty) {
      throw TosClientException.withMessage('no endpoint specified');
    }

    var domainAndSchema = splitEndpoint(ep.toLowerCase());
    this.region = region;
    domain = domainAndSchema[0];
    schema = domainAndSchema[1];
  }

  List<String> splitEndpoint(String ep) {
    while (ep.isNotEmpty && ep.endsWith('/')) {
      ep = ep.substring(0, ep.length - 1);
    }

    ep = ep.trim();
    if (ep.isEmpty) {
      throw TosClientException.withMessage('invalid endpoint');
    }
    String schema;
    String domain;
    Uri uri;
    if (ep.startsWith(schemaHttp)) {
      schema = schemaHttp;
      uri = Uri.parse(ep);
    } else if (ep.startsWith(schemaHttps)) {
      schema = schemaHttps;
      uri = Uri.parse(ep);
    } else {
      schema = schemaHttps;
      uri = Uri.parse(schemaHttps + ep);
    }

    if (uri.host.isEmpty) {
      throw TosClientException.withMessage('invalid endpoint');
    }
    domain = '${uri.host}:${uri.port}';
    return [domain, schema];
  }

  String getHost(String bucket) {
    return getHostWithDomain(bucket, '');
  }

  String getHostWithDomain(String bucket, String domain) {
    domain = domain.isEmpty ? this.domain ?? '' : domain;
    return bucket.isEmpty ? domain : '$bucket.$domain';
  }

  String getEndpoint(String bucket, String key) {
    return getEndpointWithDomain(bucket, key, '', '', false);
  }

  String getEndpointWithDomain(String bucket, String key, String schema,
      String domain, bool mustAddKey) {
    var endpoint = schema.isEmpty ? this.schema ?? '' : schema;
    if (bucket.isNotEmpty) {
      endpoint = '$endpoint$bucket.';
    }

    endpoint = domain.isEmpty ? '$endpoint${this.domain}' : '$endpoint$domain';

    if (key.isNotEmpty && (mustAddKey || bucket.isNotEmpty)) {
      endpoint = '$endpoint/${_urlEncode(key, true)}';
    }
    return endpoint;
  }
}
