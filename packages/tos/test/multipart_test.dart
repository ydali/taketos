import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/expect.dart';
import 'package:test/scaffolding.dart';
import 'package:tos/tos.dart';

import 'bucket_test.dart';

void main() {
  if (Platform.environment['TAKETOS_RUN_UPSTREAM_TESTS'] != '1') return;
  test('multipartUpload', () async {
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

      await testMultipartList(client, bucket);
      await testMultipartUpload(client, bucket);
    } finally {
      await tearDownBucket(client, bucket);
    }
  });
}

Future<void> testMultipartUpload(TosClient client, String bucket) async {
  var key = genRandomString(10);
  var coutput = await client
      .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
  expect(coutput.requestId.isNotEmpty, true);
  expect(coutput.statusCode, 200);
  expect(coutput.uploadId.isNotEmpty, true);
  var uploadId = coutput.uploadId;

  var bigFilePath = File('${Directory.current.path}/test/bigfile.txt');
  var data = [];
  if (!bigFilePath.existsSync()) {
    var writer = bigFilePath.openWrite(mode: FileMode.writeOnly);
    try {
      for (var i = 0; i < 500000; i++) {
        var line = genRandomString(20);
        writer.write(line);
        data.add(line);
      }
    } finally {
      await writer.flush();
      await writer.close();
    }
  }

  var fileSize = bigFilePath.lengthSync();
  var sourceMd5 = Base64Encoder()
      .convert((await md5.bind(bigFilePath.openRead()).single).bytes);
  print(sourceMd5);

  var partSize = 5 * 1024 * 1024;
  var offset = 0;
  var etags = <String>[];
  var remaining = fileSize;
  var partNumber = 1;
  while (remaining > 0) {
    var uinput = UploadPartInput(bucket, key, uploadId, partNumber);
    if (remaining >= partSize) {
      uinput.content = bigFilePath.openRead(offset, offset + partSize);
      offset += partSize;
      remaining -= partSize;
    } else {
      uinput.content = bigFilePath.openRead(offset, fileSize);
      remaining = 0;
    }
    var uoutput = await client.uploadPart(uinput);
    expect(uoutput.requestId.isNotEmpty, true);
    expect(uoutput.statusCode, 200);
    print('part number $partNumber done');
    etags.add(uoutput.etag);
    partNumber++;
  }

  var loutput = await client.listParts(ListPartsInput(bucket, key, uploadId));
  expect(loutput.requestId.isNotEmpty, true);
  expect(loutput.statusCode, 200);
  expect(loutput.parts.length, 2);
  for (var part in loutput.parts) {
    expect(part.etag, etags[part.partNumber - 1]);
  }

  partNumber = 1;
  var ccinput = CompleteMultipartUploadInput(bucket, key, uploadId);
  for (var etag in etags) {
    ccinput.addPart(UploadedPart(partNumber, etag));
    partNumber++;
  }
  var ccoutput = await client.completeMultipartUpload(ccinput);
  expect(ccoutput.requestId.isNotEmpty, true);
  expect(ccoutput.statusCode, 200);
  expect(ccoutput.hashCrc64ecma.isNotEmpty, true);

  var goutput = await client.getObject(GetObjectInput(bucket, key));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  var targetMd5 =
      Base64Encoder().convert((await md5.bind(goutput.content!).single).bytes);
  expect(sourceMd5, targetMd5);

  var key2 = genRandomString(10);

  coutput = await client
      .createMultipartUpload(CreateMultipartUploadInput(bucket, key2));
  expect(coutput.requestId.isNotEmpty, true);
  expect(coutput.statusCode, 200);
  expect(coutput.uploadId.isNotEmpty, true);
  uploadId = coutput.uploadId;
  offset = 0;
  etags = <String>[];
  remaining = fileSize;
  partNumber = 1;
  while (remaining > 0) {
    var uinput = UploadPartInput(bucket, key2, uploadId, partNumber);
    if (remaining >= partSize) {
      uinput.content = bigFilePath.openRead(offset, offset + partSize);
      offset += partSize;
      remaining -= partSize;
      uinput.contentLength = partSize;
    } else {
      uinput.content = bigFilePath.openRead(offset, fileSize);
      uinput.contentLength = remaining;
      remaining = 0;
    }
    var uoutput = await client.uploadPart(uinput);
    expect(uoutput.requestId.isNotEmpty, true);
    expect(uoutput.statusCode, 200);
    print('part number $partNumber done');
    etags.add(uoutput.etag);
    partNumber++;
  }

  partNumber = 1;
  ccinput = CompleteMultipartUploadInput(bucket, key2, uploadId);
  for (var etag in etags) {
    ccinput.addPart(UploadedPart(partNumber, etag));
    partNumber++;
  }
  ccoutput = await client.completeMultipartUpload(ccinput);
  expect(ccoutput.requestId.isNotEmpty, true);
  expect(ccoutput.statusCode, 200);
  expect(ccoutput.hashCrc64ecma.isNotEmpty, true);

  goutput = await client.getObject(GetObjectInput(bucket, key2));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  targetMd5 =
      Base64Encoder().convert((await md5.bind(goutput.content!).single).bytes);
  expect(sourceMd5, targetMd5);

  var key3 = genRandomString(10);
  coutput = await client
      .createMultipartUpload(CreateMultipartUploadInput(bucket, key3));
  expect(coutput.requestId.isNotEmpty, true);
  expect(coutput.statusCode, 200);
  expect(coutput.uploadId.isNotEmpty, true);
  uploadId = coutput.uploadId;
  offset = 0;
  remaining = fileSize;
  partNumber = 1;
  while (remaining > 0) {
    var uinput = UploadPartFromFileInput(
        bucket, key3, uploadId, partNumber, bigFilePath.path);
    uinput.offset = offset;
    if (remaining >= partSize) {
      uinput.partSize = partSize;
      offset += partSize;
      remaining -= partSize;
    } else {
      uinput.partSize = remaining;
      remaining = 0;
    }
    var uoutput = await client.uploadPartFromFile(uinput);
    expect(uoutput.requestId.isNotEmpty, true);
    expect(uoutput.statusCode, 200);
    print('part number $partNumber done');
    partNumber++;
  }

  ccinput = CompleteMultipartUploadInput(bucket, key3, uploadId);
  ccinput.completeAll = true;
  ccoutput = await client.completeMultipartUpload(ccinput);
  expect(ccoutput.requestId.isNotEmpty, true);
  expect(ccoutput.statusCode, 200);
  expect(ccoutput.hashCrc64ecma.isNotEmpty, true);
  expect(ccoutput.completedParts?.length, 2);
  goutput = await client.getObject(GetObjectInput(bucket, key3));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  targetMd5 =
      Base64Encoder().convert((await md5.bind(goutput.content!).single).bytes);
  expect(sourceMd5, targetMd5);

  var key4 = genRandomString(10);
  coutput = await client
      .createMultipartUpload(CreateMultipartUploadInput(bucket, key4));
  expect(coutput.requestId.isNotEmpty, true);
  expect(coutput.statusCode, 200);
  expect(coutput.uploadId.isNotEmpty, true);
  uploadId = coutput.uploadId;
  offset = 0;
  remaining = fileSize;
  partNumber = 1;
  while (remaining > 0) {
    var uinput =
        UploadPartCopyInput(bucket, key4, uploadId, partNumber, bucket, key3);
    uinput.copySourceRangeStart = offset;
    if (remaining >= partSize) {
      uinput.copySourceRangeEnd = offset + partSize - 1;
      offset += partSize;
      remaining -= partSize;
    } else {
      uinput.copySourceRangeEnd = fileSize - 1;
      remaining = 0;
    }
    var uoutput = await client.uploadPartCopy(uinput);
    expect(uoutput.requestId.isNotEmpty, true);
    expect(uoutput.statusCode, 200);
    print('part number $partNumber done');
    partNumber++;
  }

  ccinput = CompleteMultipartUploadInput(bucket, key4, uploadId);
  ccinput.completeAll = true;
  ccoutput = await client.completeMultipartUpload(ccinput);
  expect(ccoutput.requestId.isNotEmpty, true);
  expect(ccoutput.statusCode, 200);
  expect(ccoutput.hashCrc64ecma.isNotEmpty, true);
  expect(ccoutput.completedParts?.length, 2);
  goutput = await client.getObject(GetObjectInput(bucket, key4));
  expect(goutput.requestId.isNotEmpty, true);
  expect(goutput.statusCode, 200);
  targetMd5 =
      Base64Encoder().convert((await md5.bind(goutput.content!).single).bytes);
  expect(sourceMd5, targetMd5);
}

Future<void> testMultipartList(TosClient client, String bucket) async {
  await tearDownBucket(client, bucket, false);
  var loutput =
      await client.listMultipartUploads(ListMultipartUploadsInput(bucket));
  expect(loutput.requestId.isNotEmpty, true);
  expect(loutput.statusCode, 200);
  expect(loutput.isTruncated, false);
  expect(loutput.uploads.length, 0);

  var prefix = '${genRandomString(5)}/';
  var keysMap = {};
  for (var i = 0; i < 100; i++) {
    keysMap[genRandomString(10)] = true;
  }

  var keysArray = <String>[];
  var keys = <String>[];
  for (var key in keysMap.keys) {
    keysArray.add(key);
    keys.add('$prefix$key');
  }

  var uploadIds = <String, String>{};
  for (var key in keys) {
    var coutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(coutput.requestId.isNotEmpty, true);
    expect(coutput.statusCode, 200);
    expect(coutput.uploadId.isNotEmpty, true);
    uploadIds[key] = coutput.uploadId;
  }

  var keysFromServer = <String>[];
  var uploadIdsFromServer = <String, String>{};

  loutput = await client.listMultipartUploads(
      ListMultipartUploadsInput(bucket, genRandomString(20) + '/'));
  expect(loutput.requestId.isNotEmpty, true);
  expect(loutput.statusCode, 200);
  expect(loutput.isTruncated, false);
  expect(loutput.uploads.length, 0);

  var linput = ListMultipartUploadsInput(bucket);
  linput.maxUploads = 10;
  while (true) {
    loutput = await client.listMultipartUploads(linput);
    for (var upload in loutput.uploads) {
      keysFromServer.add(upload.key);
      uploadIdsFromServer[upload.key] = upload.uploadId;
    }

    if (!loutput.isTruncated) {
      break;
    }

    linput.keyMarker = loutput.nextKeyMarker;
    linput.uploadIdMarker = loutput.nextUploadIdMarker;
  }

  keys.sort();
  keysFromServer.sort();
  expect(keys, keysFromServer);
  expect(uploadIds, uploadIdsFromServer);

  for (var i = 0; i < 50; i++) {
    var aoutput = await client.abortMultipartUpload(
        AbortMultipartUploadInput(bucket, keys[i], uploadIds[keys[i]] ?? ''));
    expect(aoutput.requestId.isNotEmpty, true);
    expect(aoutput.statusCode, 204);
    uploadIds.remove(keys[i]);
  }

  keysFromServer = <String>[];
  uploadIdsFromServer = <String, String>{};
  linput = ListMultipartUploadsInput(bucket);
  linput.maxUploads = 10;
  while (true) {
    loutput = await client.listMultipartUploads(linput);
    for (var upload in loutput.uploads) {
      keysFromServer.add(upload.key);
      uploadIdsFromServer[upload.key] = upload.uploadId;
    }

    if (!loutput.isTruncated) {
      break;
    }

    linput.keyMarker = loutput.nextKeyMarker;
    linput.uploadIdMarker = loutput.nextUploadIdMarker;
  }

  keys = keys.sublist(50);
  keysFromServer.sort();
  expect(keys, keysFromServer);
  expect(uploadIds, uploadIdsFromServer);

  await tearDownBucket(client, bucket, false);

  var prefix2 = genRandomString(5);
  keys = <String>[];
  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/abc/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/abc/123/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/bcd/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/bdc/456/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/cde/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
  }

  for (var i = 0; i < 3; i++) {
    var key = '$prefix2/cde/789/${keysArray[i]}';
    keys.add(key);
    var poutput = await client
        .createMultipartUpload(CreateMultipartUploadInput(bucket, key));
    expect(poutput.requestId.isNotEmpty, true);
    expect(poutput.statusCode, 200);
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
  var input = ListMultipartUploadsInput(bucket);
  input.maxUploads = 1000;
  input.prefix = prefix;
  input.delimiter = '/';
  while (true) {
    var output = await client.listMultipartUploads(input);
    for (var upload in output.uploads) {
      keysFromServer.add(upload.key);
      expect(upload.uploadId.isNotEmpty, true);
      expect(upload.storageClass != null, true);
      expect(upload.owner.id.isNotEmpty, true);
    }

    for (var commonPrefix in output.commonPrefixes) {
      commonPrefixes.add(commonPrefix.prefix);
    }
    if (!output.isTruncated) {
      break;
    }
    input.keyMarker = output.nextKeyMarker;
    input.uploadIdMarker = output.nextUploadIdMarker;
  }
}
