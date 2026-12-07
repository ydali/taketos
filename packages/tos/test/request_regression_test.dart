import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:tos/exception.dart';
import 'package:tos/tos.dart';

class _Loopback extends HttpOverrides {
  _Loopback(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)
        ..connectionFactory = (_, host, proxyPort) =>
            Socket.startConnect(InternetAddress.loopbackIPv4, port);
}

void main() {
  late HttpServer server;
  late Future<void> Function(HttpRequest) handle;
  late List<TosClient> clients;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    clients = [];
    server.listen((request) async {
      try {
        await handle(request);
        await request.response.close();
      } on HttpException {
        // Expected when a test aborts its request.
      } on SocketException {
        // Expected when a test aborts its request.
      }
    });
  });

  tearDown(() async {
    for (final client in clients) {
      client.close();
    }
    await server.close(force: true);
  });

  TosClient client({
    String region = 'cn-beijing',
    String access = 'fake-ak',
    String token = 'fake-sts',
    bool custom = false,
  }) {
    return HttpOverrides.runWithHttpOverrides(() {
      final instance = TosClientBuilder()
          .endpoint('http://endpoint.test:${server.port}')
          .region(region)
          .ak(access)
          .sk('fake-sk')
          .securityToken(token)
          .isCustomDomain(custom)
          .maxRetryCount(0)
          .build();
      clients.add(instance);
      return instance;
    }, _Loopback(server.port));
  }

  void json(HttpResponse response, Map<String, Object?> body) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
  }

  test(
    'ASCII user agent, independent regional signing, and opaque pagination',
    () async {
      const prefix = '美术 +%/';
      const token = 'opaque/+?=';
      final scopes = <String, String>{};
      handle = (request) async {
        final headers = request.headers;
        final host = headers.value('host')!.split('.').first;
        scopes[host] = headers.value('authorization')!;
        expect(
          headers.value('user-agent'),
          endsWith('(${Platform.operatingSystem})'),
        );
        expect(headers.value('x-tos-security-token'), 'fake-sts');
        final q = request.uri.queryParameters;
        expect(q['prefix'], prefix);
        expect(q['delimiter'], '/');
        expect(q['max-keys'], '2');
        json(request.response, {
          'Name': host,
          'IsTruncated': !q.containsKey('continuation-token'),
          if (!q.containsKey('continuation-token'))
            'NextContinuationToken': token,
          'Contents': [
            {
              'Key': '${prefix}obj.txt',
              'Size': 4,
              'UserMeta': [
                {'Key': 'tag', 'Value': 'hero'},
              ],
            },
          ],
          'CommonPrefixes': [
            {'Prefix': '${prefix}folder/'},
          ],
        });
        if (q.containsKey('continuation-token')) {
          expect(q['continuation-token'], token);
        }
      };

      final north = client();
      final east = client(region: 'cn-shanghai', access: 'fake-east-ak');
      ListObjectsType2Input page(String bucket, [String continuation = '']) =>
          ListObjectsType2Input(bucket, prefix, 2)
            ..delimiter = '/'
            ..listOnlyOnce = true
            ..fetchMeta = true
            ..continuationToken = continuation;

      final pages = await Future.wait([
        north.listObjectsType2(page('alpha')),
        east.listObjectsType2(page('bravo')),
      ]);
      expect(pages.map((page) => page.name), ['alpha', 'bravo']);
      expect(pages.first.contents.single.meta, {'tag': 'hero'});
      expect(pages.first.commonPrefixes.single.prefix, '${prefix}folder/');
      final next = await north.listObjectsType2(
        page('alpha', pages.first.nextContinuationToken),
      );
      expect(next.isTruncated, isFalse);
      expect(scopes['alpha'], contains('/cn-beijing/tos/request'));
      expect(scopes['bravo'], contains('Credential=fake-east-ak/'));
      expect(scopes['bravo'], contains('/cn-shanghai/tos/request'));
    },
  );

  test(
    'custom endpoint keeps escaped key and rejects unsafe dot segments',
    () async {
      final targets = <String>[];
      handle = (request) async {
        targets.add(request.uri.toString());
        request.response.write('abc');
      };
      final sdk = client(custom: true);
      final out = await sdk.getObject(
        GetObjectInput('alpha', '目录/空 格+%#?😀.zip'),
      );
      expect(await out.content!.transform(utf8.decoder).join(), 'abc');
      expect(
        targets.single,
        '/%E7%9B%AE%E5%BD%95/%E7%A9%BA%20%E6%A0%BC%2B%25%23%3F%F0%9F%98%80.zip',
      );
      await expectLater(
        sdk.getObject(GetObjectInput('alpha', 'x/../y')),
        throwsA(isA<TosClientException>()),
      );
      expect(targets, hasLength(1));
    },
  );

  test('part pagination and server-side upload preconditions', () async {
    handle = (request) async {
      if (request.method == 'GET') {
        json(request.response, {
          'IsTruncated': true,
          'PartNumberMarker': 177,
          'NextPartNumberMarker': 1000,
        });
      } else if (request.method == 'PUT') {
        expect(request.headers.value('if-none-match'), '*');
        final bytes = await request.fold<int>(
          0,
          (sum, bytes) => sum + bytes.length,
        );
        expect(bytes, 3);
        request.response.headers.set('etag', '"etag"');
      } else {
        expect(request.headers.value('if-match'), '"previous"');
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        expect(body['Parts'].single['PartNumber'], 1);
        json(request.response, {'ETag': '"etag"'});
      }
    };
    final sdk = client();
    final page = await sdk.listParts(
      ListPartsInput('alpha', 'key.bin', 'test'),
    );
    expect(page.partNumberMarker, 177);
    expect(page.nextPartNumberMarker, 1000);
    final progress = <int>[];
    await sdk.putObject(
      PutObjectInput(
          'alpha',
          'key.bin',
          Stream.fromIterable([
            [1],
            [2, 3],
          ]),
        )
        ..contentLength = 3
        ..ifNoneMatch = '*'
        ..options = TosRequestOptions(
          onUpload: (sent, _) => progress.add(sent),
        ),
    );
    expect(progress, [0, 1, 3]);
    await sdk.completeMultipartUpload(
      CompleteMultipartUploadInput('alpha', 'key.bin', 'test')
        ..ifMatch = '"previous"'
        ..parts.add(UploadedPart(1, '"part"')),
    );
  });

  test(
    'copies conditionally and renames with a signed destination key',
    () async {
      const source = '源目录/a +%#?.bin';
      const destination = '新目录/sub &+/a +%#?.bin';
      final operations = <String>[];
      handle = (request) async {
        expect(request.method, 'PUT');
        expect(
          request.headers.value('authorization'),
          startsWith('TOS4-HMAC-SHA256'),
        );
        expect(
          await request.fold<int>(0, (sum, bytes) => sum + bytes.length),
          0,
        );
        if (request.uri.queryParameters.containsKey('rename')) {
          operations.add('rename');
          expect(request.uri.pathSegments.join('/'), source);
          expect(request.uri.queryParameters['name'], destination);
          expect(request.headers.value('x-tos-forbid-overwrite'), 'true');
          request.response.statusCode = 204;
        } else {
          operations.add('copy');
          expect(request.uri.pathSegments.join('/'), destination);
          expect(
            request.headers.value('x-tos-copy-source-if-match'),
            '"source-etag"',
          );
          expect(request.headers.value('if-none-match'), '*');
          expect(
            Uri.decodeComponent(request.headers.value('x-tos-copy-source')!),
            'alpha/$source',
          );
          json(request.response, {'ETag': '"copied"'});
        }
      };
      final sdk = client();
      final copied = await sdk.copyObject(
        CopyObjectInput('beta', destination, 'alpha', source)
          ..ifNoneMatch = '*'
          ..copySourceIfMatch = '"source-etag"',
      );
      expect(copied.etag, '"copied"');
      await sdk.renameObject(RenameObjectInput('alpha', source, destination));
      expect(operations, ['copy', 'rename']);
    },
  );

  test(
    'multipart copy requests preserve tags, source range and commit guard',
    () async {
      const source = '源/a +.bin';
      const target = '目的地/b +.bin';
      final steps = <String>[];
      handle = (request) async {
        final params = request.uri.queryParameters;
        final headers = request.headers;
        expect(headers.value('authorization'), startsWith('TOS4-HMAC-SHA256'));
        switch (request.method) {
          case 'GET':
            expect(params, {'tagging': '', 'versionId': 'v2'});
            expect(request.uri.pathSegments.join('/'), source);
            steps.add('tags');
            json(request.response, {
              'TagSet': {
                'Tags': [
                  {'Key': '项目', 'Value': '+ &'},
                ],
              },
            });
          case 'PUT':
            expect(params, {'partNumber': '1', 'uploadId': 'upload-1'});
            expect(request.uri.pathSegments.join('/'), target);
            expect(headers.value('x-tos-copy-source-range'), 'bytes=5-27');
            expect(
              headers.value('x-tos-copy-source-if-match'),
              '"source-etag"',
            );
            expect(
              Uri.decodeComponent(headers.value('x-tos-copy-source')!),
              'alpha/$source?versionId=v2',
            );
            expect(
              await request.fold<int>(0, (sum, bytes) => sum + bytes.length),
              0,
            );
            steps.add('part');
            json(request.response, {'ETag': '"part-1"'});
          case 'POST':
            expect(request.uri.pathSegments.join('/'), target);
            if (params.containsKey('uploads')) {
              expect(Uri.splitQueryString(headers.value('x-tos-tagging')!), {
                '项目': '+ &',
              });
              expect(
                Uri.decodeComponent(headers.value('x-tos-meta-project')!),
                '内容+',
              );
              steps.add('create');
              json(request.response, {'UploadId': 'upload-1'});
            } else {
              expect(params['uploadId'], 'upload-1');
              expect(headers.value('if-none-match'), '*');
              final body = jsonDecode(await utf8.decoder.bind(request).join());
              expect(body['Parts'], [
                {'PartNumber': 1, 'ETag': '"part-1"'},
              ]);
              steps.add('commit');
              json(request.response, {'ETag': '"destination-etag"'});
            }
          default:
            fail('Unexpected request: ${request.method}');
        }
      };
      final sdk = client();
      final tags = await sdk.getObjectTagging(
        GetObjectTaggingInput('alpha', source, 'v2'),
      );
      expect(tags.tags, {'项目': '+ &'});
      final session = await sdk.createMultipartUpload(
        CreateMultipartUploadInput('beta', target)
          ..tagging = Uri(queryParameters: tags.tags).query
          ..meta['project'] = '内容+',
      );
      final part = await sdk.uploadPartCopy(
        UploadPartCopyInput(
            'beta',
            target,
            session.uploadId,
            1,
            'alpha',
            source,
            'v2',
          )
          ..copySourceIfMatch = '"source-etag"'
          ..copySourceRangeStart = 5
          ..copySourceRangeEnd = 27,
      );
      final result = await sdk.completeMultipartUpload(
        CompleteMultipartUploadInput('beta', target, session.uploadId)
          ..ifNoneMatch = '*'
          ..parts.add(UploadedPart(1, part.etag)),
      );
      expect(result.etag, '"destination-etag"');
      expect(steps, ['tags', 'create', 'part', 'commit']);
    },
  );

  test(
    'bucket and scoped directory login signatures match the transmitted header',
    () async {
      List<int> mac(List<int> key, String value) =>
          Hmac(sha256, key).convert(utf8.encode(value)).bytes;

      handle = (request) async {
        final date = request.headers.value('x-tos-date')!;
        final scope = '${date.substring(0, 8)}/cn-beijing/tos/request';
        final digestHeader = request.headers.value('x-tos-content-sha256');
        final sts = request.headers.value('x-tos-security-token');
        final headers = {
          'host': request.headers.value('host')!,
          if (digestHeader != null) 'x-tos-content-sha256': digestHeader,
          'x-tos-date': date,
          if (sts != null) 'x-tos-security-token': sts,
        };
        final signedHeaders = headers.keys.join(';');
        final canonical = [
          'GET',
          '/',
          request.uri.query,
          headers.entries
              .map((entry) => '${entry.key}:${entry.value}\n')
              .join(),
          signedHeaders,
          digestHeader ?? sha256.convert(const <int>[]).toString(),
        ].join('\n');
        final message = [
          'TOS4-HMAC-SHA256',
          date,
          scope,
          sha256.convert(utf8.encode(canonical)),
        ].join('\n');
        final signingKey = scope
            .split('/')
            .fold<List<int>>(utf8.encode('fake-sk'), mac);
        final signature = Hmac(
          sha256,
          signingKey,
        ).convert(utf8.encode(message));
        final expected =
            'TOS4-HMAC-SHA256 Credential=fake-ak/$scope, '
            'SignedHeaders=$signedHeaders, Signature=$signature';
        if (request.headers.value('authorization') != expected) {
          request.response.statusCode = 403;
          json(request.response, {'Code': 'SignatureDoesNotMatch'});
          return;
        }

        expect(digestHeader, 'UNSIGNED-PAYLOAD');
        if (request.uri.query.isEmpty) {
          expect(sts, isNull);
          json(request.response, {'Buckets': []});
        } else {
          expect(sts, 'fake-sts');
          expect(request.uri.queryParameters['prefix'], '素材 +/');
          json(request.response, {'Name': 'alpha', 'Contents': []});
        }
      };

      await client(token: '').listBuckets(ListBucketsInput());
      await client().listObjectsType2(
        ListObjectsType2Input('alpha', '素材 +/', 250)..delimiter = '/',
      );
    },
  );

  test(
    'signature failure compares only the signed request and signature',
    () async {
      var changeQuery = false;
      handle = (request) async {
        final auth = request.headers.value('authorization')!;
        final date = request.headers.value('x-tos-date')!;
        final scope = '${date.substring(0, 8)}/cn-shanghai/tos/request';
        final fields = 'host;x-tos-content-sha256;x-tos-date';
        final query = changeQuery ? 'list-type=2' : request.uri.query;
        final canonical = [
          'GET',
          '/',
          query,
          fields
              .split(';')
              .map((name) => '$name:${request.headers.value(name)}\n')
              .join(),
          fields,
          'UNSIGNED-PAYLOAD',
        ].join('\n');
        final serverInput = [
          'TOS4-HMAC-SHA256',
          date,
          scope,
          sha256.convert(utf8.encode(canonical)),
        ].join('\n');
        request.response.statusCode = 403;
        request.response.headers.set('x-tos-ec', '0002-00000024');
        json(request.response, {
          'Code': 'SignatureDoesNotMatch',
          'RequestId': 'request-in-body',
          'StringToSign': serverInput,
          'SignatureProvided': auth.split('Signature=').last,
          'canonical_request': canonical,
        });
      };

      final sdk = client(region: 'cn-shanghai', token: '');
      final input = ListObjectsType2Input('alpha', '', 250)
        ..encodingType = 'url'
        ..delimiter = '/';
      await expectLater(
        sdk.listObjectsType2(input),
        throwsA(
          isA<TosServerException>()
              .having(
                (e) => e.signatureComparison?.requestMatches,
                'request match',
                true,
              )
              .having(
                (e) => e.signatureComparison?.signatureMatches,
                'signature match',
                true,
              )
              .having((e) => e.requestId, 'request ID', 'request-in-body')
              .having((e) => e.ec, 'error code', '0002-00000024'),
        ),
      );
      changeQuery = true;
      await expectLater(
        sdk.listObjectsType2(input),
        throwsA(
          isA<TosServerException>()
              .having(
                (e) => e.signatureComparison?.requestMatches,
                'request match',
                false,
              )
              .having(
                (e) => e.signatureComparison?.signatureMatches,
                'signature match',
                true,
              )
              .having(
                (e) => e.signatureComparison?.differences,
                'differing parts',
                [TosSigningComponent.query],
              ),
        ),
      );
    },
  );

  test(
    'TOS V4 uses unsigned streaming payloads and honors explicit SHA-256',
    () async {
      handle = (request) async {
        final authorization = request.headers.value('authorization')!;
        final fields = RegExp(
          r'^TOS4-HMAC-SHA256 Credential=fake-ak/([^,]+),\s*SignedHeaders=([^,]+),\s*Signature=([0-9a-f]+)$',
        ).firstMatch(authorization)!;
        final scope = fields[1]!;
        final signedHeaders = fields[2]!;
        final date = request.headers.value('x-tos-date')!;
        final wirePath = request.uri.toString().split('?').first;
        final query = request.uri.query.split('&')..sort();
        final headers = signedHeaders
            .split(';')
            .map((name) => '$name:${request.headers.value(name)!}\n')
            .join();
        final digest = request.headers.value('x-tos-content-sha256');
        expect(
          digest,
          request.uri.path.endsWith('/explicit.zip')
              ? sha256.convert([1, 2, 3]).toString()
              : 'UNSIGNED-PAYLOAD',
        );
        final canonical = [
          request.method,
          wirePath,
          query.join('&'),
          headers,
          signedHeaders,
          digest,
        ].join('\n');
        final message = [
          'TOS4-HMAC-SHA256',
          date,
          scope,
          sha256.convert(utf8.encode(canonical)),
        ].join('\n');
        List<int> mac(List<int> key, String value) =>
            Hmac(sha256, key).convert(utf8.encode(value)).bytes;
        final key = scope
            .split('/')
            .fold<List<int>>(utf8.encode('fake-sk'), mac);
        expect(
          Hmac(sha256, key).convert(utf8.encode(message)).toString(),
          fields[3],
          reason:
              'Authorization must be calculated from the HTTP request as sent.',
        );
        await request.drain<void>();
        request.response.headers.set('etag', '"etag"');
      };
      final sdk = client();
      await sdk.putObject(
        PutObjectInput('alpha', '中文+空格.zip', Stream.value([1, 2, 3]))
          ..contentLength = 3,
      );
      await sdk.putObject(
        PutObjectInput('alpha', 'explicit.zip', Stream.value([1, 2, 3]))
          ..contentLength = 3
          ..contentSha256 = sha256.convert([1, 2, 3]).toString(),
      );
    },
  );

  test(
    'per-request retry count overrides defaults and honors retry false',
    () async {
      final attempts = <String?>[];
      handle = (request) async {
        attempts.add(request.headers.value('x-sdk-retry-count'));
        if (attempts.length == 1 || request.method == 'PUT') {
          request.response.statusCode = 503;
          json(request.response, {'Code': 'ServiceUnavailable'});
          return;
        }
        json(request.response, {'Contents': []});
      };

      final sdk = client();
      await sdk.listObjectsType2(
        ListObjectsType2Input('alpha')
          ..options = const TosRequestOptions(maxRetries: 1),
      );
      expect(attempts, [null, 'attempt=1; max=1']);

      await expectLater(
        sdk.putObject(
          PutObjectInput('alpha', 'file.bin')
            ..contentLength = 0
            ..options = const TosRequestOptions(maxRetries: 2, retry: false),
        ),
        throwsA(isA<TosServerException>()),
      );
      expect(attempts, [null, 'attempt=1; max=1', null]);
    },
  );

  test('request deadline abort and cancellation leave sibling requests independent', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    handle = (request) async {
      if (request.uri.path == '/cancel') started.complete();
      if (request.uri.path != '/fast') await release.future;
    };
    final sdk = client();
    final token = TosCancellation();
    try {
      final timeout = sdk.getObject(
        GetObjectInput('alpha', 'slow')
          ..options = const TosRequestOptions(
            timeout: Duration(milliseconds: 60),
          ),
      );
      final timedOut = expectLater(
        timeout,
        throwsA(
          isA<TosClientException>().having(
            (error) => error.message,
            'message',
            contains('timed out'),
          ),
        ),
      );

      final slow = sdk.getObject(
        GetObjectInput('alpha', 'cancel')
          ..options = TosRequestOptions(cancellation: token),
      );
      final cancelled = expectLater(slow, throwsA(isA<TosCancelled>()));
      await started.future;
      token.cancel();
      final fast = await sdk.getObject(GetObjectInput('alpha', 'fast'));
      await fast.content!.drain<void>();
      await Future.wait([timedOut, cancelled]);
    } finally {
      release.complete();
    }
  });

  test('a stalled metadata response is timed out after its headers', () async {
    final release = Completer<void>();
    handle = (request) async {
      request.response.contentLength = 2;
      request.response.bufferOutput = false;
      request.response.add([123]);
      await request.response.flush();
      await release.future;
      request.response.add([125]);
    };
    try {
      await expectLater(
        client().listBuckets(
          ListBucketsInput()
            ..options = const TosRequestOptions(
              timeout: Duration(seconds: 2),
              readIdleTimeout: Duration(milliseconds: 80),
            ),
        ),
        throwsA(
          isA<TosClientException>().having(
            (error) => error.cause,
            'cause',
            isA<TimeoutException>(),
          ),
        ),
      );
    } finally {
      release.complete();
    }
  });

  test('cancels an already started response stream', () async {
    final release = Completer<void>();
    handle = (request) async {
      final response = request.response;
      response.contentLength = 4;
      response.bufferOutput = false;
      response.add([1, 2]);
      await response.flush();
      await release.future;
      response.add([3, 4]);
    };
    final token = TosCancellation();
    final output = await client().getObject(
      GetObjectInput('alpha', 'stream')
        ..options = TosRequestOptions(cancellation: token),
    );
    try {
      await expectLater(
        output.content!.map((bytes) {
          token.cancel();
          return bytes;
        }),
        emitsInOrder([
          orderedEquals([1, 2]),
          emitsError(isA<TosCancelled>()),
          emitsDone,
        ]),
      );
    } finally {
      release.complete();
    }
  });
}
