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
    bool custom = false,
  }) {
    return HttpOverrides.runWithHttpOverrides(() {
      final instance = TosClientBuilder()
          .endpoint('http://endpoint.test:${server.port}')
          .region(region)
          .ak(access)
          .sk('fake-sk')
          .securityToken('fake-sts')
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
        final digest =
            request.headers.value('x-tos-content-sha256') ?? 'UNSIGNED-PAYLOAD';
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
