part of 'tos.dart';

mixin _ObjectApi {
  Future<CopyObjectOutput> copyObject(CopyObjectInput input);

  Future<RenameObjectOutput> renameObject(RenameObjectInput input);

  Future<GetObjectTaggingOutput> getObjectTagging(GetObjectTaggingInput input);

  Future<DeleteObjectOutput> deleteObject(DeleteObjectInput input);

  Future<DeleteMultiObjectsOutput> deleteMultiObjects(
      DeleteMultiObjectsInput input);

  Future<GetObjectAclOutput> getObjectAcl(GetObjectAclInput input);

  Future<PutObjectAclOutput> putObjectAcl(PutObjectAclInput input);

  Future<HeadObjectOutput> headObject(HeadObjectInput input);

  Future<ListObjectsOutput> listObjects(ListObjectsInput input);

  Future<ListObjectsType2Output> listObjectsType2(ListObjectsType2Input input);

  Future<ListObjectVersionsOutput> listObjectVersions(
      ListObjectVersionsInput input);

  Future<SetObjectMetaOutput> setObjectMeta(SetObjectMetaInput input);

  Future<GetObjectOutput> getObject(GetObjectInput input);

  Future<AppendObjectOutput> appendObject(AppendObjectInput input);

  Future<PutObjectOutput> putObject(PutObjectInput input);

  Future<PutObjectOutput> putObjectFromFile(PutObjectFromFileInput input);
}

class CopyObjectInput
    with
        _BucketAndKeyInput,
        _InputTranslator,
        _CopySourceHeader,
        _HttpBasicHeader,
        _CopySourceIfConditionHeader,
        _CopySourceSSecHeader,
        _SsecHeader,
        _SseHeader,
        _AclHeader,
        _MiscHeader {
  MetadataDirectiveType? metadataDirective;
  Map<String, String> meta = {};
  int trafficLimit = 0;
  bool forbidOverwrite = false;
  String ifMatch = '';
  String ifNoneMatch = '';
  String tagging = '';
  TaggingDirectiveType? taggingDirective;
  int objectExpires = -1;

  CopyObjectInput(
      [String bucket = '',
      String key = '',
      String srcBucket = '',
      String srcKey = '',
      String srcVersionId = '']) {
    this.bucket = bucket;
    this.key = key;
    this.srcBucket = srcBucket;
    this.srcKey = srcKey;
    this.srcVersionId = srcVersionId;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'CopyObject';
    req.method = HttpMethod.httpMethodPut;
    _setCopySourceHeader(this, req.header);
    _setHttpBasicHeader(this, req.header);
    _setCopySourceIfConditionHeader(this, req.header);
    _setCopySourceSSecHeader(this, req.header);
    _setSsecHeader(this, req.header);
    _setSseHeader(this, req.header);
    _setAclHeader(this, req.header);
    _setMiscHeader(this, req.header);
    _transAndSetMeta(meta, req.header);

    if (metadataDirective != null) {
      req.header[headerMetadataDirective] =
          transMetadataDirectiveType(metadataDirective!);
    }

    if (trafficLimit > 0) {
      req.header[headerTrafficLimit] = trafficLimit.toString();
    }

    if (forbidOverwrite) {
      req.header[headerForbidOverwrite] = forbidOverwrite.toString();
    }
    _mapInsert(req.header, headerXIfMatch, ifMatch);
    _mapInsert(req.header, headerIfNoneMatch, ifNoneMatch);
    if (tagging.isNotEmpty) {
      if (taggingDirective != null) {
        req.header[headerTaggingDirective] =
            transTaggingDirectiveType(taggingDirective!);
      }
      req.header[headerTagging] = tagging;
    }
    if (objectExpires >= 0) {
      req.header[headerObjectExpires] = objectExpires.toString();
    }
    return req;
  }
}

class CopyObjectOutput with RequestInfo, _OutputParser {
  String etag = '';
  DateTime? lastModified;
  String copySourceVersionId = '';
  String versionId = '';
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
    versionId = response.headers.value(headerVersionId) ?? '';
    ssecAlgorithm = response.headers.value(headerSsecAlgorithm) ?? '';
    ssecKeyMd5 = response.headers.value(headerSsecKeyMd5) ?? '';
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
  }
}

class GetObjectTaggingInput with _BucketAndKeyInput, _InputTranslator {
  final String versionId;

  GetObjectTaggingInput(String bucket, String key, [this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    final request = _HttpRequest.withBucketAndKey(bucket, key);
    request.operation = 'GetObjectTagging';
    request.method = HttpMethod.httpMethodGet;
    request.query['tagging'] = '';
    _mapInsert(request.query, queryVersionId, versionId);
    return request;
  }
}

class GetObjectTaggingOutput with RequestInfo, _OutputParser {
  final tags = <String, String>{};

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) async {
    final result = jsonDecode(await req.readText(response)) as Map<String, dynamic>;
    final items = result['TagSet']?['Tags'] as List<dynamic>? ?? const [];
    for (final tag in items) {
      tags[tag['Key'] as String] = tag['Value'] as String;
    }
  }
}

class RenameObjectInput with _BucketAndKeyInput, _InputTranslator {
  final String destinationKey;
  bool forbidOverwrite = true;

  RenameObjectInput(String bucket, String key, this.destinationKey) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    if (destinationKey.isEmpty || destinationKey == key) {
      throw TosClientException.withMessage('invalid rename destination');
    }
    final request = _HttpRequest.withBucketAndKey(bucket, key);
    request.operation = 'RenameObject';
    request.method = HttpMethod.httpMethodPut;
    request.query['rename'] = '';
    request.query['name'] = destinationKey;
    request.header[headerForbidOverwrite] = forbidOverwrite.toString();
    return request;
  }
}

class RenameObjectOutput with RequestInfo, _OutputParser {
  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) async {}
}

class DeleteObjectInput with _BucketAndKeyInput, _InputTranslator {
  String versionId = '';

  DeleteObjectInput(
      [String bucket = '', String key = '', this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'DeleteObject';
    req.method = HttpMethod.httpMethodDelete;
    _mapInsert(req.query, queryVersionId, versionId);
    return req;
  }
}

class DeleteObjectOutput with RequestInfo, _OutputParser {
  bool deleteMarker = false;
  String versionId = '';

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    versionId = response.headers.value(headerVersionId) ?? '';
    deleteMarker = (response.headers.value(headerDeleteMarker) ?? '') == 'true';
    return Future.value();
  }
}

class DeleteMultiObjectsInput with _BucketInput, _InputTranslator {
  var objects = <ObjectTobeDeleted>[];
  bool quiet = false;

  DeleteMultiObjectsInput([String bucket = '', this.quiet = false]) {
    this.bucket = bucket;
  }

  DeleteMultiObjectsInput addObject(ObjectTobeDeleted obj) {
    objects.add(obj);
    return this;
  }

  @override
  _HttpRequest _trans() {
    if (objects.isEmpty) {
      throw TosClientException.withMessage('empty objects for delete');
    }
    var json = <String, dynamic>{};
    json['Quiet'] = quiet;
    var objectList = <Map<String, String>>[];
    for (var object in objects) {
      objectList.add(object.versionId.isEmpty
          ? {
              'Key': object.key,
            }
          : {
              'Key': object.key,
              'VersionId': object.versionId,
            });
    }
    json['Objects'] = objectList;
    var body = jsonEncode(json);
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'DeleteMultiObjects';
    req.method = HttpMethod.httpMethodPost;
    req.query['delete'] = '';
    req.header[headerContentMd5] = _base64Encode(_md5EncodeString(body));
    req.header[headerContentLength] = body.length.toString();
    req.body = _stringToStream(body);
    return req;
  }
}

class ObjectTobeDeleted {
  String key = '';
  String versionId = '';

  ObjectTobeDeleted([this.key = '', this.versionId = '']);
}

class DeleteMultiObjectsOutput with RequestInfo, _OutputParser {
  var deleted = <Deleted>[];
  var error = <DeleteError>[];

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));

    List<dynamic> deleted = result['Deleted'] ?? [];
    if (deleted.isNotEmpty) {
      for (var item in deleted) {
        var deleted = Deleted();
        deleted.key = item['Key'] ?? '';
        deleted.versionId = item['VersionId'] ?? '';
        deleted.deleteMarker = item['DeleteMarker'] ?? false;
        deleted.deleteMarkerVersionId = item['DeleteMarkerVersionId'] ?? '';
        this.deleted.add(deleted);
      }
    }

    List<dynamic> error = result['Error'] ?? [];
    if (error.isNotEmpty) {
      for (var item in error) {
        var de = DeleteError();
        de.key = item['Key'] ?? '';
        de.versionId = item['VersionId'] ?? '';
        de.code = item['Code'] ?? '';
        de.message = item['Message'] ?? '';
        this.error.add(de);
      }
    }
  }
}

class Deleted {
  String key = '';
  String versionId = '';
  bool deleteMarker = false;
  String deleteMarkerVersionId = '';
}

class DeleteError {
  String key = '';
  String versionId = '';
  String code = '';
  String message = '';
}

class GetObjectAclInput with _BucketAndKeyInput, _InputTranslator {
  String versionId = '';

  GetObjectAclInput(
      [String bucket = '', String key = '', this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'GetObjectAcl';
    req.method = HttpMethod.httpMethodGet;
    req.query['acl'] = '';
    _mapInsert(req.query, queryVersionId, versionId);
    return req;
  }
}

class GetObjectAclOutput with RequestInfo, _OutputParser {
  String versionId = '';
  Owner owner = Owner();
  var grants = <Grant>[];
  bool bucketOwnerEntrusted = false;
  bool isDefault = false;

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));
    owner.id = result['Owner']?['ID'] ?? '';
    bucketOwnerEntrusted = result['BucketOwnerEntrusted'] ?? false;
    isDefault = result['IsDefault'] ?? false;
    List<dynamic> grants = result['Grants'] ?? [];
    for (var item in grants) {
      var grant = Grant();
      grant.permission = parsePermissionType(item['Permission'] ?? '');
      grant.grantee.id = item['Grantee']?['ID'] ?? '';
      grant.grantee.type = parseGranteeType(item['Grantee']?['Type'] ?? '');
      if (grant.grantee.type == GranteeType.granteeGroup) {
        grant.grantee.canned =
            parseCannedType(item['Grantee']?['Canned'] ?? '');
      }
      this.grants.add(grant);
    }

    versionId = response.headers.value(headerVersionId) ?? '';
  }
}

class PutObjectAclInput with _BucketAndKeyInput, _InputTranslator, _AclHeader {
  String versionId = '';
  Owner owner = Owner();
  var grants = <Grant>[];
  bool bucketOwnerEntrusted = false;
  bool isDefault = false;

  PutObjectAclInput(
      [String bucket = '', String key = '', this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  PutObjectAclInput addGrant(Grant grant) {
    grants.add(grant);
    return this;
  }

  @override
  _HttpRequest _trans() {
    if (acl != null && grants.isNotEmpty) {
      throw TosClientException.withMessage(
          'both acl and grants are set for put object acl');
    }
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'PutObjectAcl';
    req.method = HttpMethod.httpMethodPut;
    if (acl != null) {
      _setAclHeader(this, req.header);
    } else if (grants.isEmpty) {
      throw TosClientException.withMessage(
          'neither acl nor grants is set for put object acl');
    } else if (owner.id.isEmpty) {
      throw TosClientException.withMessage('empty owner id for put object acl');
    } else {
      var json = <String, dynamic>{};
      json['Owner'] = {
        'ID': owner.id,
      };
      var grantList = <Map<String, dynamic>>[];
      for (var grant in grants) {
        var grantee = {
          'Type': grant.grantee.type == null
              ? 'Group'
              : transGranteeType(grant.grantee.type!),
        };
        if (grantee['Type'] == 'Group') {
          grantee['Canned'] = grant.grantee.canned == null
              ? ''
              : transCannedType(grant.grantee.canned!);
        } else {
          grantee['ID'] = grant.grantee.id;
        }
        grantList.add({
          'Grantee': grantee,
          'Permission': grant.permission == null
              ? ''
              : transPermissionType(grant.permission!),
        });
      }
      json['Grants'] = grantList;
      json['BucketOwnerEntrusted'] = bucketOwnerEntrusted;
      json['IsDefault'] = isDefault;
      var body = jsonEncode(json);
      req.body = _stringToStream(body);
      req.header[headerContentLength] = body.length.toString();
    }
    req.query['acl'] = '';
    _mapInsert(req.query, queryVersionId, versionId);
    return req;
  }
}

class PutObjectAclOutput with RequestInfo, _OutputParser {
  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    return Future.value();
  }
}

class HeadObjectInput
    with _BucketAndKeyInput, _InputTranslator, _IfConditionHeader, _SsecHeader {
  String versionId = '';

  HeadObjectInput([String bucket = '', String key = '', this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'HeadObject';
    req.method = HttpMethod.httpMethodHead;
    _setIfConditionHeader(this, req.header);
    _setSsecHeader(this, req.header);
    _mapInsert(req.query, queryVersionId, versionId);
    return req;
  }
}

class HeadObjectOutput with RequestInfo, _OutputParser {
  String etag = '';
  DateTime? lastModified;
  bool deleteMarker = false;
  String ssecAlgorithm = '';
  String ssecKeyMd5 = '';
  String versionId = '';
  String websiteRedirectLocation = '';
  String objectType = '';
  String hashCrc64ecma = '';
  StorageClassType? storageClass;
  var meta = <String, String>{};
  int contentLength = 0;
  String cacheControl = '';
  String contentDisposition = '';
  String contentEncoding = '';
  String contentLanguage = '';
  String contentType = '';
  DateTime? expires;
  RestoreInfo? restoreInfo;
  String serverSideEncryption = '';
  String serverSideEncryptionKeyId = '';
  ReplicationStatusType? replicationStatus;

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    etag = response.headers.value(headerETag) ?? '';
    lastModified = _parseRfc1123(response.headers.value(headerLastModified));
    deleteMarker = (response.headers.value(headerDeleteMarker) ?? '') == 'true';
    ssecAlgorithm = response.headers.value(headerSsecAlgorithm) ?? '';
    ssecKeyMd5 = response.headers.value(headerSsecKeyMd5) ?? '';
    versionId = response.headers.value(headerVersionId) ?? '';
    websiteRedirectLocation =
        response.headers.value(headerWebsiteRedirectLocation) ?? '';
    objectType = response.headers.value(headerObjectType) ?? '';
    hashCrc64ecma = response.headers.value(headerHashCrc64ecma) ?? '';
    contentLength =
        int.parse(response.headers.value(headerContentLength) ?? '-1');
    cacheControl = response.headers.value(headerCacheControl) ?? '';
    contentDisposition =
        _urlDecode(response.headers.value(headerContentDisposition) ?? '');
    contentEncoding = response.headers.value(headerContentEncoding) ?? '';
    contentLanguage = response.headers.value(headerContentLanguage) ?? '';
    contentType = response.headers.value(headerContentType) ?? '';
    expires = _parseRfc1123(response.headers.value(headerExpires));
    var restore = response.headers.value(headerRestore)?.trim();
    if (restore != null) {
      if (restore == 'ongoing-request="true"') {
        restoreInfo = RestoreInfo();
        restoreInfo!.restoreStatus.ongoingRequest = true;
        restoreInfo!.restoreParam = RestoreParam();
        restoreInfo!.restoreParam!.requestDate =
            _parseRfc1123(response.headers.value(headerRestoreRequestDate));
        restoreInfo!.restoreParam!.expiryDays =
            int.parse(response.headers.value(headerRestoreExpiryDays) ?? '0');
        restoreInfo!.restoreParam!.tier =
            parseTierType(response.headers.value(headerRestoreTier) ?? '');
      } else {
        int idx = restore.indexOf('ongoing-request="false", expiry-date="');
        if (idx >= 0) {
          restoreInfo = RestoreInfo();
          var expireDate = restore.substring(idx);
          if (expireDate.isNotEmpty && expireDate.endsWith('"')) {
            expireDate = expireDate.substring(0, expireDate.length - 1);
          }
          restoreInfo!.restoreStatus.ongoingRequest = false;
          restoreInfo!.restoreStatus.expiryDate = _parseRfc1123(expireDate);
        }
      }
    }
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
    storageClass =
        parseStorageClassType(response.headers.value(headerStorageClass) ?? '');
    replicationStatus = parseReplicationStatusType(
        response.headers.value(headerReplicationStatus) ?? '');
    this.meta = meta;
    return Future.value();
  }
}

class RestoreInfo {
  RestoreStatus restoreStatus = RestoreStatus();
  RestoreParam? restoreParam;
}

class RestoreStatus {
  bool ongoingRequest = false;
  DateTime? expiryDate;
}

class RestoreParam {
  DateTime? requestDate;
  int expiryDays = 0;
  TierType? tier;
}

class ListObjectsInput with _BucketInput, _InputTranslator, _ListCommonQuery {
  String marker = '';
  int maxKeys = -1;
  bool fetchMeta = false;

  ListObjectsInput(
      [String bucket = '', String prefix = '', this.maxKeys = -1]) {
    this.bucket = bucket;
    this.prefix = prefix;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'ListObjects';
    req.method = HttpMethod.httpMethodGet;
    _setListCommonQuery(this, req.query);
    _mapInsert(req.query, queryMarker, marker);
    if (maxKeys >= 0) {
      _mapInsert(req.query, queryMaxKeys, maxKeys.toString());
    }

    if (fetchMeta) {
      _mapInsert(req.query, queryFetchMeta, fetchMeta.toString());
    }
    return req;
  }
}

class ListedObject {
  String key = '';
  DateTime? lastModified;
  String etag = '';
  int size = 0;
  Owner owner = Owner();
  StorageClassType? storageClass;
  String hashCrc64ecma = '';
  var meta = <String, String>{};
}

class ListedObjectVersion {
  String key = '';
  DateTime? lastModified;
  bool isLatest = false;
  String versionId = '';
  String etag = '';
  int size = 0;
  Owner owner = Owner();
  StorageClassType? storageClass;
  String hashCrc64ecma = '';
  var meta = <String, String>{};
}

class ListedDeleteMarker {
  String key = '';
  DateTime? lastModified;
  bool isLatest = false;
  String versionId = '';
  Owner owner = Owner();
}

class ListObjectsOutput with RequestInfo, _OutputParser {
  String name = '';
  String prefix = '';
  String marker = '';
  int maxKeys = -1;
  String delimiter = '';
  bool isTruncated = false;
  String encodingType = '';
  String nextMarker = '';
  var commonPrefixes = <ListedCommonPrefix>[];
  var contents = <ListedObject>[];

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));

    name = result['Name'] ?? '';
    prefix = result['Prefix'] ?? '';
    marker = result['Marker'] ?? '';
    maxKeys = result['MaxKeys'] ?? -1;
    delimiter = result['Delimiter'] ?? '';
    isTruncated = result['IsTruncated'] ?? false;
    encodingType = result['EncodingType'] ?? '';
    nextMarker = result['NextMarker'] ?? '';
    _parseContentsAndCommonPrefixes(result, contents, commonPrefixes);
  }
}

class ListObjectsType2Input
    with _BucketInput, _InputTranslator, _ListCommonQuery {
  String startAfter = '';
  String continuationToken = '';
  int maxKeys = -1;
  bool listOnlyOnce = false;
  bool fetchMeta = false;

  ListObjectsType2Input(
      [String bucket = '', String prefix = '', this.maxKeys = -1]) {
    this.bucket = bucket;
    this.prefix = prefix;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'ListObjectsType2';
    req.method = HttpMethod.httpMethodGet;
    _setListCommonQuery(this, req.query);
    _mapInsert(req.query, queryStartAfter, startAfter);
    _mapInsert(req.query, queryContinuationToken, continuationToken);
    if (maxKeys >= 0) {
      _mapInsert(req.query, queryMaxKeys, maxKeys.toString());
    }

    if (fetchMeta) {
      _mapInsert(req.query, queryFetchMeta, fetchMeta.toString());
    }
    req.query['list-type'] = '2';
    req.query[queryFetchOwner] = 'true';
    return req;
  }
}

class ListObjectsType2Output with RequestInfo, _OutputParser {
  String name = '';
  String prefix = '';
  String startAfter = '';
  String continuationToken = '';
  int maxKeys = -1;
  String delimiter = '';
  bool isTruncated = false;
  String encodingType = '';
  int keyCount = -1;
  String nextContinuationToken = '';
  var commonPrefixes = <ListedCommonPrefix>[];
  var contents = <ListedObject>[];

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));

    name = result['Name'] ?? '';
    prefix = result['Prefix'] ?? '';
    startAfter = result['StartAfter'] ?? '';
    continuationToken = result['ContinuationToken'] ?? '';
    maxKeys = result['MaxKeys'] ?? -1;
    delimiter = result['Delimiter'] ?? '';
    isTruncated = result['IsTruncated'] ?? false;
    encodingType = result['EncodingType'] ?? '';
    keyCount = result['KeyCount'] ?? -1;
    nextContinuationToken = result['NextContinuationToken'] ?? '';
    _parseContentsAndCommonPrefixes(result, contents, commonPrefixes);
  }
}

class ListObjectVersionsInput
    with _BucketInput, _InputTranslator, _ListCommonQuery {
  String keyMarker = '';
  String versionIdMarker = '';
  int maxKeys = -1;
  bool fetchMeta = false;

  ListObjectVersionsInput(
      [String bucket = '', String prefix = '', this.maxKeys = -1]) {
    this.bucket = bucket;
    this.prefix = prefix;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'ListObjectVersions';
    req.method = HttpMethod.httpMethodGet;
    _setListCommonQuery(this, req.query);
    _mapInsert(req.query, queryKeyMarker, keyMarker);
    _mapInsert(req.query, queryVersionIdMarker, versionIdMarker);
    if (maxKeys >= 0) {
      _mapInsert(req.query, queryMaxKeys, maxKeys.toString());
    }

    if (fetchMeta) {
      _mapInsert(req.query, queryFetchMeta, fetchMeta.toString());
    }
    req.query['versions'] = '';
    return req;
  }
}

class ListObjectVersionsOutput with RequestInfo, _OutputParser {
  String name = '';
  String prefix = '';
  String keyMarker = '';
  String versionIdMarker = '';
  int maxKeys = -1;
  String delimiter = '';
  bool isTruncated = false;
  String encodingType = '';
  String nextKeyMarker = '';
  String nextVersionIdMarker = '';
  var commonPrefixes = <ListedCommonPrefix>[];
  var versions = <ListedObjectVersion>[];
  var deleteMarkers = <ListedDeleteMarker>[];

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await req.readText(response));

    name = result['Name'] ?? '';
    prefix = result['Prefix'] ?? '';
    keyMarker = result['KeyMarker'] ?? '';
    versionIdMarker = result['VersionIdMarker'] ?? '';
    maxKeys = result['MaxKeys'] ?? -1;
    delimiter = result['Delimiter'] ?? '';
    isTruncated = result['IsTruncated'] ?? false;
    encodingType = result['EncodingType'] ?? '';
    nextKeyMarker = result['NextKeyMarker'] ?? '';
    nextVersionIdMarker = result['NextVersionIdMarker'] ?? '';

    List<dynamic> versions = result['Versions'] ?? [];
    ListedObjectVersion obj;
    for (var item in versions) {
      obj = ListedObjectVersion();
      obj.key = item['Key'] ?? '';
      obj.lastModified = _parseIso8601(item['LastModified']);
      obj.isLatest = item['IsLatest'] ?? false;
      obj.versionId = item['VersionId'] ?? '';
      obj.etag = item['ETag'] ?? '';
      obj.size = item['Size'] ?? -1;
      obj.owner.id = item['Owner']?['ID'] ?? '';
      obj.storageClass = parseStorageClassType(item['StorageClass'] ?? '');
      obj.hashCrc64ecma = item['HashCrc64ecma'] ?? '';
    final userMeta = item['UserMeta'] as List<dynamic>? ?? const [];
      for (var um in userMeta) {
        obj.meta[um['Key'] ?? ''] = um['Value'] ?? '';
      }
      this.versions.add(obj);
    }

    List<dynamic> deleteMarkers = result['DeleteMarkers'] ?? [];
    for (var item in deleteMarkers) {
      ListedDeleteMarker dm = ListedDeleteMarker();
      dm.key = item['Key'] ?? '';
      dm.lastModified = _parseIso8601(item['LastModified']);
      dm.isLatest = item['IsLatest'] ?? false;
      dm.versionId = item['VersionId'] ?? '';
      dm.owner.id = item['Owner']?['ID'] ?? '';
      this.deleteMarkers.add(dm);
    }

    List<dynamic> commonPrefixes = result['CommonPrefixes'] ?? [];
    for (var item in commonPrefixes) {
      ListedCommonPrefix pre = ListedCommonPrefix();
      pre.prefix = item['Prefix'] ?? '';
      this.commonPrefixes.add(pre);
    }
  }
}

class SetObjectMetaInput
    with _BucketAndKeyInput, _InputTranslator, _HttpBasicHeader {
  String versionId = '';
  var meta = <String, String>{};
  int objectExpires = -1;

  SetObjectMetaInput(
      [String bucket = '', String key = '', this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'SetObjectMeta';
    req.method = HttpMethod.httpMethodPost;
    _setHttpBasicHeader(this, req.header);
    _mapInsert(req.query, queryVersionId, versionId);
    _transAndSetMeta(meta, req.header);
    if (objectExpires >= 0) {
      req.header[headerObjectExpires] = objectExpires.toString();
    }
    req.query['metadata'] = '';
    return req;
  }
}

class SetObjectMetaOutput with RequestInfo, _OutputParser {
  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    return Future.value();
  }
}

class GetObjectInput
    with _BucketAndKeyInput, _InputTranslator, _IfConditionHeader, _SsecHeader {
  String versionId = '';
  String responseCacheControl = '';
  String responseContentDisposition = '';
  String responseContentEncoding = '';
  String responseContentLanguage = '';
  String responseContentType = '';
  DateTime? responseExpires;
  int rangeStart = -1;
  int rangeEnd = -1;
  String range = '';
  int trafficLimit = 0;
  String process = '';
  int docPage = 0;
  DocPreviewSrcType? srcType;
  DocPreviewDstType? dstType;
  String saveBucket = '';
  String saveObject = '';

  GetObjectInput([String bucket = '', String key = '', this.versionId = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'GetObject';
    req.method = HttpMethod.httpMethodGet;
    _setIfConditionHeader(this, req.header);
    _setSsecHeader(this, req.header);
    _mapInsert(req.query, queryVersionId, versionId);
    _mapInsert(req.query, queryResponseCacheControl, responseCacheControl);
    if (responseContentDisposition.isNotEmpty) {
      _mapInsert(req.query, queryResponseContentDisposition,
          _urlEncodeChinese(responseContentDisposition));
    }
    _mapInsert(
        req.query, queryResponseContentEncoding, responseContentEncoding);
    _mapInsert(
        req.query, queryResponseContentLanguage, responseContentLanguage);
    _mapInsert(req.query, queryResponseContentType, responseContentType);
    if (responseExpires != null) {
      _mapInsert(req.query, queryResponseExpires, _toRfc1123(responseExpires!));
    }
    if (range.isNotEmpty) {
      if (!range.startsWith('bytes=')) {
        throw TosClientException.withMessage('invalid range format');
      }
      req.header[headerRange] = range;
    } else if (rangeStart >= 0 && rangeEnd >= 0 && rangeStart <= rangeEnd) {
      req.header[headerRange] = 'bytes=$rangeStart-$rangeEnd';
    }

    if (trafficLimit > 0) {
      req.header[headerTrafficLimit] = trafficLimit.toString();
    }
    _mapInsert(req.query, queryProcess, process);
    _mapInsert(req.query, querySaveBucket, saveBucket);
    _mapInsert(req.query, querySaveObject, saveObject);
    if (docPage > 0) {
      req.query[queryDocPage] = docPage.toString();
    }
    if (srcType != null) {
      req.query[queryDocSrcType] = transDocPreviewSrcType(srcType!);
    }
    if (dstType != null) {
      req.query[queryDocDstType] = transDocPreviewDstType(dstType!);
    }
    return req;
  }
}

class GetObjectOutput extends HeadObjectOutput {
  String contentRange = '';
  Stream<List<int>>? content;

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    super._parse(req, response, meta);
    contentRange = response.headers.value(headerContentRange) ?? '';
    content = response;
    return Future.value();
  }
}

class AppendObjectInput
    with
        _BucketAndKeyInput,
        _InputTranslator,
        _HttpBasicHeaderV2,
        _AclHeader,
        _MiscHeader {
  int offset = 0;
  Stream<List<int>>? content;
  var meta = <String, String>{};
  int trafficLimit = 0;
  String ifMatch = '';
  int objectExpires = -1;

  AppendObjectInput(
      [String bucket = '', String key = '', this.offset = 0, this.content]) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    if (offset < 0) {
      throw TosClientException.withMessage('invalid offset for append object');
    }

    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'AppendObject';
    req.method = HttpMethod.httpMethodPost;
    _setHttpBasicHeaderV2(this, req.header);
    _setAclHeader(this, req.header);
    _transAndSetMeta(meta, req.header);
    _setMiscHeader(this, req.header);
    if (trafficLimit > 0) {
      req.header[headerTrafficLimit] = trafficLimit.toString();
    }
    _mapInsert(req.header, headerXIfMatch, ifMatch);
    if (objectExpires >= 0) {
      req.header[headerObjectExpires] = objectExpires.toString();
    }
    req.query['append'] = '';
    req.query[queryOffset] = offset.toString();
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

class AppendObjectOutput with RequestInfo, _OutputParser {
  int nextAppendOffset = 0;
  String hashCrc64ecma = '';

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    nextAppendOffset =
        int.parse(response.headers.value(headerNextAppendOffset) ?? '0');
    hashCrc64ecma = response.headers.value(headerHashCrc64ecma) ?? '';
    return Future.value();
  }
}

class PutObjectBasicInput
    with
        _BucketAndKeyInput,
        _InputTranslator,
        _HttpBasicHeaderV2,
        _AclHeader,
        _SseHeader,
        _SsecHeader,
        _MiscHeader,
        _CallbackHeader {
  String contentMd5 = '';
  String contentSha256 = '';
  var meta = <String, String>{};
  int trafficLimit = 0;
  String ifMatch = '';
  String matchETag = '';
  String ifNoneMatch = '';
  bool forbidOverwrite = false;
  String tagging = '';
  int objectExpires = -1;

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucketAndKey(bucket, key);
    req.operation = 'PutObjectBasic';
    req.method = HttpMethod.httpMethodPut;
    _setHttpBasicHeaderV2(this, req.header);
    _setAclHeader(this, req.header);
    _setSsecHeader(this, req.header);
    _setSsecHeader(this, req.header);
    _setMiscHeader(this, req.header);
    _setCallbackHeader(this, req.header);
    _transAndSetMeta(meta, req.header);
    _mapInsert(req.header, headerContentMd5, contentMd5);
    _mapInsert(req.header, headerContentSha256, contentSha256);

    if (trafficLimit > 0) {
      req.header[headerTrafficLimit] = trafficLimit.toString();
    }

    if (forbidOverwrite) {
      req.header[headerForbidOverwrite] = forbidOverwrite.toString();
    }
    _mapInsert(req.header, headerXIfMatch, ifMatch);
    _mapInsert(req.header, headerIfMatch, matchETag);
    _mapInsert(req.header, headerIfNoneMatch, ifNoneMatch);
    _mapInsert(req.header, headerTagging, tagging);
    if (objectExpires >= 0) {
      req.header[headerObjectExpires] = objectExpires.toString();
    }
    return req;
  }
}

class PutObjectInput extends PutObjectBasicInput {
  Stream<List<int>>? content;

  PutObjectInput([String bucket = '', String key = '', this.content]) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    var req = super._trans();
    req.operation = 'PutObject';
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

class PutObjectOutput with RequestInfo, _OutputParser {
  String etag = '';
  String versionId = '';
  String ssecAlgorithm = '';
  String ssecKeyMd5 = '';
  String serverSideEncryption = '';
  String serverSideEncryptionKeyId = '';
  String hashCrc64ecma = '';
  String callbackResult = '';

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    if (req.header.containsKey(headerCallback)) {
      var rawResult = await req.readText(response);
      if (response.statusCode == 203) {
        Map<String, dynamic> result = jsonDecode(rawResult);
        TosServerException newEx = TosServerException.withKey(
            result['Key'] ?? '', result['Code'] ?? '', result['EC'] ?? '');
        newEx.message = result['Message'] ?? '';
        newEx.hostId = result['HostId'] ?? '';
        newEx.resource = result['Resource'] ?? '';
        throw newEx;
      }
      callbackResult = rawResult;
    }

    etag = response.headers.value(headerETag) ?? '';
    versionId = response.headers.value(headerVersionId) ?? '';
    ssecAlgorithm = response.headers.value(headerSsecAlgorithm) ?? '';
    ssecKeyMd5 = response.headers.value(headerSsecKeyMd5) ?? '';
    serverSideEncryption =
        response.headers.value(headerServerSideEncryption) ?? '';
    serverSideEncryptionKeyId =
        response.headers.value(headerServerSideEncryptionKmsKeyId) ?? '';
    hashCrc64ecma = response.headers.value(headerHashCrc64ecma) ?? '';
  }
}

class PutObjectFromFileInput extends PutObjectBasicInput {
  String filePath;

  PutObjectFromFileInput(
      [String bucket = '', String key = '', this.filePath = '']) {
    this.bucket = bucket;
    this.key = key;
  }

  @override
  _HttpRequest _trans() {
    var req = super._trans();
    req.operation = 'PutObjectFromFile';
    if (filePath.isNotEmpty) {
      try {
        var file = File(filePath);
        if (contentLength < 0) {
          var fileSize = file.lengthSync();
          req.header[headerContentLength] = fileSize.toString();
          req.body = file.openRead();
        } else {
          req.body = file.openRead(0, contentLength);
        }
      } catch (ex) {
        throw TosClientException.withMessage('open file error', ex);
      }
    }
    return req;
  }
}
