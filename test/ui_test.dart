import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:remote_content/remote_content.dart';

import 'helpers.dart';

final _host = RemoteHost(
  allowedRoutes: const {'/orders', '/create-order'},
  allowedUrlHosts: const {'example.com'},
  translate: (key) => key == 'app.title' ? 'Ứng dụng' : key,
  actions: {
    'selectTab': (context, args) => _selectedTabs.add('${args['tab']}'),
    'submitForm': (context, args) => _submitted.add(RemoteForm.values(context)),
  },
  components: {
    'appGreeting': (context, props) => Text('Native ${props['name']}'),
  },
  isLoggedIn: () => _loggedIn,
  loginRoute: '/login',
  onLoginRequired: _loginReturns.add,
  globalData: () => {'user.name': 'An'},
);

final _selectedTabs = <String>[];
final _submitted = <Map<String, dynamic>>[];
final _loginReturns = <String>[];
var _loggedIn = false;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    RemoteContent.host = _host;
    await StacEngine().init();
  });

  setUp(() {
    RemoteContent.host = _host;
    _selectedTabs.clear();
    _submitted.clear();
    _loginReturns.clear();
    _loggedIn = false;
  });

  group('StacEngine.validate', () {
    final engine = StacEngine();
    setUpAll(engine.init);

    test('nhận JSON mẫu, thành phần native của app và appBar của Stac', () {
      expect(engine.validate(readFixture('notice.json')), isTrue);
      expect(engine.validate(readFixture('promo.json')), isTrue);
      expect(
        engine.validate({
          'type': 'column',
          'children': [
            {'type': 'appGreeting', 'name': 'An'},
            {
              'type': 'inkWell',
              'onTap': {'actionType': 'selectTab', 'tab': 'account'},
              'child': {'type': 'text', 'data': 'x'},
            },
          ],
        }),
        isTrue,
      );
    });

    test('appFallback tối đa một lần; back và validateForm được phép', () {
      Map<String, dynamic> column(List<Object> children) => {
        'type': 'column',
        'children': children,
      };
      const fallback = {'type': 'appFallback'};
      expect(engine.validate(column([fallback])), isTrue);
      expect(engine.validate(column([fallback, fallback])), isFalse);
      expect(
        engine.validate({
          'type': 'filledButton',
          'onPressed': {
            'actionType': 'validateForm',
            'isValid': {'actionType': 'back', 'resultFromForm': 'code'},
          },
          'child': {'type': 'text', 'data': 'x'},
        }),
        isTrue,
      );
      expect(
        engine.validate({
          'type': 'filledButton',
          'onPressed': {'actionType': 'getFormValue', 'id': 'code'},
          'child': {'type': 'text', 'data': 'x'},
        }),
        isFalse,
      );
    });

    test('chặn widget gọi mạng, action lạ, thành phần app không có', () {
      expect(engine.validate({'type': 'networkWidget'}), isFalse);
      expect(
        engine.validate({
          'type': 'inkWell',
          'onTap': {'actionType': 'networkRequest'},
          'child': {'type': 'text', 'data': 'x'},
        }),
        isFalse,
      );
      expect(engine.validate({'type': 'khongCoWidgetNay'}), isFalse);
      expect(
        engine.validate({
          'type': 'column',
          'children': [
            {'type': 'appKhongCo'},
          ],
        }),
        isFalse,
      );
    });
  });

  group('RemoteActionPolicy', () {
    test('route trong host hoặc /remote/<id> hợp lệ', () {
      expect(RemoteActionPolicy.isAllowedRoute('/create-order'), isTrue);
      expect(RemoteActionPolicy.isAllowedRoute('/remote/promo'), isTrue);
      expect(RemoteActionPolicy.isAllowedRoute('/remote/../auth'), isFalse);
      expect(RemoteActionPolicy.isAllowedRoute('/remote/'), isFalse);
      expect(RemoteActionPolicy.isAllowedRoute('/login'), isFalse);
    });

    test('URL chỉ https và host cho phép (kể cả subdomain)', () {
      expect(
        RemoteActionPolicy.isAllowedUrl(Uri.parse('https://a.example.com/x')),
        isTrue,
      );
      expect(
        RemoteActionPolicy.isAllowedUrl(Uri.parse('http://example.com')),
        isFalse,
      );
      expect(
        RemoteActionPolicy.isAllowedUrl(Uri.parse('https://evil-example.com')),
        isFalse,
      );
    });

    test('action của app được cho phép', () {
      expect(RemoteActions.isAllowed('selectTab'), isTrue);
      expect(RemoteActions.isAllowed('navigate'), isTrue);
      expect(RemoteActions.isAllowed('multiAction'), isTrue);
      expect(RemoteActions.isAllowed('networkRequest'), isFalse);
    });
  });

  test('RemoteDeepLink.screenId', () {
    expect(
      RemoteDeepLink.screenId(Uri.parse('https://x.com/r/promo')),
      'promo',
    );
    expect(RemoteDeepLink.screenId(Uri.parse('https://x.com/r/..')), isNull);
    expect(RemoteDeepLink.screenId(Uri.parse('https://x.com/p/promo')), isNull);
  });

  group('Với ContentRepository', () {
    late Directory tempDir;
    late FakeWorker worker;
    late ContentRepository repo;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('remote_ui_test');
      worker = FakeWorker();
      final promoSha = worker.add(readFixture('promo.json'));
      final noticeSha = worker.add(readFixture('notice.json'));
      final loginSha = worker.add({
        'type': 'column',
        'children': [
          {'type': 'appGreeting', 'name': '{{user.name}}'},
          {'type': 'text', 'data': 'Bố cục mới'},
        ],
      });
      worker.manifest = manifestJson(
        version: 1,
        slots: {
          'home.notice': {'sha256': noticeSha},
          'login': {'sha256': loginSha},
        },
        screens: {
          'promo': {'sha256': promoSha, 'auth': false},
          'locked': {'sha256': promoSha},
          'gone': {
            'sha256': promoSha,
            'auth': false,
            'fallback_route': '/create-order',
          },
          'gone-bad': {
            'sha256': promoSha,
            'auth': false,
            'fallback_route': '/login',
          },
        },
        kill: ['screens/gone', 'screens/gone-bad'],
      );
      repo = (await RemoteContent.init(
        config: ContentConfig(
          baseUrl: Uri.parse('https://content.test/'),
          appId: 'demo',
          defaultEnv: ContentEnv.prod,
          appVersion: '1.0.0',
        ),
        host: _host,
        store: ContentStore(tempDir),
        envOverrideStore: MemoryEnvOverrideStore('staging'),
        httpClient: worker.client(),
      ))!;
      await repo.refresh(force: true);
    });

    tearDown(() async {
      Get.reset();
      await tempDir.delete(recursive: true);
    });

    var version = 10;
    Future<void> publish(
      WidgetTester tester, {
      Map<String, Object> slots = const {},
      Map<String, Object> screens = const {},
      Map<String, Map<String, String>> strings = const {},
    }) async {
      version++;
      worker
        ..manifest = manifestJson(
          version: version,
          strings: {
            for (final MapEntry(:key, :value) in strings.entries)
              key: {'sha256': worker.add(value)},
          },
          slots: {
            for (final MapEntry(:key, :value) in slots.entries)
              key: {'sha256': worker.add(value)},
          },
          screens: {
            for (final MapEntry(:key, :value) in screens.entries)
              key: {'sha256': worker.add(value), 'auth': false},
          },
        )
        ..etag = '"v$version"';
      await tester.runAsync(() => repo.refresh(force: true));
    }

    Map<String, Object> bannerAround(String text) => {
      'type': 'column',
      'children': [
        {'type': 'text', 'data': text},
        {
          'type': 'expanded',
          'child': {'type': 'appFallback'},
        },
      ],
    };

    testWidgets('RemoteSlot render {{...}} từ data + globalData', (
      tester,
    ) async {
      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(
            body: RemoteSlot(
              id: 'home.notice',
              fallback: Text('fallback'),
              data: {'summary.count': 3},
            ),
          ),
        ),
      );
      expect(find.text('Chào An'), findsOneWidget);
      expect(find.text('Hôm nay có 3 đơn mới.'), findsOneWidget);
      expect(find.text('fallback'), findsNothing);
    });

    testWidgets('{{t.khoá}}: bản dịch app, rồi chuỗi từ xa theo ngôn ngữ', (
      tester,
    ) async {
      await publish(
        tester,
        strings: {
          'vi': {'remote.hi': 'Xin chào'},
          'en': {'remote.hi': 'Hello'},
        },
        slots: {
          'greet': {
            'type': 'column',
            'children': [
              {'type': 'text', 'data': '{{t.remote.hi}}'},
              {'type': 'text', 'data': '{{t.app.title|upper}}'},
              {'type': 'text', 'data': '{{t.khong.co}}'},
            ],
          },
        },
      );
      Widget app(String language) => Directionality(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: Locale(language),
          delegates: const [DefaultWidgetsLocalizations.delegate],
          child: const RemoteSlot(id: 'greet', fallback: Text('native')),
        ),
      );

      await tester.pumpWidget(app('vi'));
      await tester.pump();
      expect(find.text('Xin chào'), findsOneWidget);
      expect(find.text('ỨNG DỤNG'), findsOneWidget);
      // Không có bản dịch: hiện khoá để dễ thấy khi QA.
      expect(find.text('khong.co'), findsOneWidget);

      // Đổi ngôn ngữ: slot vẽ lại với chuỗi của ngôn ngữ mới.
      await tester.pumpWidget(app('en'));
      await tester.pump();
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text('Xin chào'), findsNothing);
    });

    testWidgets('RemoteSlot: thiếu requiredTypes thì dùng fallback', (
      tester,
    ) async {
      Widget slot(Set<String> required) => GetMaterialApp(
        home: Scaffold(
          body: RemoteSlot(
            id: 'login',
            fallback: const Text('native login'),
            requiredTypes: required,
            wrapRemote: (remote) =>
                Container(key: const Key('wrap'), child: remote),
          ),
        ),
      );
      await tester.pumpWidget(slot({'appGreeting'}));
      expect(find.text('Native An'), findsOneWidget);
      expect(find.byKey(const Key('wrap')), findsOneWidget);

      await tester.pumpWidget(slot({'appGreeting', 'appLoginButton'}));
      expect(find.text('native login'), findsOneWidget);
    });

    testWidgets('màn từ xa qua route với {{user.*}} và {{param.*}}', (
      tester,
    ) async {
      await tester.pumpWidget(
        GetMaterialApp(
          initialRoute: '/home',
          getPages: [
            GetPage(name: '/home', page: () => const Text('home')),
            GetPage(name: '/login', page: () => const Text('login')),
            RemoteRoutes.page(),
          ],
        ),
      );
      unawaited(RemoteRoutes.open('promo', parameters: {'code': 'A1'}));
      await tester.pumpAndSettle();
      expect(find.text('Chào An'), findsOneWidget);
      expect(find.text('Mã ưu đãi: A1'), findsOneWidget);

      unawaited(RemoteRoutes.open('locked'));
      await tester.pumpAndSettle();
      expect(find.text('login'), findsOneWidget);
    });

    testWidgets('không có màn từ xa thì dùng fallback hoặc trang báo', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: RemoteScreenView(id: 'khong-co', fallback: Text('native')),
        ),
      );
      expect(find.text('native'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(home: RemoteScreenView(id: 'gone')),
      );
      expect(find.byType(RemoteScreenUnavailableView), findsOneWidget);
      expect(find.text('Nội dung chưa sẵn sàng'), findsOneWidget);
    });

    test('middleware: auth theo manifest, fallback_route trong host', () {
      final middleware = RemoteScreenMiddleware();
      String? redirectFor(String id) {
        Get.parameters = {'id': id};
        return middleware.redirect(RemoteRoutes.remote(id))?.name;
      }

      expect(redirectFor('promo'), isNull);
      expect(redirectFor('locked'), '/login');
      expect(redirectFor('khong-co'), '/login');
      expect(redirectFor('gone'), '/create-order');
      // fallback_route không nằm trong allowedRoutes thì không chuyển.
      expect(redirectFor('gone-bad'), isNull);

      expect(_loginReturns, ['/remote/locked', '/remote/khong-co']);

      _loggedIn = true;
      expect(redirectFor('locked'), isNull);
    });

    testWidgets('action của app chạy khi chạm', (tester) async {
      final sha = worker.add({
        'type': 'inkWell',
        'onTap': {'actionType': 'selectTab', 'tab': 'account'},
        'child': {'type': 'text', 'data': 'Tới tài khoản'},
      });
      worker
        ..manifest = manifestJson(
          version: 2,
          slots: {
            'tab': {'sha256': sha},
          },
        )
        ..etag = '"v2"';
      await tester.runAsync(() => repo.refresh(force: true));
      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(
            body: RemoteSlot(id: 'tab', fallback: Text('fallback')),
          ),
        ),
      );
      await tester.tap(find.text('Tới tài khoản'));
      // inkWell của Stac luôn gắn onDoubleTap nên onTap chạy sau kDoubleTapTimeout.
      await tester.pump(const Duration(milliseconds: 400));
      expect(_selectedTabs, ['account']);
    });

    testWidgets('appFallback nhúng màn native; keepNative chặn layout thay '
        'hẳn', (tester) async {
      await publish(
        tester,
        screens: {
          'scan': bannerAround('Mẹo quét'),
          'scan-replace': {
            'type': 'center',
            'child': {'type': 'text', 'data': 'Thay hẳn'},
          },
        },
      );
      Widget screen(String id, Set<String> required) => MaterialApp(
        home: RemoteScreenView(
          key: ValueKey('$id$required'),
          id: id,
          requiredTypes: required,
          fallback: Scaffold(
            appBar: AppBar(title: const Text('Quét')),
            body: const Text('camera'),
          ),
        ),
      );

      await tester.pumpWidget(screen('scan', RemoteScreenView.keepNative));
      expect(find.text('Mẹo quét'), findsOneWidget);
      expect(find.text('camera'), findsOneWidget);
      // Không thêm AppBar thứ hai quanh màn native.
      expect(find.byType(AppBar), findsOneWidget);

      await tester.pumpWidget(
        screen('scan-replace', RemoteScreenView.keepNative),
      );
      expect(find.text('Thay hẳn'), findsNothing);
      expect(find.text('camera'), findsOneWidget);

      await tester.pumpWidget(screen('scan-replace', const {}));
      expect(find.text('Thay hẳn'), findsOneWidget);
    });

    testWidgets('appFallback giữ state của màn native khi nội dung đổi', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: RemoteScreenView(
            id: 'counter',
            requiredTypes: RemoteScreenView.keepNative,
            fallback: _Counter(),
          ),
        ),
      );
      await tester.tap(find.text('0'));
      await tester.pump();
      expect(find.text('1'), findsOneWidget);

      await publish(tester, screens: {'counter': bannerAround('Banner')});
      await tester.pump();
      expect(find.text('Banner'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('RemoteSlot: appFallback nhúng widget native', (tester) async {
      await publish(tester, slots: {'card': bannerAround('Tiêu đề')});
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: RemoteSlot(
              id: 'card',
              requiredTypes: remoteKeepNative,
              fallback: Text('thẻ native'),
            ),
          ),
        ),
      );
      expect(find.text('Tiêu đề'), findsOneWidget);
      expect(find.text('thẻ native'), findsOneWidget);
    });

    testWidgets('back trả kết quả; resultFromForm chạy khi form hợp lệ', (
      tester,
    ) async {
      Map<String, Object> button(String label, Map<String, Object> action) => {
        'type': 'filledButton',
        'onPressed': action,
        'child': {'type': 'text', 'data': label},
      };
      await publish(
        tester,
        screens: {
          'pick': {
            'type': 'form',
            'child': {
              'type': 'column',
              'children': [
                {
                  'type': 'textFormField',
                  'id': 'code',
                  'validatorRules': [
                    {
                      'rule': 'isLength',
                      'options': {'min': 1},
                      'message': 'Nhập mã',
                    },
                  ],
                },
                button('Chọn A1', {'actionType': 'back', 'result': 'A1'}),
                button('Dùng mã', {
                  'actionType': 'back',
                  'resultFromForm': 'code',
                  'validate': true,
                }),
              ],
            },
          },
        },
      );
      await tester.pumpWidget(
        GetMaterialApp(
          initialRoute: '/home',
          getPages: [
            GetPage(name: '/home', page: () => const Text('home')),
            RemoteRoutes.page(),
          ],
        ),
      );

      var result = RemoteRoutes.open<String>('pick');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chọn A1'));
      await tester.pumpAndSettle();
      expect(await result, 'A1');
      expect(find.text('home'), findsOneWidget);

      result = RemoteRoutes.open<String>('pick', preventDuplicates: false);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dùng mã'));
      await tester.pumpAndSettle();
      expect(find.text('Nhập mã'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'XYZ');
      await tester.tap(find.text('Dùng mã'));
      await tester.pumpAndSettle();
      expect(await result, 'XYZ');
    });

    testWidgets('action của app đọc form; validate: true chặn form lỗi', (
      tester,
    ) async {
      await publish(
        tester,
        slots: {
          'signup': {
            'type': 'form',
            'child': {
              'type': 'column',
              'children': [
                {
                  'type': 'textFormField',
                  'id': 'email',
                  'validatorRules': [
                    {'rule': 'isEmail', 'message': 'Email sai'},
                  ],
                },
                {
                  'type': 'filledButton',
                  'onPressed': {'actionType': 'submitForm', 'validate': true},
                  'child': {'type': 'text', 'data': 'Gửi'},
                },
              ],
            },
          },
        },
      );
      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(
            body: RemoteSlot(id: 'signup', fallback: Text('native')),
          ),
        ),
      );
      await tester.enterText(find.byType(TextFormField), 'sai');
      await tester.tap(find.text('Gửi'));
      await tester.pump();
      expect(_submitted, isEmpty);
      expect(find.text('Email sai'), findsOneWidget);

      await tester.enterText(find.byType(TextFormField), 'an@example.com');
      await tester.tap(find.text('Gửi'));
      await tester.pump();
      expect(_submitted, [
        {'email': 'an@example.com'},
      ]);
    });

    testWidgets('ContentEnvTapSwitch: chạm 10 lần, xác nhận thì đổi env', (
      tester,
    ) async {
      expect(repo.env.value, ContentEnv.staging);
      expect(contentEnvSuffix(), ' · STAGING v1');
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: ContentEnvBanner(
              child: ContentEnvTapSwitch(
                child: Text('v1.0.0${contentEnvSuffix()}'),
              ),
            ),
          ),
        ),
      );
      expect(find.text('STAGING'), findsNothing); // Banner vẽ bằng painter
      expect(
        find.byWidgetPredicate((w) => w is Banner && w.message == 'STAGING'),
        findsOneWidget,
      );
      for (var i = 0; i < 10; i++) {
        await tester.tap(find.textContaining('v1.0.0'));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('PROD'), findsOneWidget);
      await tester.tap(find.text('Xác nhận'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle(const Duration(seconds: 4));
      expect(repo.env.value, ContentEnv.prod);
      expect(contentEnvSuffix(), '');
    });
  });
}

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  var _count = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () => setState(() => _count++),
        child: Text('$_count'),
      ),
    ),
  );
}
