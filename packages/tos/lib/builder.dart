part of 'tos.dart';

class TosClientBuilder {
  // Keep the original builder property available to existing callers.
  // ignore: library_private_types_in_public_api
  _ConfigHolder configHolder = _ConfigHolder();
  String _ak = '';
  String _sk = '';
  String _securityToken = '';
  String? _region;
  String? _endpoint;

  TosClient build() {
    configHolder.check(_endpoint, _region);
    var client = HttpClient();
    client.autoUncompress = false;
    client.userAgent = configHolder.userAgent;
    client.connectionTimeout =
        Duration(milliseconds: configHolder.connectionTimeout);
    client.maxConnectionsPerHost = configHolder.maxConnections;
    client.idleTimeout =
        Duration(milliseconds: configHolder.idleConnectionTime);

    if (!configHolder.enableVerifySsl) {
      client.badCertificateCallback =
          (X509Certificate cert, String host, int port) {
        return true;
      };
    }

    client.findProxy = (Uri url) {
      return 'DIRECT';
    };
    if (configHolder.proxyHost != null && configHolder.proxyHost!.isNotEmpty) {
      var proxyHost = configHolder.proxyHost!.trim().toLowerCase();
      while (proxyHost.isNotEmpty && proxyHost.endsWith('/')) {
        proxyHost = proxyHost.substring(0, proxyHost.length - 1);
      }

      if (proxyHost.isNotEmpty) {
        if (configHolder.proxyUsername != null &&
            configHolder.proxyUsername!.isNotEmpty &&
            configHolder.proxyPassword != null &&
            configHolder.proxyPassword!.isNotEmpty) {
          if (configHolder.proxyPort >= 0) {
            proxyHost =
                'PROXY ${configHolder.proxyUsername}:${configHolder.proxyPassword}@$proxyHost:${configHolder.proxyPort}';
          } else {
            Uri u = Uri.parse(proxyHost);
            proxyHost =
                'PROXY ${configHolder.proxyUsername}:${configHolder.proxyPassword}@${u.host}:${u.port}';
          }
        } else {
          if (configHolder.proxyPort >= 0) {
            proxyHost = 'PROXY $proxyHost:${configHolder.proxyPort}';
          } else {
            Uri u = Uri.parse(proxyHost);
            proxyHost = 'PROXY ${u.host}:${u.port}';
          }
        }

        ((ph) {
          client.findProxy = (Uri url) {
            return ph;
          };
        })(proxyHost);
      }
    }

    var cp = _StaticCredentialsProvider(
        _CommonCredentials(_ak, _sk, _securityToken));
    return _TosClientImpl(configHolder, cp, client);
  }

  TosClientBuilder ak(String ak) {
    _ak = ak;
    return this;
  }

  TosClientBuilder sk(String sk) {
    _sk = sk;
    return this;
  }

  TosClientBuilder securityToken(String securityToken) {
    _securityToken = securityToken;
    return this;
  }

  TosClientBuilder region(String region) {
    _region = region;
    return this;
  }

  TosClientBuilder endpoint(String endpoint) {
    _endpoint = endpoint;
    return this;
  }

  TosClientBuilder connectionTimeout(int connectionTimeout) {
    if (connectionTimeout > 0) {
      configHolder.connectionTimeout = connectionTimeout;
    }
    return this;
  }

  TosClientBuilder requestTimeout(int requestTimeout) {
    if (requestTimeout >= 0) {
      configHolder.requestTimeout = requestTimeout;
    }
    return this;
  }

  TosClientBuilder maxConnections(int maxConnections) {
    if (maxConnections > 0) {
      configHolder.maxConnections = maxConnections;
    }
    return this;
  }

  TosClientBuilder idleConnectionTime(int idleConnectionTime) {
    if (idleConnectionTime > 0) {
      configHolder.idleConnectionTime = idleConnectionTime;
    }
    return this;
  }

  TosClientBuilder enableVerifySsl(bool enableVerifySsl) {
    configHolder.enableVerifySsl = enableVerifySsl;
    return this;
  }

  TosClientBuilder maxRetryCount(int maxRetryCount) {
    configHolder.maxRetryCount = maxRetryCount;
    return this;
  }

  TosClientBuilder autoRecognizeContentType(bool autoRecognizeContentType) {
    configHolder.autoRecognizeContentType = autoRecognizeContentType;
    return this;
  }

  TosClientBuilder isCustomDomain(bool isCustomDomain) {
    configHolder.isCustomDomain = isCustomDomain;
    return this;
  }

  TosClientBuilder proxyHost(String proxyHost) {
    configHolder.proxyHost = proxyHost;
    return this;
  }

  TosClientBuilder proxyPort(int proxyPort) {
    configHolder.proxyPort = proxyPort;
    return this;
  }

  TosClientBuilder proxyUsername(String proxyUsername) {
    configHolder.proxyUsername = proxyUsername;
    return this;
  }

  TosClientBuilder proxyPassword(String proxyPassword) {
    configHolder.proxyPassword = proxyPassword;
    return this;
  }
}
