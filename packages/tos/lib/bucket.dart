part of 'tos.dart';

mixin _BucketApi {
  Future<CreateBucketOutput> createBucket(CreateBucketInput input);

  Future<DeleteBucketOutput> deleteBucket(DeleteBucketInput input);

  Future<HeadBucketOutput> headBucket(HeadBucketInput input);

  Future<ListBucketsOutput> listBuckets(ListBucketsInput input);
}

class CreateBucketInput with _BucketInput, _InputTranslator, _AclHeaderV2 {
  StorageClassType? storageClass;
  AzRedundancyType? azRedundancy;
  String projectName = '';

  CreateBucketInput(
      [String bucket = '',
      this.azRedundancy,
      this.storageClass,
      this.projectName = '']) {
    this.bucket = bucket;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'CreateBucket';
    req.method = HttpMethod.httpMethodPut;
    _setAclHeaderV2(this, req.header);

    if (storageClass != null) {
      req.header[headerStorageClass] = transStorageClassType(storageClass!);
    }

    if (azRedundancy != null) {
      req.header[headerAzRedundancy] = transAzRedundancyType(azRedundancy!);
    }

    if (projectName.isNotEmpty) {
      req.header[headerProjectName] = projectName;
    }
    return req;
  }
}

class CreateBucketOutput with RequestInfo, _OutputParser {
  String location = '';

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    location = response.headers.value(headerLocation) ?? '';
    return Future.value();
  }
}

class DeleteBucketInput with _BucketInput, _InputTranslator {
  DeleteBucketInput([String bucket = '']) {
    this.bucket = bucket;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'DeleteBucket';
    req.method = HttpMethod.httpMethodDelete;
    return req;
  }
}

class DeleteBucketOutput with RequestInfo, _OutputParser {
  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    return Future.value();
  }
}

class HeadBucketInput with _BucketInput, _InputTranslator {
  HeadBucketInput([String bucket = '']) {
    this.bucket = bucket;
  }

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest.withBucket(bucket);
    req.operation = 'HeadBucket';
    req.method = HttpMethod.httpMethodHead;
    return req;
  }
}

class HeadBucketOutput with RequestInfo, _OutputParser {
  String region = '';

  StorageClassType? storageClass;

  AzRedundancyType? azRedundancy;

  String projectName = '';

  @override
  Future<void> _parse(
      _HttpRequest req, HttpClientResponse response, Map<String, String> meta) {
    region = response.headers.value(headerBucketRegion) ?? '';
    projectName = response.headers.value(headerProjectName) ?? '';
    storageClass =
        parseStorageClassType(response.headers.value(headerStorageClass) ?? '');
    azRedundancy =
        parseAzRedundancyType(response.headers.value(headerAzRedundancy) ?? '');
    return Future.value();
  }
}

class ListBucketsInput with _InputTranslator {
  String projectName = '';

  ListBucketsInput([this.projectName = '']);

  @override
  _HttpRequest _trans() {
    _HttpRequest req = _HttpRequest();
    req.operation = 'ListBuckets';
    req.method = HttpMethod.httpMethodGet;
    if (projectName.isNotEmpty) {
      req.header[headerProjectName] = projectName;
    }
    return req;
  }
}

class ListBucketsOutput with RequestInfo, _OutputParser {
  List<ListedBucket> buckets = [];
  Owner owner = Owner();

  @override
  Future<void> _parse(_HttpRequest req, HttpClientResponse response,
      Map<String, String> meta) async {
    Map<String, dynamic> result =
        jsonDecode(await response.transform(utf8.decoder).join());

    owner.id = result['Owner']?['ID'] ?? '';
    List<dynamic> buckets = result['Buckets'] ?? [];
    ListedBucket bkt;
      for (var item in buckets) {
        bkt = ListedBucket();
        bkt.name = item['Name'] ?? '';
        bkt.creationDate = item['CreationDate'] ?? '';
        bkt.location = item['Location'] ?? '';
        bkt.extranetEndpoint = item['ExtranetEndpoint'] ?? '';
        bkt.intranetEndpoint = item['IntranetEndpoint'] ?? '';
        bkt.projectName = item['ProjectName'] ?? '';
        this.buckets.add(bkt);
      }
  }
}

class ListedBucket {
  String creationDate = '';
  String name = '';
  String location = '';
  String extranetEndpoint = '';
  String intranetEndpoint = '';
  String projectName = '';
}