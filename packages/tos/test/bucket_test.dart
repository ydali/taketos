import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:test/test.dart';
import 'package:tos/enum.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

void main() {
  if (Platform.environment['TAKETOS_RUN_UPSTREAM_TESTS'] != '1') return;
  test('bucketCrud', () async {
    Map<String, String> envVars = Platform.environment;
    TosClient client = TosClientBuilder()
        .ak(envVars['TOS_ACCESS_KEY'] ?? '')
        .sk(envVars['TOS_SECRET_KEY'] ?? '')
        .region('cn-boe')
        .endpoint(envVars['TOS_ENDPOINT'] ?? '')
        .build();

    var output = await client.listBuckets(ListBucketsInput());
    expect(output.requestId.isNotEmpty, true);
    expect(output.statusCode, 200);
    var bucket = genRandomString(10);

    try {
      CreateBucketInput cinput = CreateBucketInput(bucket);
      cinput.azRedundancy = AzRedundancyType.azRedundancySingleAz;
      cinput.acl = AclType.aclPublicRead;
      cinput.storageClass = StorageClassType.storageClassIa;
      var coutput = await client.createBucket(cinput);
      expect(coutput.requestId.isNotEmpty, true);
      expect(coutput.statusCode, 200);

      HeadBucketInput hinput = HeadBucketInput(bucket);
      var houtput = await client.headBucket(hinput);
      expect(houtput.requestId.isNotEmpty, true);
      expect(houtput.statusCode, 200);
      expect(houtput.storageClass, StorageClassType.storageClassIa);
      expect(houtput.projectName, 'default');
      expect(houtput.region.isNotEmpty, true);
      expect(houtput.azRedundancy, AzRedundancyType.azRedundancySingleAz);

      output = await client.listBuckets(ListBucketsInput());
      expect(output.requestId.isNotEmpty, true);
      expect(output.statusCode, 200);
      expect(output.buckets.isNotEmpty, true);
      var found = false;
      for (var bkt in output.buckets) {
        if (bkt.name == bucket) {
          expect(bkt.projectName, 'default');
          expect(bkt.location.isNotEmpty, true);
          expect(bkt.creationDate.isNotEmpty, true);
          expect(bkt.extranetEndpoint.isNotEmpty, true);
          expect(bkt.intranetEndpoint.isNotEmpty, true);
          print(
              '${bkt.location}-${bkt.creationDate}-${bkt.extranetEndpoint}-${bkt.intranetEndpoint}');
          found = true;
          break;
        }
      }

      expect(found, true);
    } finally {
      await tearDownBucket(client, bucket);
    }
  });
}

String genRandomString(int len) {
  String characters = '0123456789abcdefghijklmnopqrstuvwxyz';
  var ra = math.Random(DateTime.now().toUtc().microsecondsSinceEpoch);

  String result = '';
  int idx;
  for (int i = 0; i < len; i++) {
    idx = ra.nextInt(characters.length);
    result += characters.substring(idx, idx + 1);
  }
  return result;
}

Future<void> tearDownBucket(TosClient client, String bucket,
    [bool deleteBucket = true]) async {
  ListObjectVersionsInput linput = ListObjectVersionsInput(bucket);
  linput.maxKeys = 1000;
  try {
    while (true) {
      var loutput = await client.listObjectVersions(linput);
      for (var version in loutput.versions) {
        var doutput = await client.deleteObject(
            DeleteObjectInput(bucket, version.key, version.versionId));
        expect(doutput.requestId.isNotEmpty, true);
        expect(doutput.statusCode, 204);
      }

      for (var deleteMarker in loutput.deleteMarkers) {
        var doutput = await client.deleteObject(DeleteObjectInput(
            bucket, deleteMarker.key, deleteMarker.versionId));
        expect(doutput.requestId.isNotEmpty, true);
        expect(doutput.statusCode, 204);
      }

      if (!loutput.isTruncated) {
        break;
      }
      linput.keyMarker = loutput.nextKeyMarker;
      linput.versionIdMarker = loutput.nextVersionIdMarker;
    }

    ListMultipartUploadsInput llinput = ListMultipartUploadsInput(bucket);
    llinput.maxUploads = 1000;
    while (true) {
      var loutput = await client.listMultipartUploads(llinput);
      for (var upload in loutput.uploads) {
        var aoutput = await client.abortMultipartUpload(
            AbortMultipartUploadInput(bucket, upload.key, upload.uploadId));
        expect(aoutput.requestId.isNotEmpty, true);
        expect(aoutput.statusCode, 204);
      }
      if (!loutput.isTruncated) {
        break;
      }
      llinput.keyMarker = loutput.nextKeyMarker;
      llinput.uploadIdMarker = loutput.nextUploadIdMarker;
    }

    if (deleteBucket) {
      DeleteBucketInput dinput = DeleteBucketInput(bucket);
      var doutput = await client.deleteBucket(dinput);
      expect(doutput.requestId.isNotEmpty, true);
      expect(doutput.statusCode, 204);
    }
  } on TosServerException catch (ex) {
    if (ex.statusCode == 404) {
      return;
    }
    rethrow;
  }
}
