import 'dart:convert';
import 'dart:io';

import '../project.dart';
import 'app_info.dart';
import 'dart_source.dart';
import 'wrap_routes.dart';

/// Một thay đổi `init` định làm. [content] là nội dung mới của [file].
class PlannedChange {
  PlannedChange(this.file, this.content, this.summary, {this.created = false});

  final File file;
  final String content;
  final String summary;
  final bool created;
}

class InitPlan {
  InitPlan(this.app, this.appId);

  final AppInfo app;
  final String appId;
  final changes = <PlannedChange>[];

  /// Việc phải làm tay (không tự sửa an toàn được).
  final manual = <String>[];
  final notes = <String>[];

  /// Nội dung hiện tại của [file], tính cả thay đổi đã lên kế hoạch.
  String current(File file) {
    for (final change in changes.reversed) {
      if (change.file.path == file.path) {
        return change.content;
      }
    }
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  void change(File file, String content, String summary) {
    if (content == current(file)) {
      return;
    }
    changes.add(
      PlannedChange(file, content, summary, created: !file.existsSync()),
    );
  }
}

const hostFileDefault = 'lib/remote/remote_host.dart';

/// Lập kế hoạch tích hợp remote_content vào app ở [root]. Không ghi gì.
InitPlan planInit(
  Directory root, {
  required Directory package,
  String? appId,
  String hostFile = hostFileDefault,
}) {
  final app = AppInfo.read(root);
  final id = appId ?? app.defaultAppId;
  if (!RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(id)) {
    throw CliException('Mã app "$id" chỉ gồm a-z 0-9 _ -', 64);
  }
  final plan = InitPlan(app, id);
  if (!app.has('get')) {
    plan.notes.add('App không dùng GetX: package cần GetX (GetPage, Obx).');
  }

  _planPubspec(plan, package);
  _planHostFile(plan, hostFile);
  _planMain(plan, hostFile);
  _planContent(plan);
  _planEnv(plan);

  final routeFiles = findRouteFiles(root);
  if (routeFiles.isEmpty) {
    plan.manual.add(
      'Thêm RemoteRoutes.page() vào getPages của GetMaterialApp.',
    );
  }
  plan.manual
    ..add(
      'Điền remoteAllowedRoutes, isLoggedIn/loginRoute, globalData trong '
      '$hostFile; chép danh sách route vào policy.routes của '
      'content/$id/content.json.',
    )
    ..add(
      'Bọc dòng số phiên bản bằng ContentEnvTapSwitch(child: ...) và thêm '
      '\${contentEnvSuffix()} để QA đổi staging/prod trên bản release.',
    )
    ..add('Bọc builder của GetMaterialApp bằng ContentEnvBanner (dải STAGING).')
    ..add(
      'Bọc từng widget muốn đổi từ xa bằng RemoteSlot(id: ..., fallback: ...).',
    )
    ..add('Chạy: dart run remote_content wrap-routes (xem trước) rồi --write.')
    ..add('Chạy: dart run remote_content keygen --app $id (một lần).');
  return plan;
}

void _planPubspec(InitPlan plan, Directory package) {
  final file = File('${plan.app.root.path}/pubspec.yaml');
  var pubspec = plan.current(file);
  if (!plan.app.has('remote_content')) {
    final rel = relativeDir(plan.app.root.absolute.path, package.absolute.path);
    final lines = pubspec.split('\n');
    final start = lines.indexWhere(
      (l) => RegExp(r'^dependencies:\s*(#.*)?$').hasMatch(l),
    );
    if (start < 0) {
      plan.manual.add('Thêm remote_content (path: $rel) vào dependencies.');
    } else {
      var end = start + 1;
      while (end < lines.length &&
          (lines[end].isEmpty ||
              lines[end].startsWith(' ') ||
              lines[end].startsWith('#'))) {
        end++;
      }
      while (end > start + 1 && lines[end - 1].trim().isEmpty) {
        end--;
      }
      lines.insertAll(end, [
        '  # Nội dung từ xa (chuỗi, slot, màn hình qua R2 + Stac).',
        '  remote_content:',
        '    path: $rel',
      ]);
      pubspec = lines.join('\n');
      plan.change(
        file,
        pubspec,
        'pubspec.yaml: thêm remote_content (path: $rel)',
      );
    }
  }
  if (!plan.app.sdkOk) {
    // Chỉ dòng sdk: trong khối environment: (không đụng `sdk: flutter`).
    final updated = pubspec.replaceFirstMapped(
      RegExp(
        r'^(environment:[ \t]*(?:#.*)?\n(?:(?:[ \t]+.*|[ \t]*)\n)*?[ \t]+sdk:[ \t]*).+$',
        multiLine: true,
      ),
      (m) => '${m[1]}^3.12.0',
    );
    plan.change(
      file,
      updated,
      'pubspec.yaml: Dart SDK ${plan.app.sdkConstraint} → ^3.12.0 (Stac cần)',
    );
    plan.notes.add(
      'Đã nâng Dart SDK lên ^3.12.0: chạy flutter pub get và kiểm lại app. '
      'Dart 3.12 cho phép `this._x` trong tham số có tên nên lint '
      'prefer_initializing_formals sẽ báo thêm nhiều mục (chỉ info): sửa '
      'dần, hoặc tắt lint đó trong analysis_options.yaml.',
    );
  }
  if (plan.app.has('flutter_dotenv') && !plan.app.envIsAsset) {
    plan.manual.add(
      'Khai báo .env trong flutter: assets: để bản build đọc được.',
    );
  }
}

void _planHostFile(InitPlan plan, String hostFile) {
  final file = File('${plan.app.root.path}/$hostFile');
  if (file.existsSync()) {
    plan.notes.add('$hostFile đã có, giữ nguyên.');
    return;
  }
  final app = plan.app;
  final easy = app.l10n == L10nMode.easyLocalization;
  final routes = <String>{
    for (final route in analyzeRoutes(
      app.root,
      findRouteFiles(app.root),
    ).routes)
      if (route.path != null && !route.path!.contains(':')) route.path!,
  }.toList()..sort();
  final version = app.has('package_info_plus')
      ? '  final appVersion = (await PackageInfo.fromPlatform()).version;'
      : '  // Thêm package_info_plus để lấy version thật.\n'
            "  const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '0.0.0');";
  final read = app.has('flutter_dotenv') ? 'dotenv.maybeGet' : '(_) => null';

  final buffer = StringBuffer()
    ..writeln(
      '// Tạo bởi `dart run remote_content init`: phần riêng của app cho',
    )
    ..writeln(
      '// package remote_content. Sửa route, action, thành phần native, đăng',
    )
    ..writeln('// nhập… cho đúng app. Xem README của package remote_content.')
    ..writeln('import \'dart:developer\' as developer;')
    ..writeln();
  final imports = <String>[
    if (easy) 'package:easy_localization/easy_localization.dart',
    if (easy) 'package:flutter/widgets.dart',
    if (app.has('flutter_dotenv')) 'package:flutter_dotenv/flutter_dotenv.dart',
    if (app.has('package_info_plus'))
      'package:package_info_plus/package_info_plus.dart',
    'package:remote_content/remote_content.dart',
  ];
  for (final uri in imports) {
    buffer.writeln("import '$uri';");
  }
  buffer
    ..writeln()
    ..writeln('/// Mã app trên Worker khi `.env` không có `CONTENT_APP_ID`.')
    ..writeln("const remoteContentAppId = '${plan.appId}';")
    ..writeln()
    ..writeln(
      '/// Route native mở được từ JSON (`navigate`, `fallback_route`). Chỉ',
    )
    ..writeln('/// route không cần `arguments`. Giữ khớp `policy.routes` trong')
    ..writeln('/// `content/${plan.appId}/content.json`.')
    ..writeln('const remoteAllowedRoutes = <String>{')
    ..writeln(
      '  // Route tìm thấy trong app (bỏ comment route muốn cho phép):',
    );
  for (final route in routes) {
    buffer.writeln("  // '$route',");
  }
  buffer
    ..writeln('};')
    ..writeln()
    ..writeln('RemoteHost buildRemoteHost() => const RemoteHost(')
    ..writeln('  allowedRoutes: remoteAllowedRoutes,')
    ..writeln('  // Host mở được bằng openUrl (https, gồm cả subdomain).')
    ..writeln('  allowedUrlHosts: {},')
    ..writeln('  // Action riêng: {"actionType": "selectTab", "tab": "..."}')
    ..writeln('  // actions: {\'selectTab\': _selectTab},')
    ..writeln('  // Thành phần native: {"type": "appLoginButton", ...}')
    ..writeln('  // components: {\'appLoginButton\': _loginButton},')
    ..writeln('  // Màn từ xa mặc định cần đăng nhập:')
    ..writeln('  // isLoggedIn: _isLoggedIn,')
    ..writeln("  // loginRoute: '/login',")
    ..writeln('  // Biến {{user.name}}… cho mọi slot/màn hình:')
    ..writeln('  // globalData: _globalData,')
    ..writeln('  // showToast: _showToast,')
    ..writeln(');')
    ..writeln()
    ..writeln(
      '/// Gọi trong main() trước runApp, sau khi nạp .env. Lỗi chỉ ghi log,',
    )
    ..writeln('/// app chạy bằng UI có sẵn.')
    ..writeln('Future<void> initRemoteContent() async {')
    ..writeln('  try {')
    ..writeln(version.replaceAll('\n  ', '\n    ').replaceFirst('  ', '    '))
    ..writeln('    await RemoteContent.init(')
    ..writeln('      config: ContentConfig.fromValues(')
    ..writeln('        $read,')
    ..writeln('        appVersion: appVersion,')
    ..writeln('        defaultAppId: remoteContentAppId,')
    ..writeln('      ),')
    ..writeln('      host: buildRemoteHost(),')
    ..writeln('    );')
    ..writeln('  } catch (error) {')
    ..writeln(
      "    developer.log('remote_content: \$error', name: 'RemoteContent');",
    )
    ..writeln('  }')
    ..writeln('}');
  if (easy) {
    buffer
      ..writeln()
      ..writeln(
        '/// Trộn chuỗi từ xa (`strings/<locale>`, khóa dạng `a.b.c`) vào bản',
      )
      ..writeln(
        '/// dịch easy_localization. Chuỗi mới áp dụng từ lần mở app sau.',
      )
      ..writeln('class RemoteAssetLoader extends AssetLoader {')
      ..writeln(
        '  const RemoteAssetLoader([this.base = const RootBundleAssetLoader()]);',
      )
      ..writeln()
      ..writeln('  final AssetLoader base;')
      ..writeln()
      ..writeln('  @override')
      ..writeln(
        '  Future<Map<String, dynamic>?> load(String path, Locale locale) async {',
      )
      ..writeln('    final data = await base.load(path, locale);')
      ..writeln('    final overrides = remoteStrings(locale.languageCode);')
      ..writeln(
        '    if (data == null || overrides == null || overrides.isEmpty) {',
      )
      ..writeln('      return data;')
      ..writeln('    }')
      ..writeln('    return mergeRemoteTranslations(data, overrides);')
      ..writeln('  }')
      ..writeln('}');
  }
  plan.change(
    file,
    buffer.toString(),
    '$hostFile: tạo RemoteHost + initRemoteContent()',
  );
}

void _planMain(InitPlan plan, String hostFile) {
  final file = plan.app.mainFile;
  if (file == null) {
    plan.manual.add('Gọi await initRemoteContent() trong main() trước runApp.');
    return;
  }
  var src = plan.current(file);
  final import =
      'package:${plan.app.packageName}/${hostFile.replaceFirst('lib/', '')}';
  if (!src.contains('initRemoteContent(')) {
    final mainDecl = RegExp(
      r'(?:Future<void>|void)\s+main\s*\([^)]*\)\s*async\s*\{',
    ).firstMatch(src);
    final code = DartSource.codeMask(src);
    final runApp = RegExp(
      r'\brunApp\s*\(',
    ).allMatches(src).where((m) => code[m.start]).firstOrNull;
    if (mainDecl == null || runApp == null || runApp.start < mainDecl.end) {
      plan.manual.add(
        'main() không async hoặc không thấy runApp: thêm tay '
        'await initRemoteContent(); trước runApp.',
      );
    } else {
      final lineStart = src.lastIndexOf('\n', runApp.start) + 1;
      final indent = DartSource.indentAt(src, runApp.start);
      src =
          '${src.substring(0, lineStart)}$indent// Nội dung từ xa: sau khi nạp .env, trước runApp.\n'
          '${indent}await initRemoteContent();\n${src.substring(lineStart)}';
      src = DartSource.addImport(src, import);
    }
  }

  if (plan.app.l10n == L10nMode.easyLocalization &&
      !src.contains('RemoteAssetLoader')) {
    final call = DartSource.findCalls(
      src,
      RegExp(r'\bEasyLocalization\s*\('),
    ).firstOrNull;
    if (call == null) {
      plan.manual.add(
        'Thêm assetLoader: const RemoteAssetLoader() vào EasyLocalization(...).',
      );
    } else {
      final existing = call.arg('assetLoader');
      final edit = existing != null
          ? TextEdit(
              existing.valueStart,
              existing.end,
              'RemoteAssetLoader(${existing.value(src).trim()})',
            )
          : () {
              final anchor = call.arg('child') ?? call.args.last;
              final indent = DartSource.indentAt(src, anchor.start);
              final lineStart = src.lastIndexOf('\n', anchor.start) + 1;
              return TextEdit(
                lineStart,
                lineStart,
                '${indent}assetLoader: const RemoteAssetLoader(),\n',
              );
            }();
      src = DartSource.addImport(TextEdit.apply(src, [edit]), import);
    }
  }
  plan.change(
    file,
    src,
    '${relativePath(plan.app.root, file)}: gọi initRemoteContent() trước runApp'
    '${plan.app.l10n == L10nMode.easyLocalization ? ', gắn RemoteAssetLoader' : ''}',
  );
}

void _planContent(InitPlan plan) {
  final dir = '${plan.app.root.path}/content/${plan.appId}';
  final file = File('$dir/content.json');
  if (file.existsSync()) {
    plan.notes.add('content/${plan.appId}/content.json đã có, giữ nguyên.');
    return;
  }
  final key = plan.app.stringsSourceKey;
  final value = plan.app.stringsSourceValue;
  final config = <String, dynamic>{
    if (key != null && value != null) key: value,
    'policy': {
      'actions': <String>[],
      'routes': <String>[],
      'components': <String>[],
    },
    'strings': <String, dynamic>{},
    'slots': {
      'example.notice': {
        'file': 'slots/example.notice.json',
        'min_app': '0.0.0',
        'envs': ['staging'],
      },
    },
    'screens': <String, dynamic>{},
    'kill': <Object>[],
  };
  plan.change(
    file,
    '${const JsonEncoder.withIndent('  ').convert(config)}\n',
    'content/${plan.appId}/content.json: cấu hình nội dung (policy rỗng)',
  );
  plan.change(
    File('$dir/slots/example.notice.json'),
    '${const JsonEncoder.withIndent('  ').convert({
      'type': 'container',
      'padding': 12,
      'decoration': {'color': '#FFF4E5', 'borderRadius': 12},
      'child': {'type': 'text', 'data': 'Nội dung từ xa đang hoạt động'},
    })}\n',
    'content/${plan.appId}/slots/example.notice.json: slot mẫu (chỉ staging)',
  );
}

void _planEnv(InitPlan plan) {
  if (!plan.app.has('flutter_dotenv')) {
    plan.notes.add(
      'App không dùng flutter_dotenv: truyền CONTENT_* qua --dart-define.',
    );
    return;
  }
  final file = File('${plan.app.root.path}/.env');
  if (!file.existsSync()) {
    plan.manual.add(
      'Tạo .env với CONTENT_BASE_URL, CONTENT_ENV, CONTENT_APP_ID, CONTENT_PUBLIC_KEYS.',
    );
    return;
  }
  final existing = readEnvFile(file).keys.toSet();
  final missing = {
    'CONTENT_BASE_URL': '',
    'CONTENT_ENV': 'prod',
    'CONTENT_APP_ID': plan.appId,
    'CONTENT_PUBLIC_KEYS': '',
  }..removeWhere((key, _) => existing.contains(key));
  if (missing.isEmpty) {
    return;
  }
  var src = plan.current(file);
  if (src.isNotEmpty && !src.endsWith('\n')) {
    src += '\n';
  }
  src +=
      '\n# Nội dung từ xa (remote_content). CONTENT_BASE_URL trống = tắt.\n'
      '${missing.entries.map((e) => '${e.key}=${e.value}').join('\n')}\n';
  plan.change(file, src, '.env: thêm ${missing.keys.join(', ')}');
}

/// `remote_content init [--app ID] [--host-file lib/...] [--package DIR] [--write]`
Future<int> runInit(CliArgs args) async {
  final root = Directory(args['root'] ?? Directory.current.path).absolute;
  final package = args['package'] != null
      ? Directory(args['package']!).absolute
      : findPackageRoot();
  if (package == null) {
    throw const CliException(
      'Không xác định được thư mục package remote_content, truyền --package',
      64,
    );
  }
  final plan = planInit(
    root,
    package: package,
    appId: args['app'],
    hostFile: args['host-file'] ?? hostFileDefault,
  );
  stdout.writeln('App ${plan.app.packageName} → mã nội dung "${plan.appId}"');
  stdout.writeln(
    'Chuỗi: ${switch (plan.app.l10n) {
      L10nMode.genL10n => 'gen-l10n (${plan.app.stringsSourceValue})',
      L10nMode.easyLocalization => 'easy_localization (${plan.app.stringsSourceValue})',
      L10nMode.none => 'không có l10n (chỉ slot/màn hình)',
    }}',
  );
  stdout.writeln('\nThay đổi:');
  if (plan.changes.isEmpty) {
    stdout.writeln('  (không có, đã tích hợp)');
  }
  for (final change in plan.changes) {
    stdout.writeln('  ${change.created ? '+' : '~'} ${change.summary}');
  }
  if (plan.notes.isNotEmpty) {
    stdout.writeln('\nGhi chú:');
    for (final note in plan.notes) {
      stdout.writeln('  - $note');
    }
  }
  stdout.writeln('\nViệc làm tay sau đó:');
  for (final step in plan.manual) {
    stdout.writeln('  - $step');
  }

  if (!args.flag('write')) {
    stdout.writeln('\nChưa ghi gì (chạy lại với --write để áp dụng).');
    return 0;
  }
  for (final change in plan.changes) {
    change.file.parent.createSync(recursive: true);
    change.file.writeAsStringSync(change.content);
  }
  stdout.writeln('\nĐã ghi ${plan.changes.length} file.');
  if (args.flag('no-pub') || plan.changes.isEmpty) {
    stdout.writeln('Tiếp: flutter pub get.');
    return 0;
  }
  return resolveDependencies(root);
}

/// Chạy `flutter pub get` trong app. Nếu không giải được phụ thuộc (thường
/// do app ghim bản cũ của gói mà Stac cần, vd. cached_network_image ^3),
/// in lời giải thích của pub và gợi ý, trả mã 1.
Future<int> resolveDependencies(Directory root) async {
  stdout.writeln('Chạy flutter pub get…');
  final ProcessResult result;
  try {
    result = await Process.run(
      'flutter',
      ['pub', 'get'],
      workingDirectory: root.path,
      runInShell: Platform.isWindows,
    );
  } on ProcessException {
    stdout.writeln('Không chạy được flutter: tự chạy flutter pub get.');
    return 0;
  }
  if (result.exitCode == 0) {
    stdout.writeln('Đã giải phụ thuộc.');
    return 0;
  }
  final output = '${result.stdout}\n${result.stderr}'
      .split('\n')
      .where(
        (l) =>
            l.startsWith('Because') ||
            l.startsWith('So, because') ||
            l.startsWith('And because') ||
            l.trimLeft().startsWith('* Try'),
      )
      .toList();
  stderr.writeln('\nflutter pub get thất bại:');
  for (final line in output.isEmpty ? ['${result.stderr}'] : output) {
    stderr.writeln('  $line');
  }
  stderr.writeln(
    '\nThường là app ghim bản cũ của một gói Stac cần: nâng ràng buộc theo '
    'gợi ý trên, chạy lại flutter pub get rồi flutter analyze để xem API '
    'đổi gì.',
  );
  return 1;
}
