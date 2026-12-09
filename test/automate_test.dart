@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_content/cli.dart';

/// Repo app giả trong thư mục tạm.
Directory _app(Map<String, String> files) {
  final root = Directory.systemTemp.createTempSync('rc_auto_');
  addTearDown(() => root.deleteSync(recursive: true));
  for (final MapEntry(key: path, value: content) in files.entries) {
    File('${root.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }
  return root;
}

const _pubspec = '''
name: demo_app
environment:
  sdk: ^3.11.1

dependencies:
  flutter:
    sdk: flutter
  get: ^4.7.2
  easy_localization: ^3.0.8
  flutter_dotenv: ^6.0.0
  package_info_plus: ^8.0.2

flutter:
  assets:
    - .env
''';

const _screens = '''
class HomeScreen {
  static const routeName = '/home';
}
class ScanScreen {
  static const String routeName = "/scan";
}
class ChatScreen {
  static final String routeName = '/chat-screen';
}
class RootApp {
  static const routeName = '/root';
}
class Paths {
  static const base = '/shop';
  static const detail = base + '/detail';
}
''';

const _pages = r'''
import 'package:get/get.dart';
import 'screens.dart';

class AppPages {
  static List<GetPage> pages = [
    GetPage(name: '/splash', page: () => const SplashScreen()),
    GetPage(name: HomeScreen.routeName, page: () => const HomeScreen()),
    GetPage(name: HomeScreen.routeName, page: () => const HomeScreen()),
    GetPage(
      name: "${ScanScreen.routeName}/:type",
      page: () => ScanView(type: Get.parameters['type'] ?? ''),
    ),
    GetPage(name: ChatScreen.routeName, page: () => const ChatScreen()),
    GetPage(name: Paths.detail, page: () => const DetailScreen()),
    GetPage(
      name: RootApp.routeName,
      page: () => const RootApp(),
      // middlewares: [AuthMiddleware()],
      children: [
        GetPage(
          name: '/place',
          page: () => const PlaceScreen(), // trailing, comment
        ),
      ],
    ),
    GetPage(
      name: '/edit',
      page: () {
        return const EditScreen();
      },
    ),
  ];
}
''';

const _appSource = '''
import 'package:get/get.dart';

final app = GetMaterialApp(
  unknownRoute: GetPage(name: '/unknown', page: () => const NotFound()),
);
''';

const _main = '''
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

import 'app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    EasyLocalization(
      supportedLocales: const [Locale('vi')],
      path: 'resources/langs',
      fallbackLocale: const Locale('vi'),
      child: const MyApp(),
    ),
  );
}
''';

void main() {
  group('DartSource', () {
    test('splitArgs bỏ comment ở đầu và cuối tham số', () {
      const src = '''f(
  a: 1,
  // b: 2,
  c: [3], // note
  /* x */ d: g(4, 5)
)''';
      final call = DartSource.findCalls(src, RegExp(r'\bf\(')).single;
      expect(call.args.map((a) => a.name), ['a', 'c', 'd']);
      expect(call.arg('c')!.value(src), '[3]');
      expect(call.arg('d')!.value(src), 'g(4, 5)');
    });

    test('addImport giữ thứ tự dart: → package: (abc) → tương đối', () {
      const src = '''
import 'dart:io';

import 'package:alpha/a.dart';
import 'package:zeta/z.dart';

import 'local.dart';

void main() {}
''';
      final out = DartSource.addImport(src, 'package:mid/m.dart');
      expect(
        out.indexOf('package:alpha'),
        lessThan(out.indexOf('package:mid')),
      );
      expect(out.indexOf('package:mid'), lessThan(out.indexOf('package:zeta')));
      expect(DartSource.addImport(out, 'package:mid/m.dart'), out);

      const relativeOnly = "import 'dart:io';\nimport 'a.dart';\n";
      final added = DartSource.addImport(relativeOnly, 'package:x/x.dart');
      expect(added.indexOf('package:x'), lessThan(added.indexOf("'a.dart'")));
    });
  });

  group('ConstIndex', () {
    test('đọc const, final, nội suy và nối chuỗi', () {
      final root = _app({'lib/screens.dart': _screens});
      final index = ConstIndex.scan(Directory('${root.path}/lib'));
      expect(index.resolve('HomeScreen.routeName'), '/home');
      expect(index.resolve('ChatScreen.routeName'), '/chat-screen');
      expect(index.resolve(r'"${ScanScreen.routeName}/:type"'), '/scan/:type');
      expect(index.resolve(r"'$x/y'"), isNull);
      expect(index.resolve('Paths.detail'), '/shop/detail');
      expect(index.resolve("r'/raw\$'"), r'/raw$');
      expect(index.resolve("'a' 'b'"), isNull);
      expect(index.resolve('Unknown.name'), isNull);
    });
  });

  group('screen id', () {
    test('luôn hợp lệ, kể cả biểu thức lạ', () {
      final valid = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');
      for (final expr in [
        r'"${ScanScreen.routeName}/:scanType"',
        "'/'",
        '?',
        'Routes.${'x' * 100}',
      ]) {
        expect(screenIdFromExpr(expr), matches(valid), reason: expr);
      }
      expect(screenIdFromPath('/shop-mall/:id/detail'), 'shop-mall.detail');
      expect(screenIdFromPath('/'), 'home');
      expect(screenIdFromPath('/${'a' * 80}'), hasLength(64));
    });
  });

  group('wrap-routes', () {
    late Directory root;
    late WrapResult result;
    RouteInfo route(String id) => result.routes.firstWhere((r) => r.id == id);

    setUp(() {
      root = _app({
        'pubspec.yaml': _pubspec,
        'lib/screens.dart': _screens,
        'lib/pages.dart': _pages,
        'lib/app.dart': _appSource,
      });
      result = analyzeRoutes(root, findRouteFiles(root));
    });

    test('phân loại route', () {
      expect(route('splash').status, RouteStatus.skipped);
      expect(route('unknown').status, RouteStatus.skipped);
      expect(route('unknown').reason, contains('unknownRoute'));
      expect(route('root').status, RouteStatus.skipped);
      expect(route('home').status, RouteStatus.wrap);
      expect(route('scan').path, '/scan/:type');
      expect(route('chat-screen').status, RouteStatus.wrap);
      expect(route('shop.detail').status, RouteStatus.wrap);
      expect(route('edit').status, RouteStatus.unsupported);
    });

    test('route con ghép đường dẫn cha, không bị bỏ qua theo cha', () {
      final place = route('root.place');
      expect(place.path, '/root/place');
      expect(place.status, RouteStatus.wrap);
    });

    test('route khai báo trùng dùng chung id', () {
      final homes = result.routes.where((r) => r.path == '/home').toList();
      expect(homes, hasLength(2));
      expect(homes.map((r) => r.id).toSet(), {'home'});
      expect(homes.last.reason, contains('trùng'));
    });

    test('ghi: bọc page, thêm RemoteRoutes.page() và import', () {
      final pages = result.fileEdits.entries
          .firstWhere((e) => e.key.path.endsWith('pages.dart'))
          .value;
      expect(
        pages,
        contains(
          "page: () => const RemoteScreenView(id: 'home', fallback: HomeScreen())",
        ),
      );
      expect(
        pages,
        contains(
          "page: () => RemoteScreenView(id: 'scan', fallback: "
          "ScanView(type: Get.parameters['type'] ?? ''))",
        ),
      );
      expect(
        pages,
        contains(
          "RemoteScreenView(id: 'root.place', fallback: PlaceScreen()), "
          '// trailing, comment',
        ),
      );
      expect(pages, contains('const SplashScreen()),'));
      expect(pages, contains('RemoteRoutes.page(),\n  ];'));
      expect(
        pages,
        contains("import 'package:remote_content/remote_content.dart';"),
      );
      expect(
        result.fileEdits.keys.any((f) => f.path.endsWith('app.dart')),
        isFalse,
      );
      expect(result.listInsertions, hasLength(1));

      // Chạy lại trên kết quả: không đổi gì nữa.
      File('${root.path}/lib/pages.dart').writeAsStringSync(pages);
      final again = analyzeRoutes(root, findRouteFiles(root));
      expect(again.fileEdits, isEmpty);
      expect(
        again.routes.where((r) => r.status == RouteStatus.wrapped),
        hasLength(6),
      );
    });

    test('--include bọc cả màn hệ thống', () {
      final included = analyzeRoutes(
        root,
        findRouteFiles(root),
        include: {'splash'},
      );
      expect(
        included.routes.firstWhere((r) => r.id == 'splash').status,
        RouteStatus.wrap,
      );
    });
  });

  group('màn có chức năng native', () {
    late Directory root;
    late WrapResult result;
    RouteInfo route(String id) => result.routes.firstWhere((r) => r.id == id);

    setUp(() {
      root = _app({
        'pubspec.yaml': _pubspec,
        'lib/modules/scan/views/scan_view.dart': '''
class ScanView extends GetView<ScanController> {
  const ScanView({super.key});
  Widget build(BuildContext context) => MobileScanner(onDetect: controller.found);
}
''',
        'lib/modules/scan/controllers/scan_controller.dart': '''
class ScanController extends GetxController {
  void found(String code) => Get.back(result: code);
}
''',
        'lib/modules/account/views/account_view.dart': '''
class AccountView extends StatelessWidget {
  const AccountView({super.key});
  Widget build(BuildContext context) => const _NameField();
}
class _NameField extends StatelessWidget {
  const _NameField();
  Widget build(BuildContext context) => TextField();
}
''',
        'lib/modules/account/views/contact_view.dart': '''
// Màn tĩnh cạnh AccountView: không bị tính lây chức năng của màn bên cạnh.
class ContactView extends StatelessWidget {
  const ContactView({super.key});
  Widget build(BuildContext context) => const Text('Hotline'); // TextField
}
''',
        'lib/modules/pick/pick_view.dart': '''
class PickView extends StatelessWidget {
  const PickView({super.key});
  Widget build(BuildContext context) => const Text('Chọn');
}
''',
        'lib/caller.dart': '''
Future<void> open() async {
  final code = await Get.toNamed('/pick');
  Get.toNamed('/contact').then((_) {});
}
''',
        'lib/pages.dart': '''
final pages = [
  GetPage(name: '/scan', page: () => const ScanView()),
  GetPage(name: '/account', page: () => const AccountView()),
  GetPage(name: '/contact', page: () => const ContactView()),
  GetPage(name: '/pick', page: () => const PickView()),
  GetPage(
    name: '/old',
    page: () => const RemoteScreenView(id: 'old', fallback: ScanView()),
  ),
  GetPage(
    name: '/kept',
    page: () => const RemoteScreenView(
      id: 'kept',
      requiredTypes: RemoteScreenView.keepNative,
      fallback: ScanView(),
    ),
  ),
];
''',
      });
      result = analyzeRoutes(root, findRouteFiles(root));
    });

    test('đánh dấu lý do, màn tĩnh không bị khoá', () {
      expect(route('scan').risks, [
        'camera/quét mã',
        'trả kết quả',
        'dữ liệu động (controller/API)',
      ]);
      expect(route('account').risks, ['nhập liệu']);
      expect(route('pick').risks, ['nơi mở chờ kết quả']);
      expect(route('contact').risks, ['nơi mở chờ kết quả']);
      expect(route('kept').status, RouteStatus.wrapped);
      expect(route('old').status, RouteStatus.lock);
    });

    test('ghi requiredTypes cho màn có chức năng, chạy lại không đổi', () {
      final pages = result.fileEdits.values.single;
      expect(
        pages,
        contains(
          "const RemoteScreenView(id: 'scan', requiredTypes: "
          'RemoteScreenView.keepNative, fallback: ScanView())',
        ),
      );
      expect(
        pages,
        contains(
          "RemoteScreenView(id: 'old', requiredTypes: "
          'RemoteScreenView.keepNative, fallback: ScanView())',
        ),
      );
      File('${root.path}/lib/pages.dart').writeAsStringSync(pages);
      final again = analyzeRoutes(root, findRouteFiles(root));
      expect(again.fileEdits, isEmpty);
      expect(again.routes.map((r) => r.status).toSet(), {RouteStatus.wrapped});
      expect(
        scanLayoutRequirements(root).keys,
        containsAll(['screens/scan', 'screens/old', 'screens/kept']),
      );
    });

    test('--replaceable bỏ khoá', () {
      final open = analyzeRoutes(
        root,
        findRouteFiles(root),
        replaceable: {'scan'},
      );
      expect(open.routes.firstWhere((r) => r.id == 'scan').risks, isEmpty);
    });

    test('routeMatches hiểu tham số đường dẫn', () {
      expect(routeMatches('/scan/:type', '/scan/qr'), isTrue);
      expect(routeMatches('/scan/:type', '/scan/qr?x=1'), isTrue);
      expect(routeMatches('/scan', '/scanner'), isFalse);
    });
  });

  group('init', () {
    test('lên kế hoạch cho app easy_localization', () {
      final root = _app({
        'pubspec.yaml': _pubspec,
        '.env': 'API_URL=https://example.invalid\n',
        'lib/main.dart': _main,
        'lib/screens.dart': _screens,
        'lib/pages.dart': _pages,
        'resources/langs/vi.json': '{"hello": "Xin chào"}',
      });
      final package = Directory.current.absolute;
      final plan = planInit(root, package: package, appId: 'demo');
      String content(String suffix) =>
          plan.changes.lastWhere((c) => c.file.path.endsWith(suffix)).content;

      expect(plan.app.l10n, L10nMode.easyLocalization);
      expect(plan.app.stringsSourceValue, 'resources/langs/{locale}.json');

      final pubspec = content('pubspec.yaml');
      expect(pubspec, contains('sdk: ^3.12.0'));
      expect(pubspec, contains('  remote_content:\n    path: '));
      expect(plan.notes.join(), contains('prefer_initializing_formals'));

      final main = content('lib/main.dart');
      expect(
        main.indexOf('await initRemoteContent();'),
        lessThan(main.indexOf('runApp(')),
      );
      expect(main, contains('assetLoader: const RemoteAssetLoader(),'));
      expect(
        main,
        contains("import 'package:demo_app/remote/remote_host.dart';"),
      );

      final host = content('lib/remote/remote_host.dart');
      expect(host, contains("const remoteContentAppId = 'demo';"));
      expect(host, contains('class RemoteAssetLoader'));
      expect(host, contains("// '/home',"));

      final config = content('content/demo/content.json');
      expect(config, contains('"json": "resources/langs/{locale}.json"'));

      final env = content('.env');
      expect(env, startsWith('API_URL=https://example.invalid\n'));
      expect(env, contains('CONTENT_APP_ID=demo'));
    });

    test('nâng SDK chỉ trong khối environment:', () {
      final root = _app({
        'pubspec.yaml': _pubspec
            .replaceFirst('environment:\n  sdk: ^3.11.1\n', '')
            .replaceFirst(
              'flutter:\n  assets',
              'environment:\n  # comment\n  sdk: ">=3.0.0 <4.0.0"\n\nflutter:\n  assets',
            ),
      });
      final plan = planInit(root, package: Directory.current.absolute);
      final pubspec = plan.current(File('${root.path}/pubspec.yaml'));
      expect(pubspec, contains('  flutter:\n    sdk: flutter\n'));
      expect(pubspec, contains('  # comment\n  sdk: ^3.12.0\n'));
    });

    test('đường dẫn package: tương đối, tuyệt đối khi khác gốc', () {
      expect(relativeDir('/a/b/app', '/a/pkg'), '../../pkg');
      expect(relativeDir('/private/tmp/app', '/Users/me/pkg'), '/Users/me/pkg');
    });
  });
}
