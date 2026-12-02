part of 'tos.dart';

mixin _MultipartApi {
  Future<CreateMultipartUploadOutput> createMultipartUpload(
      CreateMultipartUploadInput input);

  Future<UploadPartOutput> uploadPart(UploadPartInput input);

  Future<UploadPartOutput> uploadPartFromFile(UploadPartFromFileInput input);

  Future<CompleteMultipartUploadOutput> completeMultipartUpload(
      CompleteMultipartUploadInput input);

  Future<AbortMultipartUploadOutput> abortMultipartUpload(
      AbortMultipartUploadInput input);

  Future<UploadPartCopyOutput> uploadPartCopy(UploadPartCopyInput input);

  Future<ListMultipartUploadsOutput> listMultipartUploads(
      ListMultipartUploadsInput input);

  Future<ListPartsOutput> listParts(ListPartsInput input);
}

class CreateMultipartUploadInput
    with
        _BucketAndKeyInput,
        _InputTranslator,
        _HttpBasicHeader,
        _AclHeader,
        _MiscHeader,
        _SseHeader,
        _SsecHeader {
  String encodingType = '';
  var meta = <String, String>{};
  bool forbidOverwrite = false;
  String tagging = '';
  int objectExpires = -1;

  CreateMultipartUploadInput([String bucket = '', String key = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'CreateMultipartUpload';
    req.method = HttpMethod.httpMethodPost;
    _setHttpBasicHeader(this, req.header);
    _setAclHeader(this, req.header);
    _setMiscHeader(this, req.header);
    _setSseHeader(this, req.header);
    _setSsecHeader(this, req.header);
    _transAndSetMeta(meta, req.header);
    if (forbidOverwrite) {
      req.header[headerForbidOverwrite] = forbidOverwrite.toString();
    }
    _mapInsert(req.header, headerTagging, tagging);
    if (objectExpires >= 0) {
      req.header[headerObjectExpires] = objectExpires.toString();
    }
    req.query['uploads'] = '';
    _mapInsert(req.query, queryEncodingType, encodingType);
    return req;
  }
}

class CreateMultipartUploadOutput with RequestInfo, _OutputParser {
  String bucket = '';
  String key = '';
  String uploadId = '';
  String encodingType = '';
  String ssecAlgorithm = '';
  String ssecKeyMd5 = '';
  String serverSideEncryption = '';
  String serverSideEncryptionKeyId = '';

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));
    bucket = result['Bucket'] ?? '';
    key = result['Key'] ?? '';
    uploadId = result['UploadId'] ?? '';
    encodingType = result['EncodingType'] ?? '';
    ssecAlgorithm = response.headers.value(headerSsecAlgorithm) ?? '';
    ssecKeyMd5 = response.headers.value(headerSsecKeyMd5) ?? '';
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
  }
}

class UploadPartBasicInput
    with
        _BucketAndKeyInput,
        _InputTranslator,
        _MultipartUploadQuery,
        _SsecHeader {
  String contentMd5 = '';
  int trafficLimit = 0;

  @override
  _HttpRequest _trans() {
    var req = _HttpRequest.withBucketAndKey(bucket, key);
    req.method = HttpMethod.httpMethodPut;
    req.operation = 'UploadPartBasic';
    _mapInsert(req.header, headerContentMd5, contentMd5);
    _setSsecHeader(this, req.header);
    if (trafficLimit > 0) {
      req.header[headerTrafficLimit] = trafficLimit.toString();
    }
    _setMultipartUploadQuery(this, req.query);
    return req;
  }
}

class UploadPartInput extends UploadPartBasicInput {
  Stream<List<int>>? content;
  int contentLength = -1;

  UploadPartInput(
      [String bucket = '',
      key = '',
      uploadId = '',
      int partNumber = 1,
      this.content]) {
    this.bucket = bucket;
    this.key = key;
    this.uploadId = uploadId;
    this.partNumber = partNumber;
  }

  @override
  _HttpRequest _trans() {
    var req = super._trans();
    req.operation = 'UploadPart';
    if (content != null) {
      if (contentLength >= 0) {
        req.body = _limitedStream(content!, contentLength);
      } else {
        req.body = content;
      }
    }
    return req;
  }
}

class UploadPartOutput with RequestInfo, _OutputParser {
  int partNumber = 1;
  String etag = '';
  String hashCrc64ecma = '';
  String ssecAlgorithm = '';
  String ssecKeyMd5 = '';
  String serverSideEncryption = '';
  String serverSideEncryptionKeyId = '';

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    partNumber = int.parse(req.query[queryPartNumber] ?? '1');
    etag = response.headers.value(headerETag) ?? '';
    hashCrc64ecma = response.headers.value(headerHashCrc64ecma) ?? '';
    ssecAlgorithm = response.headers.value(headerSsecAlgorithm) ?? '';
    ssecKeyMd5 = response.headers.value(headerSsecKeyMd5) ?? '';
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
    return Future.value();
  }
}

class UploadPartFromFileInput extends UploadPartBasicInput {
  int offset = 0;
  int partSize = -1;
  String filePath;

  UploadPartFromFileInput(
      [String bucket = '',
      key = '',
      uploadId = '',
      int partNumber = 1,
      this.filePath = '']) {
    this.bucket = bucket;
    this.key = key;
    this.uploadId = uploadId;
    this.partNumber = partNumber;
  }

  @override
  _HttpRequest _trans() {
    var req = super._trans();
    req.operation = 'UploadPartFromFile';
    if (offset < 0) {
      throw TosClientException.withMessage('invalid offset for upload part');
    }
    if (partSize >= 0) {
      req.header[headerContentLength] = partSize.toString();
    }

    if (filePath.isNotEmpty) {
      try {
        var file = File(filePath);
        if (partSize < 0) {
          var fileSize = file.lengthSync();
          req.header[headerContentLength] = (fileSize - offset).toString();
          req.body = file.openRead(offset, fileSize);
        } else {
          req.body = file.openRead(offset, offset + partSize);
        }
      } catch (ex) {
        throw TosClientException.withMessage('open file error', ex);
      }
    }
    return req;
  }
}

class CompleteMultipartUploadInput
    with _BucketAndKeyInput, _InputTranslator, _CallbackHeader {
  String uploadId;
  bool completeAll = false;
  bool forbidOverwrite = false;
  String ifMatch = '';
  String ifNoneMatch = '';
  var parts = <UploadedPart>[];

  CompleteMultipartUploadInput(
      [String bucket = '', key = '', this.uploadId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  CompleteMultipartUploadInput addPart(UploadedPart part) {
    parts.add(part);
    return this;
  }

  @override
  _HttpRequest _trans() {
    var req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'CompleteMultipartUpload';
    req.method = HttpMethod.httpMethodPost;
    if (uploadId.isEmpty) {
      throw TosClientException.withMessage('empty upload id');
    }

    if (completeAll) {
      req.header[headerCompleteAll] = 'yes';
    } else if (parts.isEmpty) {
      throw TosClientException.withMessage(
          'empty parts for complete multipart upload');
    } else {
      parts.sort((UploadedPart a, b) {
        if (a.partNumber < b.partNumber) {
          return -1;
        }
        if (a.partNumber > b.partNumber) {
          return 1;
        }
        return 0;
      });

      var partList = [];
      for (var part in parts) {
        partList.add({
          'ETag': part.etag,
          'PartNumber': part.partNumber,
        });
      }
      var body = jsonEncode({'Parts': partList});
      req.header[headerContentLength] = body.length.toString();
      req.body = _stringToStream(body);
    }

    _setCallbackHeader(this, req.header);
    _mapInsert(req.header, headerIfMatch, ifMatch);
    _mapInsert(req.header, headerIfNoneMatch, ifNoneMatch);
    if (forbidOverwrite) {
      req.header[headerForbidOverwrite] = forbidOverwrite.toString();
    }
    req.query[queryUploadId] = uploadId;
    return req;
  }
}

class UploadedPart {
  int partNumber;
  String etag;
  int size = 0;
  DateTime? lastModified;

  UploadedPart([this.partNumber = 1, this.etag = '']);
}

class CompleteMultipartUploadOutput with RequestInfo, _OutputParser {
  String bucket = '';
  String key = '';
  String etag = '';
  String location = '';
  String versionId = '';
  String hashCrc64ecma = '';
  List<UploadedPart>? completedParts;
  String callbackResult = '';
  String serverSideEncryption = '';
  String serverSideEncryptionKeyId = '';

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    var rawResult = await req.readText(response);
    if (req.header.containsKey(headerCallback)) {
      if (response.statusCode == 203) {
        Map<String, dynamic> result = jsonDecode(rawResult);
        TosServerException newEx = TosServerException.withKey(
            result['Key'] ?? '', result['Code'] ?? '', result['EC'] ?? '');
        newEx.message = result['Message'] ?? '';
        newEx.hostId = result['HostId'] ?? '';
        newEx.resource = result['Resource'] ?? '';
        throw newEx;
      }
      bucket = req.bucket;
      key = req.key;
      etag = response.headers.value(headerETag) ?? '';
      location = response.headers.value(headerLocation) ?? '';
      callbackResult = rawResult;
    } else {
      Map<String, dynamic> result = jsonDecode(rawResult);
      bucket = result['Bucket'] ?? '';
      key = result['Key'] ?? '';
      etag = result['ETag'] ?? '';
      location = result['Location'] ?? '';
      if (result.containsKey('CompletedParts')) {
        completedParts = [];
        for (var part in result['CompletedParts'] ?? []) {
          var up = UploadedPart(part['PartNumber'] ?? -1, part['ETag'] ?? '');
          up.size = part['Size'] ?? -1;
          up.lastModified = _parseIso8601(part['LastModified']);
          completedParts!.add(up);
        }
      }
    }
    versionId = response.headers.value(headerVersionId) ?? '';
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
    hashCrc64ecma = response.headers.value(headerHashCrc64ecma) ?? '';
  }
}

class AbortMultipartUploadInput with _BucketAndKeyInput, _InputTranslator {
  String uploadId;

  AbortMultipartUploadInput(
      [String bucket = '', String key = '', this.uploadId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    if (uploadId.isEmpty) {
      throw TosClientException.withMessage('empty upload id');
    }
    var req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'AbortMultipartUpload';
    req.method = HttpMethod.httpMethodDelete;
    req.query[queryUploadId] = uploadId;
    return req;
  }
}

class AbortMultipartUploadOutput with RequestInfo, _OutputParser {
  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    return Future.value();
  }
}

class UploadPartCopyInput
    with
        _BucketAndKeyInput,
        _InputTranslator,
        _SsecHeader,
        _CopySourceHeader,
        _CopySourceSSecHeader,
        _CopySourceIfConditionHeader,
        _MultipartUploadQuery {
  int copySourceRangeStart = -1;
  int copySourceRangeEnd = -1;
  String copySourceRange = '';
  int trafficLimit = 0;

  UploadPartCopyInput(
      [String bucket = '',
      key = '',
      uploadId = '',
      partNumber = 1,
      String srcBucket = '',
      String srcKey = '',
      String srcVersionId = '']) {
    this.bucket = bucket;
    this.key = key;
    this.uploadId = uploadId;
    this.partNumber = partNumber;
    this.srcBucket = srcBucket;
    this.srcKey = srcKey;
    this.srcVersionId = srcVersionId;
  }

  @override
  _HttpRequest _trans() {
    var req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'UploadPartCopy';
    req.method = HttpMethod.httpMethodPut;
    if (copySourceRange.isNotEmpty) {
      if (!copySourceRange.startsWith('bytes=')) {
        throw TosClientException.withMessage(
            'invalid copy source range format');
      }
      req.header[headerCopySourceRange] = copySourceRange;
    } else if (copySourceRangeStart >= 0 &&
        copySourceRangeEnd >= 0 &&
        copySourceRangeStart <= copySourceRangeEnd) {
      req.header[headerCopySourceRange] =
          'bytes=$copySourceRangeStart-$copySourceRangeEnd';
    }

    _setCopySourceHeader(this, req.header);
    _setCopySourceIfConditionHeader(this, req.header);
    _setCopySourceSSecHeader(this, req.header);
    _setSsecHeader(this, req.header);
    if (trafficLimit > 0) {
      req.header[headerTrafficLimit] = trafficLimit.toString();
    }
    _setMultipartUploadQuery(this, req.query);
    return req;
  }
}

class UploadPartCopyOutput with RequestInfo, _OutputParser {
  int partNumber = 1;
  String etag = '';
  DateTime? lastModified;
  String copySourceVersionId = '';
  String ssecAlgorithm = '';
  String ssecKeyMd5 = '';
  String serverSideEncryption = '';
  String serverSideEncryptionKeyId = '';

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));
    var etag = result['ETag'];
    if (etag == null || etag.toString().isEmpty) {
      TosServerException ex =
          TosServerException(result['Code'] ?? '', result['EC'] ?? '');
      ex.hostId = result['HostId'] ?? '';
      ex.resource = result['Resource'] ?? '';
      ex.message = result['Message'] ?? '';
      ex.key = result['Key'] ?? '';
      ex.requestId = requestId;
      ex.id2 = id2;
      ex.statusCode = statusCode;
      ex.header = header;
      throw ex;
    }

    this.etag = etag;
    lastModified = _parseIso8601(result['LastModified']);
    copySourceVersionId =
        response.headers.value(headerCopySourceVersionId) ?? '';
    ssecAlgorithm = response.headers.value(headerSsecAlgorithm) ?? '';
    ssecKeyMd5 = response.headers.value(headerSsecKeyMd5) ?? '';
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
  }
}

class ListMultipartUploadsInput
    with _BucketInput, _InputTranslator, _ListCommonQuery {
  String keyMarker = '';
  String uploadIdMarker = '';
  int maxUploads = -1;

  ListMultipartUploadsInput(
      [String bucket = '', String prefix = '', this.maxUploads = -1]) {
    this.bucket = bucket;
    this.prefix = prefix;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'ListMultipartUploads';
    req.method = HttpMethod.httpMethodGet;
    _setListCommonQuery(this, req.query);
    _mapInsert(req.query, queryKeyMarker, keyMarker);
    _mapInsert(req.query, queryVersionIdMarker, uploadIdMarker);
    if (maxUploads >= 0) {
      req.query[queryMaxUploads] = maxUploads.toString();
    }
    req.query['uploads'] = '';
    return req;
  }
}

class ListMultipartUploadsOutput with RequestInfo, _OutputParser {
  String bucket = '';
  String prefix = '';
  String keyMarker = '';
  String uploadIdMarker = '';
  int maxUploads = -1;
  String delimiter = '';
  bool isTruncated = false;
  String encodingType = '';
  String nextKeyMarker = '';
  String nextUploadIdMarker = '';
  var commonPrefixes = <ListedCommonPrefix>[];
  var uploads = <ListedUpload>[];

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));
    bucket = result['Bucket'] ?? '';
    prefix = result['Prefix'] ?? '';
    keyMarker = result['KeyMarker'] ?? '';
    uploadIdMarker = result['UploadIdMarker'] ?? '';
    maxUploads = result['MaxUploads'] ?? -1;
    delimiter = result['Delimiter'] ?? '';
    isTruncated = result['IsTruncated'] ?? false;
    encodingType = result['EncodingType'] ?? '';
    nextKeyMarker = result['NextKeyMarker'] ?? '';
    nextUploadIdMarker = result['NextUploadIdMarker'] ?? '';

    List<dynamic> uploads = result['Uploads'] ?? [];
    ListedUpload lu;
    for (var item in uploads) {
      lu = ListedUpload();
      lu.key = item['Key'] ?? '';
      lu.uploadId = item['UploadId'] ?? '';
      lu.owner.id = item['Owner']?['ID'] ?? '';
      lu.storageClass = parseStorageClassType(item['StorageClass'] ?? '');
      lu.initiated = _parseIso8601(item['Initiated']);
      this.uploads.add(lu);
    }

    List<dynamic> commonPrefixes = result['CommonPrefixes'] ?? [];
    for (var item in commonPrefixes) {
      ListedCommonPrefix pre = ListedCommonPrefix();
      pre.prefix = item['Prefix'] ?? '';
      this.commonPrefixes.add(pre);
    }
  }
}

class ListedUpload {
  String key = '';
  String uploadId = '';
  Owner owner = Owner();
  StorageClassType? storageClass;
  DateTime? initiated;
}

class ListPartsInput with _BucketAndKeyInput, _InputTranslator {
  String uploadId;
  int partNumberMarker = 0;
  int maxParts;

  ListPartsInput(
      [String bucket = '',
      String key = '',
      this.uploadId = '',
      this.maxParts = -1]) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    if (uploadId.isEmpty) {
      throw TosClientException.withMessage('empty upload id');
    }
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'ListParts';
    req.method = HttpMethod.httpMethodGet;
    req.query[queryUploadId] = uploadId.toString();
    if (partNumberMarker >= 0) {
      req.query[queryPartNumberMarker] = partNumberMarker.toString();
    }
    if (maxParts >= 0) {
      req.query[queryMaxParts] = maxParts.toString();
    }
    return req;
  }
}

class ListPartsOutput with RequestInfo, _OutputParser {
  String bucket = '';
  String key = '';
  String uploadId = '';
  int partNumberMarker = 0;
  int maxParts = -1;
  bool isTruncated = false;
  int nextPartNumberMarker = 0;
  StorageClassType? storageClass;
  Owner owner = Owner();
  var parts = <UploadedPart>[];

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));
    bucket = result['Bucket'] ?? '';
    key = result['Key'] ?? '';
    uploadId = result['UploadId'] ?? '';
    partNumberMarker = result['PartNumberMarker'] ?? -1;
    maxParts = result['MaxParts'] ?? -1;
    isTruncated = result['IsTruncated'] ?? false;
    nextPartNumberMarker = result['NextPartNumberMarker'] ?? -1;
    storageClass = parseStorageClassType(result['StorageClass'] ?? '');
    owner.id = result['Owner']?['ID'] ?? '';

    List<dynamic> parts = result['Parts'] ?? [];
    UploadedPart up;
    for (var item in parts) {
      up = UploadedPart();
      up.partNumber = item['PartNumber'] ?? -1;
      up.etag = item['ETag'] ?? '';
      up.size = item['Size'] ?? -1;
      up.lastModified = _parseIso8601(item['LastModified']);
      this.parts.add(up);
    }
  }
}
