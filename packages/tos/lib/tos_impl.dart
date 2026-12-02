part of 'tos.dart';

class _TosClientImpl extends TosClient {
  _ConfigHolder configHolder;
  _CredentialsProvider credentialsProvider;
  HttpClient client;
  _Signer signer = _Signer();

  _TosClientImpl(this.configHolder, this.credentialsProvider, this.client);

  Future<void> doRequest<T extends _InputTranslator, K extends _OutputParser>(
      T input, K output) async {
    _ConfigHolder ch = configHolder;
    checkBucketAndKey(input, ch);
    int retryCount = 0;
    while (true) {
      String operation = '';
      String requestUrl = '';
      int retryAfter = 0;
      HttpClientResponse response;
      try {
        _HttpRequest req = trans(input);
        operation = req.operation;
        autoRecognizeContentType(req, ch);
        signer.signHeader(req, credentialsProvider, ch);
        requestUrl = req.getRequestUrl(ch);
        response = await doRequestByClientOnce(
            req, Uri.parse(requestUrl), retryCount, ch);
        if (response.statusCode < 300) {
          var meta = checkResponse(response, output as RequestInfo);
          await parse(output, req, response, meta);
          return;
        }

        if ((response.statusCode < 500 &&
                response.statusCode != 429 &&
                response.statusCode != 408) ||
            retryCount >= ch.maxRetryCount ||
            !serverExceptionRetryable(operation)) {
          if (req.method == HttpMethod.httpMethodHead) {
            TosServerException newEx =
                TosServerException('', response.headers.value(headerEc) ?? '');
            newEx.message = 'unexpected status code: ${response.statusCode}';
            checkResponse(response, newEx);
            throw newEx;
          }
          String rawResult = await response.transform(utf8.decoder).join();
          if (rawResult.isEmpty) {
            TosServerException newEx =
                TosServerException('', response.headers.value(headerEc) ?? '');
            newEx.message = 'unexpected status code: ${response.statusCode}';
            checkResponse(response, newEx);
            throw newEx;
          }
          Map<String, dynamic> result = jsonDecode(rawResult);
          TosServerException newEx = TosServerException.withKey(
              result['Key'] ?? '', result['Code'] ?? '', result['EC'] ?? '');
          newEx.message = result['Message'] ?? '';
          newEx.hostId = result['HostId'] ?? '';
          newEx.resource = result['Resource'] ?? '';
          checkResponse(response, newEx);
          throw newEx;
        }

        if (response.statusCode == 503 || response.statusCode == 429) {
          retryAfter = getRetryAfter(response);
        }
      } catch (ex) {
        if (ex is TosException) {
          ex.requestUrl = requestUrl;
          rethrow;
        }

        if (retryCount >= ch.maxRetryCount ||
            !ioExceptionRetryable(operation)) {
          TosClientException newEx;
          if (ex is Error) {
            newEx = TosClientException.withMessage('do request error', ex);
          } else {
            newEx = TosClientException.withMessage('do request error: $ex');
          }
          newEx.requestUrl = requestUrl;
          throw newEx;
        }
      }
      retryCount++;
      await sleepForRetry(retryCount, retryAfter);
    }
  }

  _HttpRequest trans<T extends _InputTranslator>(T input) {
    try {
      return input._trans();
    } catch (ex) {
      throw TosClientException(ex);
    }
  }

  Future<void> parse<K extends _OutputParser>(K output, _HttpRequest req,
      HttpClientResponse response, Map<String, String> meta) async {
    try {
      await output._parse(req, response, meta);
    } catch (ex) {
      throw TosClientException(ex);
    }
  }

  void checkBucketAndKey<T>(T input, _ConfigHolder ch) {
    if (input is _BucketAndKeyInput) {
      if (input.key.isEmpty) {
        throw TosClientException.withMessage('invalid object name');
      }
      checkBucket(input.bucket, ch);
    } else if (input is _BucketInput) {
      checkBucket(input.bucket, ch);
    }
  }

  void checkBucket(String bucket, _ConfigHolder ch) {
    if (ch.isCustomDomain) {
      return;
    }

    bucket = bucket.trim();
    if (bucket.length < 3 || bucket.length > 63) {
      throw TosClientException.withMessage(
          'invalid bucket name, the length must be [3, 63]');
    }

    if (bucket.startsWith('-') || bucket.endsWith('-')) {
      throw TosClientException.withMessage(
          'invalid bucket name, the bucket name can be neither starting with \'-\' nor ending with \'-\'');
    }

    if (!_bucketRegex.hasMatch(bucket)) {
      throw TosClientException.withMessage(
          'invalid bucket name, the character set is illegal');
    }
  }

  Map<String, String> checkResponse(
      HttpClientResponse response, RequestInfo requestInfo) {
    var meta = <String, String>{};
    var header = <String, String>{};
    response.headers.forEach((key, value) {
      var val = value.join(',');
      if (key == headerRequestId) {
        requestInfo.requestId = val;
      } else if (key == headerId2) {
        requestInfo.id2 = val;
      } else if (key.startsWith(headerPrefixMeta)) {
        meta[_urlDecode(key.substring(headerPrefixMeta.length))] =
            _urlDecode(val);
      }
      header[key] = val;
    });
    requestInfo.statusCode = response.statusCode;
    requestInfo.header.addAll(header);
    return meta;
  }

  int getRetryAfter(HttpClientResponse response) {
    var retryAfter = response.headers.value(headerRetryAfter);
    if (retryAfter == null || retryAfter.isEmpty) {
      retryAfter = response.headers.value(headerRetryAfterLower);
    }

    if (retryAfter != null && retryAfter.isNotEmpty) {
      try {
        return int.parse(retryAfter);
      } catch (ex) {}
    }

    return 0;
  }

  bool serverExceptionRetryable(String operation) {
    return !_streamUploadOperations.containsKey(operation);
  }

  bool ioExceptionRetryable(String operation) {
    return !_noIdempotentOperations.containsKey(operation) &&
        !_streamUploadOperations.containsKey(operation);
  }

  Future<dynamic> sleepForRetry(int retryCount, int retryAfter) {
    var delay = baseDelayMs * (math.pow(2, retryCount) as int);
    if (delay > maxDelayMs) {
      delay = maxDelayMs;
    }

    retryAfter = retryAfter * 1000;
    if (retryAfter > delay) {
      delay = retryAfter;
    }

    return Future.delayed(Duration(milliseconds: delay));
  }

  Future<HttpClientResponse> doRequestByClientOnce(_HttpRequest req,
      Uri requestUrl, int retryCount, _ConfigHolder ch) async {
    HttpClientRequest request;
    switch (req.method) {
      case HttpMethod.httpMethodGet:
        request = await client.getUrl(requestUrl);
        break;
      case HttpMethod.httpMethodHead:
        request = await client.headUrl(requestUrl);
        break;
      case HttpMethod.httpMethodPut:
        request = await client.putUrl(requestUrl);
        break;
      case HttpMethod.httpMethodPost:
        request = await client.postUrl(requestUrl);
        break;
      case HttpMethod.httpMethodDelete:
        request = await client.deleteUrl(requestUrl);
        break;
    }
    request.followRedirects = false;
    var contentLength = -1;
    for (var entry in req.header.entries) {
      if (entry.key.toLowerCase() == headerContentLengthLower) {
        contentLength = int.parse(entry.value);
      }
      request.headers.add(entry.key, entry.value);
    }

    if (retryCount > 0) {
      request.headers.add(
          headerSdkRetryCount, 'attempt=$retryCount; max=${ch.maxRetryCount}');
    }

    var requestTimeout = Duration(milliseconds: ch.requestTimeout);
    if (req.body != null) {
      request.headers.chunkedTransferEncoding = contentLength == -1;
      var future = request.addStream(req.body!);
      if (ch.requestTimeout > 0) {
        future.timeout(requestTimeout);
      }
      var start = DateTime.now();
      await future;
      requestTimeout -= DateTime.now().difference(start);
    } else if (contentLength == -1) {
      request.headers.add(headerContentLength, 0);
      request.headers.chunkedTransferEncoding = false;
    }

    var future = request.close();
    if (ch.requestTimeout > 0) {
      future.timeout(requestTimeout);
    }
    return future;
  }

  void autoRecognizeContentType(_HttpRequest req, _ConfigHolder ch) {
    if (!ch.autoRecognizeContentType || req.key.isEmpty) {
      return;
    }

    if (req.header.containsKey(headerContentType)) {
      return;
    }

    if (!_autoRecognizeContentTypeOperations.containsKey(req.operation)) {
      return;
    }

    int idx;
    if ((idx = req.key.lastIndexOf('.')) >= 0) {
      var ct = _mimeTypes[req.key.substring(idx + 1).toLowerCase()];
      if (ct != null) {
        req.header[headerContentType] = ct;
      }
    }
  }

  @override
  void close() {
    client.close();
  }

  @override
  Future<CreateBucketOutput> createBucket(CreateBucketInput input) async {
    CreateBucketOutput output = CreateBucketOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<DeleteBucketOutput> deleteBucket(DeleteBucketInput input) async {
    DeleteBucketOutput output = DeleteBucketOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<HeadBucketOutput> headBucket(HeadBucketInput input) async {
    HeadBucketOutput output = HeadBucketOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<ListBucketsOutput> listBuckets(ListBucketsInput input) async {
    ListBucketsOutput output = ListBucketsOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<CopyObjectOutput> copyObject(CopyObjectInput input) async {
    CopyObjectOutput output = CopyObjectOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<DeleteObjectOutput> deleteObject(DeleteObjectInput input) async {
    DeleteObjectOutput output = DeleteObjectOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<AppendObjectOutput> appendObject(AppendObjectInput input) async {
    AppendObjectOutput output = AppendObjectOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<DeleteMultiObjectsOutput> deleteMultiObjects(
      DeleteMultiObjectsInput input) async {
    DeleteMultiObjectsOutput output = DeleteMultiObjectsOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<GetObjectOutput> getObject(GetObjectInput input) async {
    GetObjectOutput output = GetObjectOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<GetObjectAclOutput> getObjectAcl(GetObjectAclInput input) async {
    GetObjectAclOutput output = GetObjectAclOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<HeadObjectOutput> headObject(HeadObjectInput input) async {
    HeadObjectOutput output = HeadObjectOutput();
    await doRequest(input, output);
    return output;
  }


  @override
  Future<ListObjectVersionsOutput> listObjectVersions(
      ListObjectVersionsInput input) async {
    ListObjectVersionsOutput output = ListObjectVersionsOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<ListObjectsOutput> listObjects(ListObjectsInput input) async {
    ListObjectsOutput output = ListObjectsOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<ListObjectsType2Output> listObjectsType2(
      ListObjectsType2Input input) async {
    if (input.listOnlyOnce) {
      ListObjectsType2Output output = ListObjectsType2Output();
      await doRequest(input, output);
      return output;
    }

    ListObjectsType2Input tempInput =
        ListObjectsType2Input(input.bucket, input.prefix, input.maxKeys);
    tempInput.continuationToken = input.continuationToken;
    tempInput.startAfter = input.startAfter;
    tempInput.fetchMeta = input.fetchMeta;
    tempInput.delimiter = input.delimiter;
    tempInput.encodingType = input.encodingType;
    if (tempInput.maxKeys <= 0) {
      tempInput.maxKeys = defaultMaxKeys;
    }

    ListObjectsType2Output? output;
    while (true) {
      ListObjectsType2Output tempOutput = ListObjectsType2Output();
      await doRequest(tempInput, tempOutput);
      if (output == null) {
        output = tempOutput;
      } else {
        output.keyCount += tempOutput.keyCount;
        output.isTruncated = tempOutput.isTruncated;
        output.nextContinuationToken = tempOutput.nextContinuationToken;
        output.contents.addAll(tempOutput.contents);
        output.commonPrefixes.addAll(tempOutput.commonPrefixes);
      }

      if (!output.isTruncated ||
          (output.contents.length + output.commonPrefixes.length) >=
              tempInput.maxKeys ||
          output.keyCount >= tempInput.maxKeys) {
        break;
      }

      tempInput.continuationToken = tempOutput.nextContinuationToken;
      tempInput.maxKeys = tempInput.maxKeys - tempOutput.keyCount;
    }

    return output;
  }

  @override
  Future<PutObjectOutput> putObject(PutObjectInput input) async{
    PutObjectOutput output = PutObjectOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<PutObjectAclOutput> putObjectAcl(PutObjectAclInput input) async{
    PutObjectAclOutput output = PutObjectAclOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<SetObjectMetaOutput> setObjectMeta(SetObjectMetaInput input)async {
    SetObjectMetaOutput output = SetObjectMetaOutput();
    await doRequest(input, output);
    return output;
  }


  @override
  bool refreshCredentials(String ak, String sk, String securityToken) {
    var cp =
        _StaticCredentialsProvider(_CommonCredentials(ak, sk, securityToken));
    credentialsProvider = cp;
    return true;
  }

  @override
  bool refreshEndpointRegion(String endpoint, String region) {
    _ConfigHolder ch = _ConfigHolder();
    try {
      ch.check(endpoint, region);
      var old = configHolder;
      ch.maxRetryCount = old.maxRetryCount;
      ch.requestTimeout = old.requestTimeout;
      ch.connectionTimeout = old.connectionTimeout;
      ch.maxConnections = old.maxConnections;
      ch.idleConnectionTime = old.idleConnectionTime;
      ch.enableVerifySsl = old.enableVerifySsl;
      ch.autoRecognizeContentType = old.autoRecognizeContentType;
      ch.isCustomDomain = old.isCustomDomain;
      ch.proxyHost = old.proxyHost;
      ch.proxyPort = old.proxyPort;
      ch.proxyUsername = old.proxyUsername;
      ch.proxyPassword = old.proxyPassword;
      configHolder = ch;
      return true;
    } catch (ex) {
      return false;
    }
  }

  @override
  Future<AbortMultipartUploadOutput> abortMultipartUpload(
      AbortMultipartUploadInput input) async{
    AbortMultipartUploadOutput output = AbortMultipartUploadOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<CompleteMultipartUploadOutput> completeMultipartUpload(
      CompleteMultipartUploadInput input) async{
    CompleteMultipartUploadOutput output = CompleteMultipartUploadOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<CreateMultipartUploadOutput> createMultipartUpload(
      CreateMultipartUploadInput input) async{
    CreateMultipartUploadOutput output = CreateMultipartUploadOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<ListMultipartUploadsOutput> listMultipartUploads(
      ListMultipartUploadsInput input) async{
    ListMultipartUploadsOutput output = ListMultipartUploadsOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<ListPartsOutput> listParts(ListPartsInput input)async {
    ListPartsOutput output = ListPartsOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<PutObjectOutput> putObjectFromFile(
      PutObjectFromFileInput input) async {
    PutObjectOutput output = PutObjectOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<UploadPartOutput> uploadPart(UploadPartInput input) async{
    UploadPartOutput output = UploadPartOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<UploadPartCopyOutput> uploadPartCopy(UploadPartCopyInput input) async{
    UploadPartCopyOutput output = UploadPartCopyOutput();
    await doRequest(input, output);
    return output;
  }

  @override
  Future<UploadPartOutput> uploadPartFromFile(UploadPartFromFileInput input) async{
    UploadPartOutput output = UploadPartOutput();
    await doRequest(input, output);
    return output;
  }
}

class _HttpRequest {
  String operation = 'Default';
  HttpMethod method = HttpMethod.httpMethodGet;
  String bucket = '';
  String key = '';
  var header = <String, String>{};
  var query = <String, String>{};
  Stream<List<int>>? body;

  _HttpRequest();

  _HttpRequest.withBucket(String bucket) {
    this.bucket = bucket.trim();
  }

  _HttpRequest.withBucketAndKey(String bucket, this.key) {
    this.bucket = bucket.trim();
  }

  String getRequestUrl(_ConfigHolder configHolder) {
    var requestUrl = configHolder.getEndpoint(
        configHolder.isCustomDomain ? '' : bucket, key);
    if (query.isNotEmpty) {
      requestUrl += '?';
      var idx = 0;
      for (var entry in query.entries) {
        requestUrl += '${entry.key}=${entry.value}';
        if (idx != query.length - 1) {
          requestUrl += '&';
        }
        idx++;
      }
    }
    return requestUrl;
  }
}

mixin _InputTranslator {
  _HttpRequest _trans();
}

mixin _OutputParser {
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta);
}
