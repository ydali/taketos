part of 'tos.dart';

class _Signer {
  void signHeader(_HttpRequest req, _CredentialsProvider credentialsProvider,
      _ConfigHolder configHolder) {
    var cred = credentialsProvider.credentials(3600);
    var isAnonymous = cred.ak().isEmpty || cred.sk().isEmpty;
    if (!isAnonymous && cred.securityToken().isNotEmpty) {
      req.header[headerSecurityToken] = cred.securityToken();
    }
    var region = configHolder.region ?? '';
    var dateAndCredentialScope = calcDateAndCredentialScope(region);
    var bucket = configHolder.isCustomDomain ? '' : req.bucket;
    req.header[headerHost] = configHolder.getHost(bucket);
    req.header[headerRequestDate] = dateAndCredentialScope[0];

    var canonicalAndSignedHeaders = calcCanonicalHeaders(req);
    var canonicalRequest = calcCanonicalRequest(
        req, canonicalAndSignedHeaders[0], canonicalAndSignedHeaders[1], false);
    if (isAnonymous) {
      return;
    }

    var stringToSign = calcStringToSign(
        dateAndCredentialScope[0], dateAndCredentialScope[2], canonicalRequest);
    var signature = calcSignature(
        stringToSign, dateAndCredentialScope[1], region, cred.sk());

    var authorization =
        '$algorithm Credential=${cred.ak()}/${dateAndCredentialScope[2]}, SignedHeaders=${canonicalAndSignedHeaders[1]}, Signature=$signature';
    req.header[headerAuthorization] = authorization;
  }

  List<String> calcDateAndCredentialScope(String region) {
    var utc = DateTime.now().toUtc();
    var shortDate =
        '${utc.year.toString()}${utc.month.toString().padLeft(2, '0')}${utc.day.toString().padLeft(2, '0')}';
    var longDate =
        '${shortDate}T${utc.hour.toString().padLeft(2, '0')}${utc.minute.toString().padLeft(2, '0')}${utc.second.toString().padLeft(2, '0')}Z';

    var credentialScope = '$shortDate/$region/$serviceTag/$requestTag';
    return [longDate, shortDate, credentialScope];
  }

  List<String> calcCanonicalHeaders(_HttpRequest req) {
    var keys = <String>[];
    var allHeaders = <String, String>{};
    for (var entry in req.header.entries) {
      var key = entry.key.toLowerCase();
      keys.add(key);
      allHeaders[key] = entry.value;
    }

    keys.sort();

    var canonicalHeaders = '';
    var signedHeaders = '';
    for (var key in keys) {
      if (key != headerHostLower &&
          key != headerContentTypeLower &&
          !key.startsWith(headerPrefix)) {
        continue;
      }
      signedHeaders += key;
      signedHeaders += ';';
      canonicalHeaders += '$key:${allHeaders[key]?.trim()}\n';
    }

    signedHeaders = signedHeaders.substring(0, signedHeaders.length - 1);
    return [canonicalHeaders, signedHeaders];
  }

  String calcCanonicalRequest(_HttpRequest req, String canonicalHeaders,
      String signedHeaders, bool isQuery) {
    var canonicalRequest = transHttpMethod(req.method);
    canonicalRequest += '\n';
    canonicalRequest += '/';
    if (req.key.isNotEmpty) {
      canonicalRequest += _urlEncode(req.key, true);
    }
    canonicalRequest += '\n';
    if (req.query.isNotEmpty) {
      var keys = <String>[];
      for (var key in req.query.keys) {
        keys.add(key);
      }
      keys.sort();
      for (var key in keys) {
        var val = _urlEncode(req.query[key] ?? '', false);
        req.query.remove(key);
        key = _urlEncode(key, false);
        req.query[key] = val;
        canonicalRequest += '$key=$val';
        canonicalRequest += '&';
      }
      canonicalRequest =
          canonicalRequest.substring(0, canonicalRequest.length - 1);
    }

    canonicalRequest += '\n';
    canonicalRequest += canonicalHeaders;
    canonicalRequest += '\n';
    canonicalRequest += signedHeaders;
    canonicalRequest += '\n';
    if (isQuery) {
      canonicalRequest += unsignedPayload;
    } else {
      canonicalRequest += emptyHashPayload;
    }
    return canonicalRequest;
  }

  String calcStringToSign(
      String longDate, String credentialScope, String canonicalRequest) {
    return '$algorithm\n$longDate\n$credentialScope\n${sha256.convert(utf8.encode(canonicalRequest))}';
  }

  String calcSignature(
      String stringToSign, String shortDate, String region, String sk) {
    return '${Hmac(sha256, calcSigningKey(shortDate, region, sk)).convert(utf8.encode(stringToSign))}';
  }

// kSecret = *Your Secret Access Key*
// kDate = HMAC(kSecret, Date)
// kRegion = HMAC(kDate, Region)
// kService = HMAC(kRegion, Service)
// kSigning = HMAC(kService, 'request')
  List<int> calcSigningKey(String shortDate, String region, String sk) {
    var kDate =
        Hmac(sha256, utf8.encode(sk)).convert(utf8.encode(shortDate)).bytes;
    var kRegion = Hmac(sha256, kDate).convert(utf8.encode(region)).bytes;
    var kService = Hmac(sha256, kRegion).convert(utf8.encode(serviceTag)).bytes;
    var kSigning =
        Hmac(sha256, kService).convert(utf8.encode(requestTag)).bytes;
    return kSigning;
  }
}
