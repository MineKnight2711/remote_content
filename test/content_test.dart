import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_content/remote_content.dart';

import 'helpers.dart';

final _seed = List<int>.generate(32, (i) => i + 1);
final _otherSeed = List<int>.generate(32, (i) => 200 - i);

Future<List<int>> _publicKey(List<int> seed) async =>
    (await (await Ed25519().newKeyPairFromSeed(seed)).extractPublicKey()).bytes;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('compareAppVersions', () {
    test('so sánh theo số, bỏ qua build', () {
      expect(compareAppVersions('1.2.2', '1.2.10'), lessThan(0));
      expect(compareAppVersions('1.3.0+5', '1.3.0'), 0);
      expect(compareAppVersions('2.0', '1.9.9'), greaterThan(0));
    });
  });

  group('KillRule', () {
    test('khớp chính xác, wildcard và giới hạn phiên bản', () {
      expect(const KillRule(id: '*').matches('slots/a', '1.0.0'), isTrue);
      expect(const KillRule(id: 'slots/*').matches('slots/a', '1.0.0'), isTrue);
      expect(
        const KillRule(id: 'slots/*').matches('screens/a', '1.0.0'),
        isFalse,
      );
      const scoped = KillRule(id: 'slots/a', appLt: '1.3.0');
      expect(scoped.matches('slots/a', '1.2.9'), isTrue);
      expect(scoped.matches('slots/a', '1.3.0'), isFalse);
    });
  });

  group('ContentManifest', () {
    test('từ chối sha256 sai định dạng', () {
      expect(
        () => ContentManifest.fromJson(
          manifestJson(
            version: 1,
            slots: {
              'a': {'sha256': 'abc'},
            },
          ),
        ),
        throwsA(isA<ContentManifestException>()),
      );
    });

    test('màn hình: auth mặc định true, đọc fallback_route', () {
      final manifest = ContentManifest.fromJson(
        manifestJson(
          version: 1,
          screens: {
            'promo': {
              'sha256': 'a' * 64,
              'auth': false,
              'fallback_route': '/x',
            },
            'other': {'sha256': 'b' * 64},
          },
        ),
      );
      final promo = manifest.entry(ContentKind.screens, 'promo')!;
      expect(promo.requiresAuth, isFalse);
      expect(promo.fallbackRoute, '/x');
      expect(
        manifest.entry(ContentKind.screens, 'other')!.requiresAuth,
        isTrue,
      );
    });
  });

  group('ContentConfig.fromValues', () {
    test('nhiều địa chỉ: đầu là chính, sau là bản sao (bỏ http, trùng)', () {
      final config = ContentConfig.fromValues(
        (key) => {
          'CONTENT_BASE_URL':
              'https://a.dev, http://insecure.dev,https://b.dev/x,https://a.dev/',
        }[key],
        appVersion: '1.0.0',
        defaultAppId: 'demo',
      );
      expect(config.baseUrl, Uri.parse('https://a.dev/'));
      expect(config.mirrorUrls, [Uri.parse('https://b.dev/x/')]);
      expect(
        config.manifestUri(ContentEnv.prod, config.mirrorUrls.first),
        Uri.parse('https://b.dev/x/v1/demo/prod/manifest.json'),
      );
    });

    test('chuẩn hóa URL, chỉ nhận https, app id lạ thì dùng mặc định', () {
      final values = {
        'CONTENT_BASE_URL': '"https://c.example.workers.dev"',
        'CONTENT_ENV': 'staging',
        'CONTENT_APP_ID': 'Không hợp lệ',
      };
      final config = ContentConfig.fromValues(
        (key) => values[key],
        appVersion: '1.0.0',
        defaultAppId: 'demo',
      );
      expect(config.baseUrl.toString(), 'https://c.example.workers.dev/');
      expect(config.appId, 'demo');
      expect(config.defaultEnv, ContentEnv.staging);
      expect(
        config.manifestUri(ContentEnv.prod).toString(),
        'https://c.example.workers.dev/v1/demo/prod/manifest.json',
      );

      final insecure = ContentConfig.fromValues(
        (key) => key == 'CONTENT_BASE_URL' ? 'http://x.dev' : null,
        appVersion: '1.0.0',
        defaultAppId: 'demo',
      );
      expect(insecure.enabled, isFalse);
      expect(insecure.defaultEnv, ContentEnv.prod);
    });

    test('read ném lỗi (dotenv chưa nạp) thì coi như không có', () {
      final config = ContentConfig.fromValues(
        (_) => throw StateError('chưa nạp'),
        appVersion: '1.0.0',
        defaultAppId: 'demo',
      );
      expect(config.enabled, isFalse);
    });
  });

  group('fillRemoteTemplate', () {
    test('điền placeholder và từ chối placeholder lạ', () {
      expect(
        fillRemoteTemplate('Bản {version}', {'version': '1.2'}),
        'Bản 1.2',
      );
      expect(fillRemoteTemplate('Bản {abc}', {'version': '1.2'}), isNull);
    });
  });

  group('Chữ ký manifest', () {
    test('ký rồi kiểm qua JSON có thụt lề vẫn đúng', () async {
      final signed = await signManifest(manifestJson(version: 7), _seed);
      final roundTrip =
          jsonDecode(const JsonEncoder.withIndent('  ').convert(signed))
              as Map<String, dynamic>;
      expect(
        await verifyManifestSignature(roundTrip, [await _publicKey(_seed)]),
        isTrue,
      );
    });

    test('sửa nội dung, sai key hoặc thiếu chữ ký đều bị từ chối', () async {
      final keys = [await _publicKey(_seed)];
      final signed = await signManifest(manifestJson(version: 7), _seed);
      final tampered = Map<String, dynamic>.of(signed)..['version'] = 8;
      expect(await verifyManifestSignature(tampered, keys), isFalse);
      expect(
        await verifyManifestSignature(signed, [await _publicKey(_otherSeed)]),
        isFalse,
      );
      expect(
        await verifyManifestSignature(manifestJson(version: 7), keys),
        isFalse,
      );
    });

    test('nhiều key (xoay vòng): key nào khớp kid cũng được', () async {
      final keys = [await _publicKey(_otherSeed), await _publicKey(_seed)];
      final signed = await signManifest(manifestJson(version: 1), _seed);
      expect(await verifyManifestSignature(signed, keys), isTrue);
    });

    test('parsePublicKeys bỏ giá trị lỗi', () async {
      final key = base64.encode(await _publicKey(_seed));
      expect(parsePublicKeys(' $key , khong-phai-base64,,QUJD'), hasLength(1));
    });
  });

  group('ContentRepository', () {
    late Directory tempDir;
    late FakeWorker worker;
    late MemoryEnvOverrideStore envStore;

    ContentRepository build({
      String appVersion = '1.2.2',
      List<List<int>> publicKeys = const [],
      FakeWorker? mirror,
      AssetBundle? bundle,
    }) => ContentRepository(
      config: ContentConfig(
        baseUrl: Uri.parse('https://content.test/'),
        mirrorUrls: [if (mirror != null) Uri.parse('https://mirror.test/')],
        appId: 'demo',
        defaultEnv: ContentEnv.staging,
        appVersion: appVersion,
        publicKeys: publicKeys,
      ),
      store: ContentStore(tempDir),
      envOverrideStore: envStore,
      httpClient: mirror == null
          ? worker.client()
          : FakeWorker.hosts({'content.test': worker, 'mirror.test': mirror}),
      bundle: bundle ?? FakeBundle(const {}),
    )..uiValidator = (entry, json) => json['type'] is String;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('remote_content_test');
      worker = FakeWorker();
      envStore = MemoryEnvOverrideStore();
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('tải manifest, kiểm sha256 và áp dụng ngay', () async {
      final stringsSha = worker.add({'homeTitle': 'Trang chủ mới'});
      final slotSha = worker.add({'type': 'text', 'data': 'Xin chào'});
      worker.manifest = manifestJson(
        version: 10,
        strings: {
          'vi': {'sha256': stringsSha},
        },
        slots: {
          'home.notice': {'sha256': slotSha, 'schema': 1, 'engine': 'stac'},
        },
      );

      final repo = build();
      await repo.refresh(force: true);

      expect(repo.strings('vi'), {'homeTitle': 'Trang chủ mới'});
      expect(repo.slot('home.notice')?.json['data'], 'Xin chào');
      expect(repo.stringsRevision.value, greaterThan(0));
      expect(repo.activeManifest?.version, 10);
    });

    test('file sai sha256 bị loại, mục khác vẫn dùng được', () async {
      final goodSha = worker.add({'homeTitle': 'A'});
      final badSha = worker.add({'type': 'text', 'data': 'x'});
      worker.objects[badSha] = utf8.encode('{"type":"text","data":"sửa"}');
      worker.manifest = manifestJson(
        version: 1,
        strings: {
          'vi': {'sha256': goodSha},
        },
        slots: {
          'home.notice': {'sha256': badSha},
        },
      );
      final repo = build();
      await repo.refresh(force: true);
      expect(repo.strings('vi'), isNotNull);
      expect(repo.slot('home.notice'), isNull);
    });

    test('kill trong manifest mới có hiệu lực ngay', () async {
      final slotSha = worker.add({'type': 'text', 'data': 'x'});
      final slots = {
        'home.notice': {'sha256': slotSha},
      };
      worker.manifest = manifestJson(version: 1, slots: slots);
      final repo = build();
      await repo.refresh(force: true);
      expect(repo.slot('home.notice'), isNotNull);

      worker
        ..manifest = manifestJson(
          version: 2,
          slots: slots,
          kill: ['slots/home.notice'],
        )
        ..etag = '"v2"';
      await repo.refresh(force: true);
      expect(repo.slot('home.notice'), isNull);
    });

    test('bỏ qua manifest có version thấp hơn bản đang dùng', () async {
      final a = worker.add({'homeTitle': 'A'});
      final b = worker.add({'homeTitle': 'B'});
      worker.manifest = manifestJson(
        version: 5,
        strings: {
          'vi': {'sha256': a},
        },
      );
      final repo = build();
      await repo.refresh(force: true);
      worker
        ..manifest = manifestJson(
          version: 4,
          strings: {
            'vi': {'sha256': b},
          },
        )
        ..etag = '"v4"';
      await repo.refresh(force: true);
      expect(repo.strings('vi'), {'homeTitle': 'A'});
    });

    test('min_app cao hơn bản app thì không tải và không dùng', () async {
      final slotSha = worker.add({'type': 'text', 'data': 'x'});
      worker.manifest = manifestJson(
        version: 1,
        slots: {
          'home.notice': {'sha256': slotSha, 'min_app': '1.3.0'},
        },
      );
      final repo = build(appVersion: '1.2.2');
      await repo.refresh(force: true);
      expect(repo.slot('home.notice'), isNull);
      expect(worker.objectRequests, 0);
    });

    test('JSON UI không qua validator bị loại', () async {
      final slotSha = worker.add({'data': 'thiếu type'});
      worker.manifest = manifestJson(
        version: 1,
        slots: {
          'home.notice': {'sha256': slotSha},
        },
      );
      final repo = build();
      await repo.refresh(force: true);
      expect(repo.slot('home.notice'), isNull);
    });

    test('server chính lỗi hoặc 404: lấy từ bản sao, kể cả file', () async {
      final mirror = FakeWorker();
      final sha = mirror.add({'type': 'text', 'data': 'Từ bản sao'});
      mirror.manifest = manifestJson(
        version: 5,
        slots: {
          'home.notice': {'sha256': sha},
        },
      );
      worker.fail = true;
      final repo = build(mirror: mirror);
      await repo.refresh(force: true);
      expect(repo.slot('home.notice')?.json['data'], 'Từ bản sao');

      // Chính sống lại nhưng thiếu file (vd. bucket bị xoá một phần).
      worker
        ..fail = false
        ..manifest = mirror.manifest;
      final sha2 = mirror.add({'type': 'text', 'data': 'Bản 6'});
      final v6 = manifestJson(
        version: 6,
        slots: {
          'home.notice': {'sha256': sha2},
        },
      );
      worker
        ..manifest = v6
        ..etag = '"p6"';
      mirror.manifest = v6;
      await repo.refresh(force: true);
      expect(repo.slot('home.notice')?.json['data'], 'Bản 6');
      repo.onClose();
    });

    test('snapshot đóng kèm: máy mới không có mạng vẫn có nội dung', () async {
      final slot = utf8.encode(
        jsonEncode({'type': 'text', 'data': 'Đóng kèm'}),
      );
      final slotSha = sha256OfBytes(slot);
      Map<String, dynamic> manifest(int version) => manifestJson(
        version: version,
        slots: {
          'home.notice': {'sha256': slotSha},
        },
      );
      FakeBundle bundle(int version) => FakeBundle({
        'assets/remote_content/manifest.staging.json': utf8.encode(
          jsonEncode(manifest(version)),
        ),
        'assets/remote_content/$slotSha.json': slot,
      });

      worker.fail = true;
      final fresh = build(bundle: bundle(7));
      await fresh.init();
      expect(fresh.activeManifest?.version, 7);
      expect(fresh.slot('home.notice')?.json['data'], 'Đóng kèm');
      fresh.onClose();

      // Cache mới hơn snapshot (đã tải bản 9): giữ cache.
      worker
        ..fail = false
        ..manifest = manifestJson(
          version: 9,
          slots: {
            'home.notice': {
              'sha256': worker.add({'type': 'text', 'data': 'Bản 9'}),
            },
          },
        );
      await build(bundle: bundle(7)).refresh(force: true);
      worker.fail = true;
      final reopened = build(bundle: bundle(7));
      await reopened.init();
      expect(reopened.slot('home.notice')?.json['data'], 'Bản 9');
      reopened.onClose();
    });

    test('snapshot đóng kèm không có chữ ký hợp lệ thì bỏ qua', () async {
      final keys = [await _publicKey(_seed)];
      final slot = utf8.encode(jsonEncode({'type': 'text', 'data': 'x'}));
      worker.fail = true;
      final repo = build(
        publicKeys: keys,
        bundle: FakeBundle({
          'assets/remote_content/manifest.staging.json': utf8.encode(
            jsonEncode(
              manifestJson(
                version: 3,
                slots: {
                  'home.notice': {'sha256': sha256OfBytes(slot)},
                },
              ),
            ),
          ),
          'assets/remote_content/${sha256OfBytes(slot)}.json': slot,
        }),
      );
      await repo.init();
      expect(repo.activeManifest, isNull);
      repo.onClose();
    });

    test('mở lại app dùng cache trên đĩa khi mất mạng, gửi ETag', () async {
      final stringsSha = worker.add({'homeTitle': 'Từ cache'});
      worker.manifest = manifestJson(
        version: 3,
        strings: {
          'vi': {'sha256': stringsSha},
        },
      );
      await build().refresh(force: true);

      worker.fail = true;
      final reopened = build();
      await reopened.init();
      expect(reopened.strings('vi'), {'homeTitle': 'Từ cache'});

      worker.fail = false;
      final before = reopened.activeManifest?.version;
      await reopened.refresh(force: true);
      expect(reopened.activeManifest?.version, before);
      reopened.onClose();
    });

    test('render lỗi thì tắt mục tới hết phiên', () async {
      final slotSha = worker.add({'type': 'text', 'data': 'x'});
      worker.manifest = manifestJson(
        version: 1,
        slots: {
          'home.notice': {'sha256': slotSha},
        },
      );
      final repo = build();
      await repo.refresh(force: true);
      repo.reportRenderFailure('slots/home.notice', 'lỗi giả');
      expect(repo.slot('home.notice'), isNull);
    });

    test('đổi môi trường lưu qua EnvOverrideStore', () async {
      worker.manifest = manifestJson(version: 1);
      final repo = build();
      await repo.init();
      await repo.switchEnv(ContentEnv.prod);
      expect(envStore.value, 'prod');
      expect(repo.isEnvOverridden, isTrue);
      repo.onClose();

      final reopened = build();
      await reopened.init();
      expect(reopened.env.value, ContentEnv.prod);
      await reopened.switchEnv(ContentEnv.staging);
      expect(envStore.value, isNull);
      reopened.onClose();
    });

    test('bộ lưu môi trường mặc định nằm trong thư mục cache', () async {
      final store = ContentStore(tempDir).envOverrideStore;
      expect(await store.read(), isNull);
      await store.write('staging');
      expect(await ContentStore(tempDir).envOverrideStore.read(), 'staging');
      await store.write(null);
      expect(await store.read(), isNull);
    });

    test(
      'có public key: bỏ manifest không ký, nhận manifest ký đúng',
      () async {
        final keys = [await _publicKey(_seed)];
        final sha = worker.add({'type': 'text', 'data': 'Ưu đãi'});
        Map<String, dynamic> withScreen(int version) => manifestJson(
          version: version,
          screens: {
            'promo': {'sha256': sha},
          },
        );
        worker.manifest = withScreen(1);
        final repo = build(publicKeys: keys);
        await repo.refresh(force: true);
        expect(repo.screen('promo'), isNull);

        worker
          ..manifest = await signManifest(withScreen(2), _seed)
          ..etag = '"v2"';
        await repo.refresh(force: true);
        expect(repo.screen('promo')?.json['data'], 'Ưu đãi');

        worker
          ..manifest = await signManifest(withScreen(3), _otherSeed)
          ..etag = '"v3"';
        await repo.refresh(force: true);
        expect(repo.activeManifest?.version, 2);
      },
    );

    test('manifest trên đĩa bị sửa thì không dùng khi mở lại', () async {
      final keys = [await _publicKey(_seed)];
      final sha = worker.add({'type': 'text', 'data': 'x'});
      worker.manifest = await signManifest(
        manifestJson(
          version: 1,
          screens: {
            'promo': {'sha256': sha},
          },
        ),
        _seed,
      );
      await build(publicKeys: keys).refresh(force: true);

      final file = File('${tempDir.path}/staging/manifest.json');
      final onDisk = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
        ..['version'] = 99;
      file.writeAsStringSync(jsonEncode(onDisk));

      worker.fail = true;
      final reopened = build(publicKeys: keys);
      await reopened.init();
      expect(reopened.activeManifest, isNull);
      reopened.onClose();
    });
  });
}
