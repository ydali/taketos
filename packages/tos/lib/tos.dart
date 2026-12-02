library;

import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show
        File,
        HttpClient,
        HttpClientRequest,
        HttpClientResponse,
        HttpDate,
        Platform,
        X509Certificate;
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'common.dart';
import 'constant.dart';
import 'enum.dart';
import 'exception.dart';

part 'auth.dart';
part 'bucket.dart';
part 'builder.dart';
part 'config.dart';
part 'credential.dart';
part 'multipart.dart';
part 'object.dart';
part 'request_options.dart';
part 'tos_impl.dart';
part 'util.dart';

abstract class TosClient with _BucketApi, _ObjectApi, _MultipartApi {
  void close();

  bool refreshCredentials(String ak, String sk, String securityToken);

  bool refreshEndpointRegion(String endpoint, String region);
}
