import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:tos/common.dart';
import 'package:tos/enum.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

import 'bucket_test.dart';

void main() {
  if (Platform.environment['TAKETOS_RUN_UPSTREAM_TESTS'] != '1') return;
  test('objectCrud', () async {
    Map<String, String> envVars = Platform.environment;
    TosClient client = TosClientBuilder()
        .ak(envVars['TOS_ACCESS_KEY'] ?? '')
        .sk(envVars['TOS_SECRET_KEY'] ?? '')
        .region('cn-boe')
        .endpoint(envVars['TOS_ENDPOINT'] ?? '')
        .build();

    TosClient httpsClient = TosClientBuilder()
        .ak(envVars['TOS_ACCESS_KEY'] ?? '')
        .sk(envVars['TOS_SECRET_KEY'] ?? '')
        .region('cn-boe')
        .endpoint(envVars['TOS_HTTPS_ENDPOINT'] ?? '')
        .build();

    var bucket = genRandomString(10);
    try {
      CreateBucketInput cinput = CreateBucketInput(bucket);
      var coutput = await client.createBucket(cinput);
      expect(coutput.requestId.isNotEmpty, true);
      expect(coutput.statusCode, 200);
      await testPutObject(client, bucket);
      await testInvalidArgument(client, bucket);
      await testRange(client, bucket);
      await testSsec(httpsClient, bucket);
      await testResponseHeader(client, bucket);
      await testCas(client, bucket);
      await testAppendObject(client, bucket);
      await testCopyObject(client, bucket);
      await testGetObject(client, bucket);
      await testListObjects(client, bucket);
      await testPutObjectAcl(client, bucket);
      await testSetObjectMeta(client, bucket);
    } finally {
      await tearDownBucket(client, bucket);
    }
  });
}

Future<void> testResponseHeader(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var poutput = await client
      .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var ginput = GetObjectInput(bucket, key);
  ginput.ifMatch = poutput.etag;
  ginput.responseContentType = 'test-content-type';
  ginput.responseContentLanguage = 'test-content-language';
  ginput.responseContentDisposition = 'attachment; filename=中文.txt';
  ginput.responseExpires = DateTime.now();
  ginput.responseCacheControl = 'test-cache-control';
  ginput.responseContentEncoding = 'test-content-encoding';
  var goutput = await client.getObject(ginput);
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(poutput.etag, goutput.etag);
  expect(goutput.contentType, ginput.responseContentType);
  expect(goutput.contentLanguage, ginput.responseContentLanguage);
  expect(goutput.contentDisposition, ginput.responseContentDisposition);
  expect(goutput.contentEncoding, ginput.responseContentEncoding);
  expect(goutput.cacheControl, ginput.responseCacheControl);
  expect(HttpDate.format(goutput.expires!),
      HttpDate.format(ginput.responseExpires!));
  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello world', result);
}

Future<void> testCas(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var poutput = await client
      .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var ginput = GetObjectInput(bucket, key);
  ginput.ifMatch = poutput.etag;
  ginput.ifNoneMatch = '123';
  ginput.ifModifiedSince = DateTime.now().subtract(Duration(seconds: 3600));
  ginput.ifUnmodifiedSince = DateTime.now().add(Duration(seconds: 3600));
  var goutput = await client.getObject(ginput);
  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello world', result);

  try {
    var ginput = GetObjectInput(bucket, key);
    ginput.ifMatch = '123';
    goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'PreconditionFailed');
    expect(e.statusCode, 412);
  }

  try {
    var ginput = GetObjectInput(bucket, key);
    ginput.ifNoneMatch = poutput.etag;
    goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.statusCode, 304);
  }

  try {
    var ginput = GetObjectInput(bucket, key);
    ginput.ifUnmodifiedSince = DateTime.now().subtract(Duration(seconds: 100));
    goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'PreconditionFailed');
    expect(e.statusCode, 412);
  }

  try {
    var ginput = GetObjectInput(bucket, key);
    ginput.ifModifiedSince = DateTime.now().add(Duration(seconds: 100));
    goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.statusCode, 304);
  }
}

Future<void> testAppendObject(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var expires = DateTime.now().add(Duration(seconds: 100));
  var ainput = AppendObjectInput(bucket, key, 0, stringToStream('hello world'));
  ainput.contentLength = 'hello world'.length;
  ainput.expires = expires;
  ainput.meta = {'key1': 'value1', '中文键': '中文值'};
  ainput.acl = AclType.aclPublicRead;
  ainput.storageClass = StorageClassType.storageClassStandard;
  ainput.contentDisposition = 'attachment; filename=中文.txt';
  ainput.contentEncoding = 'test-encoding';
  ainput.contentLanguage = 'test-language';
  ainput.cacheControl = 'test-cache-control';
  ainput.contentType = 'text/plain';
  ainput.websiteRedirectLocation = 'http://test-website-redirection-location';
  var aoutput = await client.appendObject(ainput);
  expect(aoutput.requestId.isNotEmpty, true);
  expect(aoutput.statusCode, 200);
  expect(aoutput.nextAppendOffset, 'hello world'.length);

  ainput = AppendObjectInput(
      bucket, key, aoutput.nextAppendOffset, stringToStream('hello world'));
  ainput.contentLength = 'hello world'.length;
  aoutput = await client.appendObject(ainput);
  expect(aoutput.requestId.isNotEmpty, true);
  expect(aoutput.statusCode, 200);
  expect(aoutput.nextAppendOffset, 'hello world'.length * 2);
  ainput = AppendObjectInput(
      bucket, key, aoutput.nextAppendOffset, stringToStream('hello world'));
  ainput.contentLength = 'hello world'.length;
  aoutput = await client.appendObject(ainput);
  expect(aoutput.requestId.isNotEmpty, true);
  expect(aoutput.statusCode, 200);
  expect(aoutput.nextAppendOffset, 'hello world'.length * 3);

  GetObjectOutput goutput = await client.getObject(GetObjectInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.storageClass, StorageClassType.storageClassStandard);
  expect(goutput.contentDisposition, 'attachment; filename=中文.txt');
  expect(goutput.contentLength, 'hello world'.length * 3);
  expect(goutput.contentType, 'text/plain');
  expect(goutput.contentLanguage, 'test-language');
  expect(goutput.contentEncoding, 'test-encoding');
  expect(goutput.cacheControl, 'test-cache-control');
  expect(HttpDate.format(goutput.expires!), HttpDate.format(expires));
  expect(goutput.websiteRedirectLocation,
      'http://test-website-redirection-location');
  expect(goutput.meta.length, 2);
  expect(goutput.meta['key1'], 'value1');
  expect(goutput.meta['中文键'], '中文值');
  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello worldhello worldhello world', result);

  GetObjectAclOutput aclOutput =
      await client.getObjectAcl(GetObjectAclInput(bucket, key));
  expect(aclOutput.requestId.isNotEmpty, true);
  expect(aclOutput.statusCode, 200);
  expect(aclOutput.bucketOwnerEntrusted, false);
  expect(aclOutput.isDefault, false);
  expect(aclOutput.grants.length, 1);
  expect(aclOutput.grants[0].grantee.type, GranteeType.granteeGroup);
  expect(aclOutput.grants[0].grantee.canned, CannedType.cannedAllUsers);
  expect(aclOutput.grants[0].permission == PermissionType.permissionRead, true);
}

Future<void> testCopyObject(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var pinput = PutObjectInput(bucket, key, stringToStream('hello world'));
  pinput.meta = {
    'aaa': 'bbb',
    '中文键': '中文值',
  };
  var poutput = await client.putObject(pinput);
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var key2 = genRandomString(10);
  var coutput =
      await client.copyObject(CopyObjectInput(bucket, key2, bucket, key));
  expect(coutput.requestId.isNotEmpty, true);
  expect(coutput.statusCode, 200);
  expect(coutput.etag.isNotEmpty, true);

  var ginput = GetObjectInput(bucket, key2);
  ginput.ifMatch = poutput.etag;
  var goutput = await client.getObject(ginput);
  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello world', result);
  expect(goutput.meta.length, 2);
  expect(goutput.meta['aaa'], 'bbb');
  expect(goutput.meta['中文键'], '中文值');

  var bucket2 = genRandomString(10);
  CreateBucketInput cinput = CreateBucketInput(bucket2);
  var coutput2 = await client.createBucket(cinput);
  expect(coutput2.requestId.isNotEmpty, true);
  expect(coutput2.statusCode, 200);

  try {
    var cinput = CopyObjectInput(bucket2, key2, bucket, key);
    var expires = DateTime.now().add(Duration(seconds: 100));
    cinput.expires = expires;
    cinput.metadataDirective = MetadataDirectiveType.metadataDirectiveReplace;
    cinput.meta = {'key1': 'value1', '中文键': '中文值'};
    cinput.acl = AclType.aclPublicRead;
    cinput.storageClass = StorageClassType.storageClassIa;
    cinput.contentDisposition = 'attachment; filename=中文.txt';
    cinput.contentEncoding = 'test-encoding';
    cinput.contentLanguage = 'test-language';
    cinput.cacheControl = 'test-cache-control';
    cinput.contentType = 'text/plain';
    cinput.websiteRedirectLocation = 'http://test-website-redirection-location';
    cinput.forbidOverwrite = true;
    cinput.taggingDirective = TaggingDirectiveType.taggingDirectiveReplace;
    cinput.tagging = 'tag1=value1';
    var coutput = await client.copyObject(cinput);
    expect(coutput.requestId.isNotEmpty, true);
    expect(coutput.statusCode, 200);
    expect(coutput.etag.isNotEmpty, true);

    GetObjectOutput goutput =
        await client.getObject(GetObjectInput(bucket2, key2));
    expect(goutput.requestId.isNotEmpty, true);
    expect(goutput.statusCode, 200);
    expect(goutput.storageClass, StorageClassType.storageClassIa);
    expect(goutput.contentDisposition, 'attachment; filename=中文.txt');
    expect(goutput.contentType, 'text/plain');
    expect(goutput.contentLanguage, 'test-language');
    expect(goutput.contentEncoding, 'test-encoding');
    expect(goutput.cacheControl, 'test-cache-control');
    expect(HttpDate.format(goutput.expires!), HttpDate.format(expires));
    expect(goutput.websiteRedirectLocation,
        'http://test-website-redirection-location');
    expect(goutput.meta.length, 2);
    expect(goutput.meta['key1'], 'value1');
    expect(goutput.meta['中文键'], '中文值');
    var result = await goutput.content!.transform(utf8.decoder).join();
    expect('hello world', result);

    GetObjectAclOutput aclOutput =
        await client.getObjectAcl(GetObjectAclInput(bucket2, key2));
    expect(aclOutput.requestId.isNotEmpty, true);
    expect(aclOutput.statusCode, 200);
    expect(aclOutput.bucketOwnerEntrusted, false);
    expect(aclOutput.isDefault, false);
    expect(aclOutput.grants.length, 1);
    expect(aclOutput.grants[0].grantee.type, GranteeType.granteeGroup);
    expect(aclOutput.grants[0].grantee.canned, CannedType.cannedAllUsers);
    expect(
        aclOutput.grants[0].permission == PermissionType.permissionRead, true);
  } finally {
    await tearDownBucket(client, bucket2);
  }
}

Future<void> testGetObject(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var doutput = await client.deleteObject(DeleteObjectInput(bucket, key));
  expect(doutput.requestId.isNotEmpty, true);
  expect(doutput.statusCode, 204);

  try {
    var goutput = await client.getObject(GetObjectInput(bucket, key));
    expect(false, true);
  } on TosServerException catch (e) {
    expect(e.statusCode, 404);
    expect(e.code, 'NoSuchKey');
  }

  var pinput = PutObjectInput(bucket, key);
  pinput.meta = {
    'aaa': 'bbb',
    '中文键': '中文值',
  };
  pinput.content = File('${Directory.current.path}/test/1.jpg').openRead();
  var poutput = await client.putObject(pinput);
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var ginput = GetObjectInput(bucket, key);
  ginput.process = 'image/info';
  var goutput = await client.getObject(ginput);
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);

  var result =
      jsonDecode(await goutput.content?.transform(utf8.decoder).join() ?? '{}');
  expect(result.containsKey('FileSize'), true);
  expect(result.containsKey('Format'), true);
  expect(result.containsKey('ImageHeight'), true);
  expect(result.containsKey('ImageWidth'), true);
}

Future<void> testListObjects(TosClient client, String bucket) async {
  await tearDownBucket(client, bucket, false);

  var loutput = await client.listObjectsType2(ListObjectsType2Input(bucket));
  expect(loutput.requestId.isNotEmpty, true);
  expect(loutput.statusCode, 200);
  expect(loutput.isTruncated, false);
  expect(loutput.contents.length, 0);

  var prefix = '${genRandomString(5)}/';
  var keysMap = {};
  for (var i = 0; i < 100; i++) {
    keysMap[genRandomString(10)] = true;
  }

  print(keysMap.length);

  var keysArray = <String>[];
  var keys = <String>[];
  for (var key in keysMap.keys) {
    keysArray.add(key);
    keys.add('$prefix$key');
  }

  keys.sort();

  for (var key in keys) {
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  var keysFromServer = <String>[];
  var linput = ListObjectsType2Input(bucket, '', 10);
  while (true) {
    var loutput = await client.listObjectsType2(linput);

    for (var content in loutput.contents) {
      keysFromServer.add(content.key);
      expect(content.hashCrc64ecma.isNotEmpty, true);
    }

    if (!loutput.isTruncated) {
      break;
    }
    linput.continuationToken = loutput.nextContinuationToken;
  }

  expect(keys.length, keysFromServer.length);
  keysFromServer.sort();
  expect(keys, keysFromServer);

  var dinput = DeleteMultiObjectsInput(bucket);
  for (var i = 0; i < 50; i++) {
    dinput.addObject(ObjectTobeDeleted(keys[i]));
  }
  var doutput = await client.deleteMultiObjects(dinput);
  expect(doutput.requestId.isNotEmpty, true);
  expect(doutput.statusCode, 200);

  keysFromServer = <String>[];
  var linput2 = ListObjectVersionsInput(bucket, '', 10);
  linput2.fetchMeta = true;
  while (true) {
    var loutput2 = await client.listObjectVersions(linput2);

    for (var content in loutput2.versions) {
      keysFromServer.add(content.key);
      expect(content.hashCrc64ecma.isNotEmpty, true);
      expect(content.owner.id.isNotEmpty, true);
    }

    if (!loutput2.isTruncated) {
      break;
    }
    linput2.keyMarker = loutput2.nextKeyMarker;
    linput2.versionIdMarker = loutput2.nextVersionIdMarker;
  }

  keys = keys.sublist(50);
  keysFromServer.sort();
  expect(keys, keysFromServer);

  await tearDownBucket(client, bucket, false);

  var prefix2 = genRandomString(5);
  keys = <String>[];
  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/abc/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/abc/123/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/bcd/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/bcd/456/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/cde/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/cde/789/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);
  }

  keysFromServer = <String>[];
  var commonPrefixes = <String>[];
  commonPrefixes.add('$prefix2/');
  while (commonPrefixes.isNotEmpty) {
    var prefix = commonPrefixes.removeAt(0);
    await listByPrefix(client, bucket, prefix, commonPrefixes, keysFromServer);
  }

  keys.sort();
  keysFromServer.sort();
  expect(keysFromServer, keys);
}

Future<void> listByPrefix(TosClient client, String bucket, prefix,
    List<String> commonPrefixes, keysFromServer) async {
  var input = ListObjectsInput(bucket);
  input.maxKeys = 1000;
  input.prefix = prefix;
  input.delimiter = '/';
  input.fetchMeta = true;
  while (true) {
    var output = await client.listObjects(input);
    for (var content in output.contents) {
      keysFromServer.add(content.key);
      expect(content.hashCrc64ecma.isNotEmpty, true);
      expect(content.owner.id.isNotEmpty, true);
    }

    for (var commonPrefix in output.commonPrefixes) {
      commonPrefixes.add(commonPrefix.prefix);
    }
    if (!output.isTruncated) {
      break;
    }
    input.marker = output.nextMarker;
  }
}

Future<void> testPutObjectAcl(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var pinput = PutObjectInput(bucket, key, stringToStream('hello world'));
  pinput.meta = {
    'aaa': 'bbb',
    '中文键': '中文值',
  };
  pinput.acl = AclType.aclPublicRead;
  var poutput = await client.putObject(pinput);
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var goutput = await client.getObjectAcl(GetObjectAclInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.owner.id.isNotEmpty, true);
  expect(goutput.bucketOwnerEntrusted, false);
  expect(goutput.isDefault, false);
  expect(goutput.grants.length, 1);
  expect(goutput.grants[0].permission, PermissionType.permissionRead);
  expect(goutput.grants[0].grantee.type, GranteeType.granteeGroup);
  expect(goutput.grants[0].grantee.canned, CannedType.cannedAllUsers);

  var pinput2 = PutObjectAclInput(bucket, key);
  pinput2.acl = AclType.aclBucketOwnerFullControl;
  var poutput2 = await client.putObjectAcl(pinput2);
  expect(poutput2.requestId.isNotEmpty, true);
  expect(poutput2.statusCode, 200);

  goutput = await client.getObjectAcl(GetObjectAclInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.owner.id.isNotEmpty, true);
  expect(goutput.bucketOwnerEntrusted, false);
  expect(goutput.isDefault, false);
  expect(goutput.grants.length, 1);
  expect(goutput.grants[0].permission, PermissionType.permissionFullControl);
  expect(goutput.grants[0].grantee.type, GranteeType.granteeUser);
  expect(goutput.grants[0].grantee.id, goutput.owner.id);

  pinput2 = PutObjectAclInput(bucket, key);
  pinput2.owner.id = goutput.owner.id;
  pinput2.addGrant(Grant(Grantee(goutput.owner.id, GranteeType.granteeUser),
      PermissionType.permissionWrite));
  poutput2 = await client.putObjectAcl(pinput2);
  expect(poutput2.requestId.isNotEmpty, true);
  expect(poutput2.statusCode, 200);

  goutput = await client.getObjectAcl(GetObjectAclInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.owner.id.isNotEmpty, true);
  expect(goutput.bucketOwnerEntrusted, false);
  expect(goutput.isDefault, false);
  expect(goutput.grants.length, 1);
  expect(goutput.grants[0].permission, PermissionType.permissionWrite);
  expect(goutput.grants[0].grantee.type, GranteeType.granteeUser);
  expect(goutput.grants[0].grantee.id, goutput.owner.id);
}

Future<void> testSetObjectMeta(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var pinput = PutObjectInput(bucket, key, stringToStream('hello world'));
  pinput.meta = {
    'aaa': 'bbb',
    '中文键': '中文值',
  };
  pinput.acl = AclType.aclPublicRead;
  var poutput = await client.putObject(pinput);
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var sinput = SetObjectMetaInput(bucket, key);
  sinput.contentDisposition = 'attachment; filename="中文.txt"';
  sinput.contentType = 'test-content-type';
  var expires = DateTime.now().add(Duration(seconds: 100));
  sinput.expires = expires;
  sinput.meta = {'key1': 'value1', '中文键': '中文值'};
  sinput.contentEncoding = 'test-encoding';
  sinput.contentLanguage = 'test-language';
  sinput.cacheControl = 'test-cache-control';
  var soutput = await client.setObjectMeta(sinput);
  expect(soutput.requestId.isNotEmpty, true);
  expect(soutput.statusCode, 200);

  GetObjectOutput goutput = await client.getObject(GetObjectInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.storageClass, StorageClassType.storageClassStandard);
  expect(goutput.contentDisposition, 'attachment; filename="中文.txt"');
  expect(goutput.contentType, 'test-content-type');
  expect(goutput.contentLanguage, 'test-language');
  expect(goutput.contentEncoding, 'test-encoding');
  expect(goutput.cacheControl, 'test-cache-control');
  expect(HttpDate.format(goutput.expires!), HttpDate.format(expires));
  expect(goutput.meta.length, 2);
  expect(goutput.meta['key1'], 'value1');
  expect(goutput.meta['中文键'], '中文值');
  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello world', result);
}

Future<void> testSsec(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var pinput = PutObjectInput(bucket, key, stringToStream('hello world'));
  var ssecKey = '01234567890123456789012345678901';
  pinput.ssecKey = Base64Encoder().convert(utf8.encode(ssecKey));
  pinput.ssecAlgorithm = 'AES256';
  pinput.ssecKeyMd5 =
      Base64Encoder().convert(md5.convert(utf8.encode(ssecKey)).bytes);
  var poutput = await client.putObject(pinput);
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var ginput = GetObjectInput(bucket, key);
  ginput.ifMatch = poutput.etag;
  ginput.ssecAlgorithm = pinput.ssecAlgorithm;
  ginput.ssecKeyMd5 = pinput.ssecKeyMd5;
  ginput.ssecKey = pinput.ssecKey;
  var goutput = await client.getObject(ginput);
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(poutput.etag, goutput.etag);

  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello world', result);

  try {
    var ginput = GetObjectInput(bucket, key);
    var goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'InvalidRequest');
    expect(e.statusCode, 400);
  }
}

Future<void> testRange(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var poutput = await client
      .putObject(PutObjectInput(bucket, key, stringToStream('hello world')));
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  var ginput = GetObjectInput(bucket, key);
  ginput.ifMatch = poutput.etag;
  ginput.rangeStart = 0;
  ginput.rangeEnd = 0;
  var goutput = await client.getObject(ginput);
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 206);
  expect(poutput.etag, goutput.etag);

  var result = await goutput.content!.transform(utf8.decoder).join();
  expect('h', result);

  ginput.range = 'bytes=3-4';
  goutput = await client.getObject(ginput);
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 206);
  expect(poutput.etag, goutput.etag);

  result = await goutput.content!.transform(utf8.decoder).join();
  expect('hello world'.substring(3, 3 + (4 - 3) + 1), result);
}

Future<void> testInvalidArgument(TosClient client, String bucket) async {
  var nonExistsBucket = genRandomString(10);
  do {
    try {
      await client.headBucket(HeadBucketInput(nonExistsBucket));
    } on TosServerException catch (e) {
      if (e.statusCode == 404) {
        break;
      }
    }
    nonExistsBucket = genRandomString(10);
  } while (true);

  // 验证各种错误的对象名参数
  try {
    var poutput = await client.putObject(PutObjectInput(bucket, ''));
    expect(true, false);
  } on TosClientException catch (e) {
    expect(e.requestUrl.isEmpty, true);
  }

  try {
    var pinput = PutObjectInput(
        bucket, genRandomString(10), stringToStream('hello world'));
    pinput.contentMd5 = Base64Encoder().convert(utf8.encode('hello world'));
    var poutput = await client.putObject(pinput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'InvalidDigest');
    expect(e.statusCode, 400);
  }

  try {
    var pinput = PutObjectInput(
        nonExistsBucket, genRandomString(10), stringToStream('hello world'));
    var poutput = await client.putObject(pinput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'NoSuchBucket');
    expect(e.statusCode, 404);
  }

  try {
    var ginput = GetObjectInput(bucket, genRandomString(10));
    var goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'NoSuchKey');
    expect(e.statusCode, 404);
  }

  try {
    var ginput = GetObjectInput(bucket, genRandomString(10));
    ginput.versionId = '123';
    var goutput = await client.getObject(ginput);
    expect(true, false);
  } on TosServerException catch (e) {
    expect(e.requestUrl.isNotEmpty, true);
    expect(e.code, 'InvalidArgument');
    expect(e.statusCode, 400);
  }
}

Future<void> testPutObject(TosClient client, String bucket) async {
  var data = 'hello world';
  var keys = [
    '  ',
    'a',
    '仅包含中文',
    'にほんご',
    'Ελληνικά',
    '（!-_.*()/&\$@=;:+ ,?\\{^}%`]>[~<#|\'"）',
    '//'
  ];

  // 上传各种有效字符的对象
  for (var key in keys) {
    PutObjectInput pinput = PutObjectInput(
      bucket,
      key,
      stringToStream(data),
    );
    PutObjectOutput poutput = await client.putObject(pinput);
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
    expect(poutput.etag.isNotEmpty, true);

    GetObjectOutput goutput =
        await client.getObject(GetObjectInput(bucket, key));
    expect(goutput.requestId.isNotEmpty, true);
    expect(goutput.statusCode, 200);

    var result = await goutput.content!.transform(utf8.decoder).join();
    expect(data, result);
  }

  String key = genRandomString(20);
  // 所有参数上传对象
  PutObjectInput pinput = PutObjectInput(
    bucket,
    key,
    stringToStream(data),
  );

  pinput.storageClass = StorageClassType.storageClassIa;
  pinput.acl = AclType.aclPublicReadWrite;
  pinput.contentDisposition = 'attachment; filename=中文.txt';
  pinput.tagging = 'tag1=value1&tag2=value2';
  pinput.forbidOverwrite = true;
  pinput.contentLength = 3;
  pinput.contentType = 'text/plain';
  pinput.meta = {
    'aaa': 'bbb',
    '中文键': '中文值',
  };
  pinput.contentLanguage = 'test-language';
  pinput.contentEncoding = 'test-encoding';
  pinput.cacheControl = 'test-cache-control';
  pinput.websiteRedirectLocation = 'http://test-website-redirection-location';
  pinput.expires = DateTime.now().add(Duration(seconds: 3600));
  pinput.contentMd5 = Base64Encoder()
      .convert(md5.convert(utf8.encode(data.substring(0, 3))).bytes);

  PutObjectOutput poutput = await client.putObject(pinput);
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  GetObjectOutput goutput = await client.getObject(GetObjectInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.storageClass, StorageClassType.storageClassIa);
  expect(goutput.contentDisposition, 'attachment; filename=中文.txt');
  expect(goutput.contentLength, 3);
  expect(goutput.contentType, 'text/plain');
  expect(goutput.contentLanguage, 'test-language');
  expect(goutput.contentEncoding, 'test-encoding');
  expect(goutput.cacheControl, 'test-cache-control');
  expect(HttpDate.format(goutput.expires!), HttpDate.format(pinput.expires!));
  expect(goutput.websiteRedirectLocation,
      'http://test-website-redirection-location');
  expect(goutput.meta.length, 2);
  expect(goutput.meta['aaa'], 'bbb');
  expect(goutput.meta['中文键'], '中文值');
  var result = await goutput.content!.transform(utf8.decoder).join();
  expect(data.substring(0, 3), result);

  GetObjectAclOutput aclOutput =
      await client.getObjectAcl(GetObjectAclInput(bucket, key));
  expect(aclOutput.requestId.isNotEmpty, true);
  expect(aclOutput.statusCode, 200);
  expect(aclOutput.bucketOwnerEntrusted, false);
  expect(aclOutput.grants.length, 2);
  expect(aclOutput.grants[0].grantee.type, GranteeType.granteeGroup);
  expect(aclOutput.grants[0].grantee.canned, CannedType.cannedAllUsers);
  expect(
      aclOutput.grants[0].permission == PermissionType.permissionRead ||
          aclOutput.grants[0].permission == PermissionType.permissionWrite,
      true);
  expect(aclOutput.grants[1].grantee.type, GranteeType.granteeGroup);
  expect(aclOutput.grants[1].grantee.canned, CannedType.cannedAllUsers);
  expect(
      aclOutput.grants[1].permission == PermissionType.permissionRead ||
          aclOutput.grants[1].permission == PermissionType.permissionWrite,
      true);

  // 测试流式上传
  String key2 = genRandomString(10);
  goutput = await client.getObject(GetObjectInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  poutput =
      await client.putObject(PutObjectInput(bucket, key2, goutput.content));
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  goutput = await client.getObject(GetObjectInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);

  result = await goutput.content!.transform(utf8.decoder).join();
  expect(data.substring(0, 3), result);

  // 上传大小为 0 的对象
  poutput = await client.putObject(PutObjectInput(bucket, key2, null));
  expect(poutput.requestId.isNotEmpty, true);
  expect(poutput.statusCode, 200);
  expect(poutput.etag.isNotEmpty, true);

  goutput = await client.getObject(GetObjectInput(bucket, key2));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  expect(goutput.contentLength, 0);

  // 测试自动设置 MIME 类型
  var keys2 = [
    'test',
    'test.TXT',
    'test.xml',
    'test.jpg',
    'test.HTML',
    'test.json',
    'test.mp4'
  ];
  var keysCts = [
    'binary/octet-stream',
    'text/plain',
    'application/xml',
    'image/jpeg',
    'text/html',
    'application/json',
    'video/mp4'
  ];
  var cts = ['text/plain', ''];
  var sourceMd5 = Base64Encoder().convert((await md5
          .bind(File('${Directory.current.path}/test/1.jpg').openRead())
          .single)
      .bytes);
  print(sourceMd5);
  for (var ct in cts) {
    var futures = <Future<PutObjectOutput>>[];
    for (var k in keys2) {
      var input = PutObjectFromFileInput(
          bucket, k, '${Directory.current.path}/test/1.jpg');
      input.contentType = ct;
      Future<PutObjectOutput> f = client.putObjectFromFile(input);
      futures.add(f);
    }

    await Future.wait(futures);

    var fileSize = File('${Directory.current.path}/test/1.jpg').statSync().size;
    for (var i = 0; i < keys2.length; i++) {
      goutput = await client.getObject(GetObjectInput(bucket, keys2[i]));
      expect(goutput.requestId.isNotEmpty, true);
      expect(goutput.statusCode, 200);
      expect(goutput.contentLength, fileSize);
      var targetMd5 = Base64Encoder()
          .convert((await md5.bind(goutput.content!).single).bytes);
      expect(targetMd5, sourceMd5);
      if (ct.isEmpty) {
        expect(goutput.contentType, keysCts[i]);
      } else {
        expect(goutput.contentType, ct);
      }
    }
  }
}

Stream<List<int>> stringToStream(String input) async* {
  if (input.isEmpty) {
    yield <int>[];
  } else {
    yield utf8.encode(input);
  }
}
