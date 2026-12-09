import 'dart:io';

import '../project.dart';
import '../signing.dart';
import 'app_info.dart';
import 'dart_source.dart';
import 'init.dart';
import 'wrap_routes.dart';

/// `remote_content doctor [--app ID]`: kiểm mức sẵn sàng của app (chỉ đọc).
Future<int> runDoctor(CliArgs args) async {
  final root = Directory(args['root'] ?? Directory.current.path).absolute;
  final app = AppInfo.read(root);
  final appId = args['app'] ?? _contentAppId(root) ?? app.defaultAppId;
  var problems = 0;

  void check(bool ok, String label, [String? fix]) {
    stdout.writeln('${ok ? '✓' : '✗'} $label');
    if (!ok) {
      problems++;
      if (fix != null) {
        stdout.writeln('    → $fix');
      }
    }
  }

  void info(String label) => stdout.writeln('• $label');

  stdout.writeln(
    'App ${app.packageName} (${root.path}) — mã nội dung "$appId"\n',
  );

  check(app.has('get'), 'Dùng GetX', 'package cần GetX (GetPage, Obx)');
  check(
    app.sdkOk,
    'Dart SDK ≥ 3.12 (hiện ${app.sdkConstraint})',
    'Stac cần ^3.12: init sẽ nâng environment.sdk',
  );
  check(
    app.has('remote_content'),
    'pubspec có remote_content',
    'dart run remote_content init --root ${root.path} --write',
  );

  final libFiles = dartFiles(Directory('${root.path}/lib')).toList();
  final sources = {for (final f in libFiles) f: f.readAsStringSync()};
  bool anyContains(String text) => sources.values.any((s) => s.contains(text));

  check(
    anyContains('RemoteContent.init(') && anyContains('initRemoteContent()'),
    'Khởi tạo RemoteContent trước runApp',
    'init tạo $hostFileDefault và gọi trong main()',
  );
  check(
    anyContains('RemoteRoutes.page('),
    'Có route /remote/<id> (RemoteRoutes.page())',
    'dart run remote_content wrap-routes --write',
  );
  check(
    anyContains('ContentEnvTapSwitch') || anyContains('toggleContentEnv('),
    'Có công tắc QA staging/prod',
    'bọc dòng số phiên bản bằng ContentEnvTapSwitch',
  );

  switch (app.l10n) {
    case L10nMode.genL10n:
      final overlay =
          anyContains('RemoteOverlayLocalizationsDelegate') ||
          sources.keys.any((f) => f.path.contains('remote_app_localizations'));
      check(
        overlay,
        'Chuỗi gen-l10n ghi đè được (${app.stringsSourceValue})',
        'dart run remote_content gen-l10n + RemoteOverlayLocalizationsDelegate',
      );
    case L10nMode.easyLocalization:
      check(
        anyContains('RemoteAssetLoader'),
        'Chuỗi easy_localization ghi đè được (${app.stringsSourceValue})',
        'init gắn RemoteAssetLoader vào EasyLocalization',
      );
    case L10nMode.none:
      info('Không có l10n: chỉ đổi được slot/màn hình, chưa đổi được chuỗi');
  }

  if (app.has('flutter_dotenv')) {
    final env = readEnvFile(File('${root.path}/.env'));
    final missing = [
      for (final key in [
        'CONTENT_BASE_URL',
        'CONTENT_APP_ID',
        'CONTENT_PUBLIC_KEYS',
      ])
        if ((env[key] ?? '').isEmpty) key,
    ];
    check(
      missing.isEmpty,
      '.env có đủ CONTENT_* (giá trị không in ra)',
      'điền ${missing.join(', ')}',
    );
    check(
      app.envIsAsset,
      '.env nằm trong flutter assets',
      'thêm "- .env" vào assets',
    );
  } else {
    info('Không dùng flutter_dotenv: truyền CONTENT_* bằng --dart-define');
  }

  final config = File('${root.path}/content/$appId/content.json');
  check(config.existsSync(), 'content/$appId/content.json', 'init tạo bản mẫu');
  final key = signingKeyFile(appId);
  check(
    key.existsSync(),
    'Key ký manifest ${key.path}',
    'dart run remote_content keygen --app $appId',
  );

  // Snapshot đóng kèm: máy cài mới vẫn có nội dung khi server/mạng lỗi.
  const bundleDir = 'assets/remote_content/';
  final bundled = File('${root.path}/${bundleDir}manifest.prod.json');
  final pubspec = File('${root.path}/pubspec.yaml');
  check(
    bundled.existsSync() &&
        pubspec.existsSync() &&
        pubspec.readAsStringSync().contains(bundleDir),
    'Snapshot prod đóng kèm bản build ($bundleDir)',
    'dart run remote_content bundle prod, thêm "- $bundleDir" vào flutter '
        'assets; chạy lại trước mỗi lần build phát hành',
  );
  final dotEnv = readEnvFile(File('${root.path}/.env'));
  final urls = (dotEnv['CONTENT_BASE_URL'] ?? '')
      .split(',')
      .where((u) => u.trim().isNotEmpty)
      .length;
  info(
    urls > 1
        ? 'Địa chỉ nội dung: 1 chính + ${urls - 1} bản sao dự phòng'
        : 'Địa chỉ nội dung: chỉ 1 (thêm bản sao: CONTENT_BASE_URL=chính,sao; '
              'xem export)',
  );

  final routeFiles = findRouteFiles(root);
  final result = analyzeRoutes(root, routeFiles);
  int count(RouteStatus s) => result.routes.where((r) => r.status == s).length;
  final unlocked = result.routes
      .where((r) => r.status == RouteStatus.lock)
      .map((r) => r.id)
      .toSet()
      .toList();
  final more = unlocked.length > 8 ? ' và ${unlocked.length - 8} màn khác' : '';
  check(
    unlocked.isEmpty,
    'Màn có chức năng native đã khoá (requiredTypes)'
        '${unlocked.isEmpty ? '' : ': chưa khoá ${unlocked.take(8).join(', ')}$more'}',
    'dart run remote_content wrap-routes --write (layout từ xa thay hẳn màn '
        'sẽ làm mất camera/form/kết quả; khoá thì chỉ được nhúng appFallback)',
  );
  var named = 0;
  var direct = 0;
  var directWrapped = 0;
  final directCall = RegExp(
    r'\bGet\.(?:to|off|offAll)\s*(?:<[^>()]*>)?\s*\(|'
    r'\bNavigator\.(?:of\([^)]*\)\.)?push\w*\s*(?:<[^>()]*>)?\s*\(',
  );
  for (final src in sources.values) {
    named += RegExp(
      r'\bGet\.(?:toNamed|offNamed|offAllNamed|offAndToNamed)\s*[<(]',
    ).allMatches(src).length;
    for (final call in DartSource.findCalls(src, directCall)) {
      direct++;
      if (src.substring(call.open, call.close).contains('RemoteScreenView(')) {
        directWrapped++;
      }
    }
  }
  stdout.writeln('');
  final native = result.routes
      .where((r) => r.status == RouteStatus.wrap && r.keepNative)
      .length;
  info(
    'Route: ${result.routes.length} GetPage trong ${routeFiles.length} file — '
    '${count(RouteStatus.wrap)} bọc được ($native có chức năng native, chỉ '
    'trang trí được), ${count(RouteStatus.wrapped)} đã bọc, '
    '${count(RouteStatus.skipped)} bỏ qua (màn hệ thống), '
    '${count(RouteStatus.unsupported)} cần làm tay',
  );
  info(
    'Điều hướng: $named lời gọi theo tên route (thay được từ xa), $direct '
    'Get.to/Navigator.push trực tiếp ($directWrapped đã bọc '
    'RemoteScreenView; còn lại chỉ thay được bằng RemoteSlot, bọc '
    'RemoteScreenView tại chỗ gọi, hoặc chuyển sang route có tên)',
  );
  final slots = sources.values.fold<int>(
    0,
    (sum, s) => sum + RegExp(r'\bRemoteSlot\s*\(').allMatches(s).length,
  );
  info('RemoteSlot đang dùng: $slots');

  stdout.writeln(
    problems == 0 ? '\nSẵn sàng.' : '\nCòn $problems mục chưa đạt.',
  );
  return problems == 0 ? 0 : 1;
}

String? _contentAppId(Directory root) {
  final dir = Directory('${root.path}/content');
  if (!dir.existsSync()) {
    return null;
  }
  final apps = dir
      .listSync()
      .whereType<Directory>()
      .where((d) => File('${d.path}/content.json').existsSync())
      .toList();
  return apps.length == 1
      ? apps.single.uri.pathSegments.where((s) => s.isNotEmpty).last
      : null;
}
