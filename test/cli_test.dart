@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_content/cli.dart';
import 'package:remote_content/signing.dart';

import 'helpers.dart';

/// Tạo repo app giả trong thư mục tạm.
Directory _project({
  Map<String, dynamic>? config,
  Map<String, Object> files = const {},
}) {
  final root = Directory.systemTemp.createTempSync('rc_cli_');
  void write(String path, Object content) {
    final file = File('${root.path}/$path')..parent.createSync(recursive: true);
    file.writeAsStringSync(content is String ? content : jsonEncode(content));
  }

  write('lib/l10n/app_vi.arb', {
    'homeTitle': 'Trang chủ',
    'greeting': 'Chào {name}',
    '@greeting': {
      'placeholders': {
        'name': {'type': 'String'},
      },
    },
    'items': '{count, plural, =0{Không có} other{{count} mục}}',
    '@items': {
      'placeholders': {
        'count': {'type': 'int'},
      },
    },
    'updatedAt': 'Cập nhật {date}',
    '@updatedAt': {
      'placeholders': {
        'date': {'type': 'DateTime', 'format': 'yMd'},
      },
    },
  });
  write(
    'content/demo/content.json',
    config ??
        {
          'arb': 'lib/l10n/app_vi.arb',
          'policy': {
            'actions': ['selectTab'],
            'routes': ['/orders'],
            'components': ['appLoginButton'],
          },
          'strings': {
            'vi': {'file': 'strings/vi.json'},
          },
          'slots': {
            'home.notice': {'file': 'slots/notice.json', 'min_app': '1.0.0'},
            'staging.only': {
              'file': 'slots/notice.json',
              'envs': ['staging'],
            },
          },
          'screens': {
            'promo': {
              'file': 'screens/promo.json',
              'auth': false,
              'fallback_route': '/orders',
            },
          },
          'kill': [],
        },
  );
  write('content/demo/strings/vi.json', {
    'homeTitle': 'Trang chủ mới',
    'greeting': 'Xin chào {name}',
  });
  write('content/demo/slots/notice.json', {
    'type': 'inkWell',
    'onTap': {'actionType': 'navigate', 'routeName': '/orders'},
    'child': {'type': 'text', 'data': 'Chào {{user.name}}'},
  });
  write('content/demo/screens/promo.json', {
    'type': 'scaffold',
    'appBar': {
      'type': 'appBar',
      'title': {'type': 'text', 'data': 'Ưu đãi'},
    },
    'body': {
      'type': 'column',
      'children': [
        {'type': 'appLoginButton'},
        {
          'type': 'inkWell',
          'onTap': {'actionType': 'selectTab', 'tab': 'home'},
          'child': {'type': 'text', 'data': 'Về trang chủ'},
        },
      ],
    },
  });
  files.forEach(write);
  return root;
}

String _errorsOf(void Function() body) {
  try {
    body();
  } on CliException catch (error) {
    return error.message;
  }
  fail('Không ném CliException');
}

void main() {
  group('CliArgs', () {
    test('vị trí, --khóa giá_trị, --khóa=giá_trị và cờ', () {
      final args = CliArgs.parse([
        'kill',
        'prod',
        '--app',
        'demo',
        '--yes',
        'slots/x',
        '--root=/tmp/a',
      ]);
      expect(args.positional, ['kill', 'prod', 'slots/x']);
      expect(args['app'], 'demo');
      expect(args['root'], '/tmp/a');
      expect(args.flag('yes'), isTrue);
    });
  });

  test('publish ghi cả vào CONTENT_MIRROR_DIR', () async {
    final root = _project();
    addTearDown(() => root.deleteSync(recursive: true));
    final project = ContentProject(root, 'demo');
    final r2 = _FakeR2(root);
    final mirror = MirrorTree(Directory('${root.path}/mirror'), 'demo');
    await Publisher(
      project,
      r2: r2,
      assumeYes: true,
      mirror: mirror,
    ).publish('staging');

    final objects = r2.keys.where((k) => k.startsWith('apps/demo/objects/'));
    expect(objects, isNotEmpty);
    for (final key in objects) {
      final sha = key.split('/').last;
      expect(File('${mirror.root.path}/v1/demo/o/$sha').existsSync(), isTrue);
    }
    final manifest = File('${mirror.root.path}/v1/demo/staging/manifest.json');
    expect(
      manifest.readAsStringSync(),
      r2.files['apps/demo/manifests/staging/current.json'],
    );
  });

  group('bundle / export', () {
    test(
      'lấy bản đang chạy (chính lỗi thì bản sao), kiểm chữ ký, ghi snapshot',
      () async {
        final seed = List<int>.generate(32, (i) => 100 + i);
        final key = base64Encode(await publicKeyOf(seed));
        final root = _project(
          files: {
            '.env':
                'CONTENT_BASE_URL=https://content.test,https://mirror.test\n'
                'CONTENT_PUBLIC_KEYS=$key\n',
          },
        );
        addTearDown(() => root.deleteSync(recursive: true));
        final project = ContentProject(root, 'demo');

        final primary = FakeWorker()..fail = true;
        final mirror = FakeWorker();
        final slotSha = mirror.add({'type': 'text', 'data': 'x'});
        final stringsSha = mirror.add({'homeTitle': 'Trang chủ'});
        mirror.manifest = await signManifest(
          manifestJson(
            version: 8,
            env: 'prod',
            strings: {
              'vi': {'sha256': stringsSha},
            },
            slots: {
              'home.notice': {'sha256': slotSha},
            },
          ),
          seed,
        );
        final client = FakeWorker.hosts({
          'content.test': primary,
          'mirror.test': mirror,
        });

        final snapshot = await fetchLiveSnapshot(
          project,
          'prod',
          client: client,
        );
        expect(snapshot.version, 8);
        expect(snapshot.source.host, 'mirror.test');
        expect(snapshot.objects.keys.toSet(), {slotSha, stringsSha});

        final bundle = Directory('${root.path}/assets/remote_content');
        bundle.createSync(recursive: true);
        File('${bundle.path}/${'0' * 64}.json').writeAsStringSync('{}');
        writeBundle(snapshot, bundle);
        final names = bundle
            .listSync()
            .map((e) => e.uri.pathSegments.last)
            .toSet();
        expect(names, {
          'manifest.prod.json',
          '$slotSha.json',
          '$stringsSha.json',
        });
        // Manifest giữ nguyên bytes: chữ ký vẫn đúng.
        final written =
            jsonDecode(
                  File('${bundle.path}/manifest.prod.json').readAsStringSync(),
                )
                as Map<String, dynamic>;
        expect(
          await verifyManifestSignature(written, [await publicKeyOf(seed)]),
          isTrue,
        );

        final tree = MirrorTree(Directory('${root.path}/mirror'), 'demo')
          ..writeSnapshot(snapshot);
        expect(
          File('${tree.root.path}/v1/demo/prod/manifest.json').existsSync(),
          isTrue,
        );
        expect(
          File('${tree.root.path}/v1/demo/o/$slotSha.json').existsSync(),
          isTrue,
        );

        // Chữ ký sai ở mọi nơi: từ chối.
        mirror.manifest = {...mirror.manifest!, 'version': 9};
        expect(
          () => fetchLiveSnapshot(project, 'prod', client: client),
          throwsA(
            isA<CliException>().having(
              (e) => e.message,
              'message',
              contains('chữ ký không hợp lệ'),
            ),
          ),
        );
      },
    );
  });

  group('ContentProject.resolve', () {
    test('tự chọn app duy nhất trong content/', () {
      final root = _project();
      addTearDown(() => root.deleteSync(recursive: true));
      final project = ContentProject.resolve(
        CliArgs.parse(['build', '--root', root.path]),
      );
      expect(project.app, 'demo');
    });
  });

  group('buildManifest', () {
    test('nội dung hợp lệ: lọc envs, giữ auth/fallback_route', () {
      final root = _project();
      addTearDown(() => root.deleteSync(recursive: true));
      final project = ContentProject(root, 'demo');

      final staging = buildManifest(project, env: 'staging', version: 5);
      expect(staging.manifest['version'], 5);
      expect(
        (staging.manifest['slots'] as Map).keys,
        containsAll(['home.notice', 'staging.only']),
      );
      final promo = (staging.manifest['screens'] as Map)['promo'] as Map;
      expect(promo['auth'], isFalse);
      expect(promo['fallback_route'], '/orders');
      expect(staging.warnings, isEmpty);

      final prod = buildManifest(project, env: 'prod', version: 5);
      expect((prod.manifest['slots'] as Map).keys, ['home.notice']);
    });

    test('báo đủ lỗi: chuỗi, action, route, thành phần, widget bị chặn', () {
      final root = _project(
        files: {
          'content/demo/strings/vi.json': {
            'homeTitle': 'OK',
            'khongCo': 'x',
            'greeting': 'Chào {ten}',
            'items': 'Không được ghi đè plural',
            'updatedAt': 'Không được ghi đè ngày',
          },
          'content/demo/slots/notice.json': {
            'type': 'column',
            'children': [
              {'type': 'networkWidget'},
              {'type': 'appKhongCo'},
              {
                'type': 'inkWell',
                'onTap': {'actionType': 'networkRequest'},
                'child': {'type': 'text', 'data': 'x'},
              },
              {
                'type': 'inkWell',
                'onTap': {'actionType': 'navigate', 'routeName': '/admin'},
                'child': {'type': 'text', 'data': 'x'},
              },
              {
                'type': 'inkWell',
                'onTap': {'actionType': 'openRemote', 'id': '../x'},
                'child': {'type': 'text', 'data': 'x'},
              },
            ],
          },
        },
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final message = _errorsOf(
        () => buildManifest(ContentProject(root, 'demo'), env: 'prod'),
      );
      expect(message, contains('"khongCo" không có trong ARB'));
      expect(message, contains('{ten}'));
      expect(
        message,
        contains('"items" không có trong ARB hoặc không được ghi đè'),
      );
      expect(message, contains('"updatedAt" không có trong ARB'));
      expect(message, contains('widget "networkWidget" bị chặn'));
      expect(message, contains('"appKhongCo" không có trong app'));
      expect(message, contains('action "networkRequest"'));
      expect(message, contains('navigate tới "/admin"'));
      expect(message, contains('openRemote cần "id" hợp lệ'));
    });

    test(
      '{{t.khoá}}: cảnh báo thiếu bản dịch, khoá remote.* không cần gốc',
      () {
        final root = _project(
          config: {
            'json': 'langs/{locale}.json',
            'policy': {'routes': <String>[]},
            'strings': {
              'vi': {'file': 'strings/vi.json'},
              'en': {
                'file': 'strings/en.json',
                'envs': ['staging'],
              },
            },
            'slots': {
              'menu': {'file': 'slots/menu.json'},
            },
          },
          files: {
            'langs/vi.json': {
              'menu': {'profile': 'Hồ sơ', 'only_vi': 'Chỉ có tiếng Việt'},
            },
            // Có BOM UTF-8 như file lưu từ một số editor.
            'langs/en.json':
                '\uFEFF${jsonEncode({
                  'menu': {'profile': 'Profile'},
                })}',
            'content/demo/strings/vi.json': {
              'menu.profile': 'Hồ sơ cá nhân',
              'remote.edit': 'Sửa hồ sơ',
            },
            'content/demo/strings/en.json': {'remote.edit': 'Edit profile'},
            'content/demo/slots/menu.json': {
              'type': 'column',
              'children': [
                {'type': 'text', 'data': '{{t.menu.profile}}'},
                {'type': 'text', 'data': '{{t.remote.edit}}'},
                {'type': 'text', 'data': '{{t.menu.only_vi|upper}}'},
              ],
            },
          },
        );
        addTearDown(() => root.deleteSync(recursive: true));
        final project = ContentProject(root, 'demo');

        final staging = buildManifest(project, env: 'staging').warnings;
        expect(staging.where((w) => w.contains('{{t.')), [
          contains('{{t.menu.only_vi}} chưa có bản dịch en (staging)'),
        ]);
        // strings/en chỉ có ở staging: bản prod thiếu remote.edit tiếng Anh.
        final prod = buildManifest(project, env: 'prod').warnings;
        expect(prod.where((w) => w.contains('{{t.')), [
          contains('{{t.remote.edit}} chưa có bản dịch en (prod)'),
          contains('{{t.menu.only_vi}} chưa có bản dịch en (prod)'),
        ]);

        File('${root.path}/content/demo/slots/menu.json').writeAsStringSync(
          jsonEncode({
            'type': 'appRepeat',
            'items': '[]',
            'as': 't',
            'template': {'type': 'text', 'data': 'x'},
          }),
        );
        expect(
          _errorsOf(() => buildManifest(project, env: 'prod')),
          contains('"as": "t" trùng biến dịch'),
        );
      },
    );

    test('fallback_route ngoài policy.routes bị từ chối', () {
      final root = _project();
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/content/demo/content.json');
      final config = jsonDecode(file.readAsStringSync()) as Map;
      ((config['screens'] as Map)['promo'] as Map)['fallback_route'] = '/admin';
      file.writeAsStringSync(jsonEncode(config));
      expect(
        _errorsOf(
          () => buildManifest(ContentProject(root, 'demo'), env: 'prod'),
        ),
        contains('fallback_route "/admin"'),
      );
    });

    test('màn/slot app khoá giữ native phải nhúng appFallback', () {
      final root = _project(
        files: {
          'lib/routes.dart': '''
const lockedTypes = {'appFallback', 'appLoginButton'};
final pages = [
  GetPage(name: '/promo', page: () => const RemoteScreenView(id: 'promo', requiredTypes: RemoteScreenView.keepNative, fallback: PromoView())),
];
final slot = RemoteSlot(id: 'home.notice', requiredTypes: lockedTypes, fallback: Text('x'));
final other = RemoteSlot(id: someId, requiredTypes: {'appX'}, fallback: Text('x'));
''',
        },
      );
      addTearDown(() => root.deleteSync(recursive: true));
      void write(String path, Object json) => File(
        '${root.path}/content/demo/$path',
      ).writeAsStringSync(jsonEncode(json));
      final project = ContentProject(root, 'demo');

      final message = _errorsOf(() => buildManifest(project, env: 'prod'));
      expect(message, contains('screens/promo: thiếu appFallback'));
      expect(message, contains('lib/routes.dart:3'));
      expect(
        message,
        contains('slots/home.notice: thiếu appFallback, appLoginButton'),
      );

      // Nhúng appFallback (không cần khai trong policy.components) thì qua.
      write('screens/promo.json', {
        'type': 'column',
        'children': [
          {'type': 'text', 'data': 'Ưu đãi tháng này'},
          {
            'type': 'expanded',
            'child': {'type': 'appFallback'},
          },
        ],
      });
      final notice = {
        'type': 'column',
        'children': [
          {'type': 'appFallback'},
          {'type': 'appLoginButton'},
          {
            'type': 'filledButton',
            'onPressed': {'actionType': 'back', 'result': 'ok'},
            'child': {'type': 'text', 'data': 'Đóng'},
          },
        ],
      };
      write('slots/notice.json', notice);
      final output = buildManifest(project, env: 'prod');
      expect(
        output.warnings.join('\n'),
        contains('lib/routes.dart:6: không đọc được id/requiredTypes'),
      );

      (notice['children']! as List).add({'type': 'appFallback'});
      write('slots/notice.json', notice);
      expect(
        _errorsOf(() => buildManifest(project, env: 'prod')),
        contains('"appFallback" chỉ dùng một lần'),
      );
    });

    test(
      'khối dữ liệu: endpoint phải có trong policy.api, ghi vào manifest',
      () {
        final root = _project();
        addTearDown(() => root.deleteSync(recursive: true));
        final configFile = File('${root.path}/content/demo/content.json');
        final config = jsonDecode(configFile.readAsStringSync()) as Map;
        void write(String path, Object json) => File(
          '${root.path}/content/demo/$path',
        ).writeAsStringSync(jsonEncode(json));
        final project = ContentProject(root, 'demo');
        final layout = {
          'type': 'appData',
          'endpoint': '12',
          'as': 'res',
          'child': {
            'type': 'column',
            'children': [
              {'type': 'text', 'data': '{{res.total|money}} {{res.at|ngay}}'},
              {
                'type': 'appRepeat',
                'items': '{{res.orders}}',
                'layout': 'grid',
                'template': {'type': 'text', 'data': '{{item.name}}'},
              },
              {
                'type': 'filledButton',
                'child': {'type': 'text', 'data': 'Lưu'},
                'onPressed': {
                  'actionType': 'apiSubmit',
                  'endpoint': '17',
                  'onSuccess': {
                    'actionType': 'toast',
                    'message': '{{response.id}}',
                  },
                },
              },
            ],
          },
        };
        write('screens/promo.json', {
          'type': 'column',
          'children': [
            layout,
            {'type': 'text', 'data': '{{item.name}} {{user.name}}'},
          ],
        });

        final message = _errorsOf(() => buildManifest(project, env: 'prod'));
        expect(
          message,
          contains('endpoint "12" chưa khai báo trong policy.appData'),
        );
        expect(
          message,
          contains('endpoint "17" chưa khai báo trong policy.apiSubmit'),
        );
        expect(message, contains('định dạng "ngay" không có'));
        expect(message, contains('layout "grid" không có'));

        (config['policy'] as Map)['api'] = {
          'read': ['12'],
          'write': ['17'],
        };
        (config['policy'] as Map)['formatters'] = ['ngay'];
        configFile.writeAsStringSync(jsonEncode(config));
        ((layout['child']! as Map)['children'] as List)[1] = {
          'type': 'appRepeat',
          'items': '{{res.orders}}',
          'layout': 'list',
          'template': {'type': 'text', 'data': '{{item.name}}'},
        };
        write('screens/promo.json', {
          'type': 'column',
          'children': [
            layout,
            {'type': 'text', 'data': '{{item.name}} {{user.name}}'},
          ],
        });
        final output = buildManifest(project, env: 'prod');
        expect(output.manifest['api'], {
          'read': ['12'],
          'write': ['17'],
        });
        final warnings = output.warnings.join('\n');
        expect(warnings, contains('{{item.name}} nằm ngoài khối gán "item"'));
        expect(warnings, isNot(contains('{{res.total')));
        expect(warnings, isNot(contains('{{response.id}}')));
      },
    );

    test('nguồn chuỗi easy_localization (JSON lồng nhau)', () {
      final root = _project(
        config: {
          'json': 'assets/langs/{locale}.json',
          'strings': {
            'vi': {'file': 'strings/vi.json'},
          },
        },
        files: {
          'assets/langs/vi.json': {
            'home': {'title': 'Trang chủ', 'hello': 'Chào {name}, có {} đơn'},
          },
          'content/demo/strings/vi.json': {
            'home.title': 'Trang chủ mới',
            'home.hello': 'Xin chào {name}: {} đơn',
          },
        },
      );
      addTearDown(() => root.deleteSync(recursive: true));
      final project = ContentProject(root, 'demo');
      final output = buildManifest(project, env: 'prod');
      expect((output.manifest['strings'] as Map).keys, ['vi']);
      expect(output.warnings, hasLength(1)); // thiếu policy.routes

      File('${root.path}/content/demo/strings/vi.json').writeAsStringSync(
        jsonEncode({'home.khong': 'x', 'home.hello': '{ten} {} {}'}),
      );
      final message = _errorsOf(() => buildManifest(project, env: 'prod'));
      expect(message, contains('"home.khong" không có trong file gốc'));
      expect(message, contains('{ten}'));
      expect(message, contains('nhiều {} hơn'));
    });
  });

  test('rewriteManifest: version tăng, đổi env, thêm kill, bỏ chữ ký', () {
    final next = rewriteManifest(
      {
        'schema': 1,
        'version': 9999999999,
        'env': 'staging',
        'slots': {
          'a': {'sha256': 'x'},
          'b': {'sha256': 'y'},
        },
        'kill': ['a'],
        'signature': {'sig': 'x'},
      },
      env: 'prod',
      addKill: 'slots/b',
      appLt: '1.3.0',
      drop: {'slots/a', 'screens/khong-co'},
    );
    expect((next['slots'] as Map).keys, ['b']);
    expect(next['version'], 10000000000);
    expect(next['env'], 'prod');
    expect(next['kill'], [
      'a',
      {'id': 'slots/b', 'app_lt': '1.3.0'},
    ]);
    expect(next.containsKey('signature'), isFalse);
  });

  test('gen-l10n: ghi đè chuỗi thường, giữ nguyên plural/ngày', () {
    final arb = {
      'homeTitle': 'Trang chủ',
      'greeting': 'Chào {name}',
      '@greeting': {
        'placeholders': {
          'name': {'type': 'String'},
        },
      },
      'items': '{count, plural, other{{count} mục}}',
      '@items': {
        'placeholders': {
          'count': {'type': 'int'},
        },
      },
    };
    final config = L10nConfig(
      arbDir: 'lib/l10n',
      templateArbFile: 'app_vi.arb',
      outputDir: 'lib/l10n/gen',
      outputLocalizationFile: 'app_localizations.dart',
      outputClass: 'AppLocalizations',
    );
    final source = renderL10nOverlay(arb, config);
    expect(
      source,
      contains('class RemoteAppLocalizations extends AppLocalizations'),
    );
    expect(
      source,
      contains(
        "String get homeTitle => _overrides['homeTitle'] ?? _base.homeTitle;",
      ),
    );
    expect(source, contains('String greeting(String name) {'));
    expect(
      source,
      contains('String items(int count) {\n    return _base.items(count);'),
    );
    expect(source, contains("'greeting': <String>['name'],"));
    expect(source, isNot(contains("'items':")));
    expect(config.overlayPath, 'lib/l10n/gen/remote_app_localizations.dart');
  });

  group('publish/promote/kill/rollback qua wrangler giả', () {
    late Directory root;
    late Directory r2;
    late Directory keys;
    late Map<String, String> env;

    Future<ProcessResult> cli(List<String> args) => Process.run('dart', [
      'run',
      'bin/remote_content.dart',
      ...args,
      '--root',
      root.path,
    ], environment: env);

    Map<String, dynamic> stored(String key) =>
        jsonDecode(File('${r2.path}/app-content/$key').readAsStringSync())
            as Map<String, dynamic>;

    setUpAll(() async {
      root = _project();
      r2 = Directory.systemTemp.createTempSync('rc_r2_');
      keys = Directory.systemTemp.createTempSync('rc_keys_');
      final wrangler = File('${r2.path}/wrangler.sh')
        ..writeAsStringSync(r'''
#!/bin/bash
# wrangler giả: r2 object put|get <bucket>/<key> --file F ...
op="$3"; key="$4"; shift 4; file=""
while [[ $# -gt 0 ]]; do case "$1" in --file) file="$2"; shift 2;; *) shift;; esac; done
case "$op" in
  put) mkdir -p "$(dirname "$FAKE_R2/$key")"; cp "$file" "$FAKE_R2/$key"; echo "put $key" >> "$FAKE_R2/log";;
  get) [[ -f "$FAKE_R2/$key" ]] || { echo "NoSuchKey $key" >&2; exit 1; }; cp "$FAKE_R2/$key" "$file";;
esac
''');
      await Process.run('chmod', ['+x', wrangler.path]);
      env = {
        'WRANGLER': wrangler.path,
        'FAKE_R2': r2.path,
        'CONTENT_SIGNING_KEY_FILE': '${keys.path}/demo.key',
        'CONTENT_REQUIRE_SIGNING': '1',
      };
    });

    tearDownAll(() {
      for (final dir in [root, r2, keys]) {
        dir.deleteSync(recursive: true);
      }
    });

    test('luồng đầy đủ, manifest luôn đẩy sau file và được ký', () async {
      var result = await cli(['publish', 'staging']);
      expect(result.exitCode, 78, reason: 'thiếu key mà bắt buộc ký');

      result = await cli(['keygen']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final publicKey = RegExp(
        r'CONTENT_PUBLIC_KEYS=(\S+)',
      ).firstMatch('${result.stdout}')!.group(1)!;
      File(
        '${root.path}/.env',
      ).writeAsStringSync('CONTENT_PUBLIC_KEYS="$publicKey"\n');

      result = await cli(['publish', 'staging']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final log = File('${r2.path}/log').readAsLinesSync();
      // vi.json, notice.json (hai slot dùng chung), promo.json.
      expect(log.where((l) => l.contains('/objects/')), hasLength(3));
      expect(log.last, endsWith('manifests/staging/current.json'));
      expect(
        log.indexWhere((l) => l.contains('/manifests/')),
        greaterThan(log.lastIndexWhere((l) => l.contains('/objects/'))),
      );
      final staging = stored('apps/demo/manifests/staging/current.json');
      final keyList = parsePublicKeys(publicKey);
      expect(await verifyManifestSignature(staging, keyList), isTrue);

      result = await cli([
        'verify',
        '${root.path}/build/content/demo/staging/manifest.json',
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');

      result = await cli(['promote']);
      expect(result.exitCode, 1, reason: 'prod cần --yes khi không tương tác');
      result = await cli(['promote', '--yes']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final prod = stored('apps/demo/manifests/prod/current.json');
      expect(prod['env'], 'prod');
      expect(prod['version'], greaterThan(staging['version'] as int));
      expect((staging['slots'] as Map).keys, contains('staging.only'));
      expect((prod['slots'] as Map).keys, ['home.notice']);
      expect(prod['screens'], staging['screens']);
      expect(await verifyManifestSignature(prod, keyList), isTrue);

      result = await cli([
        'kill',
        'prod',
        'slots/home.notice',
        '1.2.0',
        '--yes',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final killed = stored('apps/demo/manifests/prod/current.json');
      expect(killed['kill'], [
        {'id': 'slots/home.notice', 'app_lt': '1.2.0'},
      ]);
      expect(await verifyManifestSignature(killed, keyList), isTrue);

      result = await cli(['rollback', 'prod', '${prod['version']}', '--yes']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final rolled = stored('apps/demo/manifests/prod/current.json');
      expect(rolled['kill'], isEmpty);
      expect(rolled['version'], greaterThan(killed['version'] as int));

      // Publish lại ngay trong cùng giây vẫn có version lớn hơn bản đang chạy.
      result = await cli(['publish', 'staging']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final republished = stored('apps/demo/manifests/staging/current.json');
      expect(republished['version'], greaterThan(staging['version'] as int));

      result = await cli(['status', 'prod', '--json']);
      expect(result.exitCode, 0);
      final status = jsonDecode('${result.stdout}') as Map<String, dynamic>;
      expect(status['version'], rolled['version']);

      result = await cli(['rollback', 'prod', '123']);
      expect(result.exitCode, isNonZero);
      expect('${result.stderr}', contains('NoSuchKey'));
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}

class _FakeR2 extends R2Client {
  _FakeR2(Directory root)
    : super(bucket: 'b', command: const ['false'], workingDirectory: root.path);

  final files = <String, String>{};
  List<String> get keys => files.keys.toList();

  @override
  Future<void> put(String key, File file, String cacheControl) async {
    files[key] = file.readAsStringSync();
  }

  @override
  Future<void> get(String key, File file) async {
    throw const CliException('NoSuchKey', 1);
  }
}
