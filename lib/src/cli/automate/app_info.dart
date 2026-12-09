import 'dart:io';

import '../project.dart';
import 'dart_source.dart';

enum L10nMode { genL10n, easyLocalization, none }

/// Thông tin đọc được từ repo app (chỉ đọc, không sửa).
class AppInfo {
  AppInfo._({
    required this.root,
    required this.packageName,
    required this.pubspec,
    required this.dependencies,
    required this.sdkConstraint,
    required this.l10n,
    required this.easyLocalizationPath,
    required this.mainFile,
  });

  factory AppInfo.read(Directory root) {
    final pubspecFile = File('${root.path}/pubspec.yaml');
    if (!pubspecFile.existsSync()) {
      throw CliException('Không thấy ${pubspecFile.path}', 66);
    }
    final pubspec = pubspecFile.readAsStringSync();
    final name =
        RegExp(
          r'^name:\s*(\S+)',
          multiLine: true,
        ).firstMatch(pubspec)?.group(1) ??
        'app';
    final sdk =
        RegExp(
              r'^environment:\s*\n(?:[ \t]+.*\n)*?[ \t]+sdk:\s*(.+)$',
              multiLine: true,
            )
            .firstMatch(pubspec)
            ?.group(1)
            ?.trim()
            .replaceAll(RegExp(r'''^["']|["']$'''), '');
    final deps = pubspecSection(pubspec, 'dependencies')
        .map((line) => RegExp(r'^  (\w+):').firstMatch(line)?.group(1))
        .whereType<String>()
        .toSet();

    final mainFile = File('${root.path}/lib/main.dart');
    String? easyPath;
    var l10n = L10nMode.none;
    if (deps.contains('easy_localization')) {
      l10n = L10nMode.easyLocalization;
      for (final file in dartFiles(Directory('${root.path}/lib'))) {
        final src = file.readAsStringSync();
        final call = DartSource.findCalls(
          src,
          RegExp(r'\bEasyLocalization\s*\('),
        ).firstOrNull;
        final path = call?.arg('path')?.value(src).trim();
        if (path != null) {
          easyPath = RegExp(r'''^['"](.+)['"]$''').firstMatch(path)?.group(1);
          break;
        }
      }
    } else if (File('${root.path}/l10n.yaml').existsSync() ||
        RegExp(r'^\s+generate:\s*true', multiLine: true).hasMatch(pubspec)) {
      l10n = L10nMode.genL10n;
    }

    return AppInfo._(
      root: root,
      packageName: name,
      pubspec: pubspec,
      dependencies: deps,
      sdkConstraint: sdk,
      l10n: l10n,
      easyLocalizationPath: easyPath,
      mainFile: mainFile.existsSync() ? mainFile : null,
    );
  }

  final Directory root;
  final String packageName;
  final String pubspec;
  final Set<String> dependencies;
  final String? sdkConstraint;
  final L10nMode l10n;

  /// `path` của `EasyLocalization(...)`, vd. `resources/langs`.
  final String? easyLocalizationPath;
  final File? mainFile;

  bool has(String dependency) => dependencies.contains(dependency);

  /// Mã app mặc định: tên package viết thường.
  String get defaultAppId {
    final id = packageName.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9_-]'),
      '_',
    );
    return id.isEmpty ? 'app' : id;
  }

  /// `true` nếu cận dưới của Dart SDK ≥ 3.12 (Stac cần).
  bool get sdkOk {
    final match = RegExp(r'(\d+)\.(\d+)').firstMatch(sdkConstraint ?? '');
    if (match == null) {
      return false;
    }
    final major = int.parse(match.group(1)!);
    final minor = int.parse(match.group(2)!);
    return major > 3 || (major == 3 && minor >= 12);
  }

  bool get envIsAsset => pubspecSection(
    pubspec,
    'flutter',
  ).any((line) => RegExp(r'^\s+-\s+\.env\s*$').hasMatch(line));

  /// Mẫu đường dẫn file chuỗi gốc cho `content.json`.
  String? get stringsSourceKey => switch (l10n) {
    L10nMode.genL10n => 'arb',
    L10nMode.easyLocalization => 'json',
    L10nMode.none => null,
  };

  String? get stringsSourceValue {
    switch (l10n) {
      case L10nMode.genL10n:
        final config = File('${root.path}/l10n.yaml');
        final values = config.existsSync() ? config.readAsStringSync() : '';
        String read(String key, String fallback) =>
            RegExp('^$key:\\s*(\\S+)', multiLine: true)
                .firstMatch(values)
                ?.group(1)
                ?.replaceAll(RegExp(r'''^["']|["']$'''), '') ??
            fallback;
        return '${read('arb-dir', 'lib/l10n')}/${read('template-arb-file', 'app_en.arb')}';
      case L10nMode.easyLocalization:
        final path = easyLocalizationPath;
        return path == null ? null : '$path/{locale}.json';
      case L10nMode.none:
        return null;
    }
  }
}

/// Các dòng thuộc khối cấp cao nhất [key] trong YAML (không gồm dòng tiêu đề).
List<String> pubspecSection(String pubspec, String key) {
  final lines = pubspec.split('\n');
  final start = lines.indexWhere(
    (l) => RegExp('^$key:\\s*(#.*)?\$').hasMatch(l),
  );
  if (start < 0) {
    return const [];
  }
  final result = <String>[];
  for (final line in lines.skip(start + 1)) {
    if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('#')) {
      break;
    }
    result.add(line);
  }
  return result;
}

/// Đường dẫn tương đối từ thư mục [from] tới [to] (cả hai tuyệt đối).
String relativeDir(String from, String to) {
  List<String> parts(String p) =>
      p.split('/').where((s) => s.isNotEmpty).toList();
  final a = parts(from);
  final b = parts(to);
  var common = 0;
  while (common < a.length && common < b.length && a[common] == b[common]) {
    common++;
  }
  if (common == 0) {
    return '/${b.join('/')}'; // không chung thư mục gốc: dùng tuyệt đối
  }
  final up = List.filled(a.length - common, '..');
  final rel = [...up, ...b.skip(common)].join('/');
  return rel.isEmpty ? '.' : rel;
}

/// Thư mục gốc của package remote_content (để khai báo `path:` trong app).
Directory? findPackageRoot() {
  bool isPackage(Directory dir) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    return pubspec.existsSync() &&
        RegExp(
          r'^name:\s*remote_content\s*$',
          multiLine: true,
        ).hasMatch(pubspec.readAsStringSync());
  }

  for (final start in [
    File.fromUri(Platform.script).parent,
    Directory.current,
  ]) {
    var dir = start.absolute;
    for (var i = 0; i < 8; i++) {
      if (isPackage(dir)) {
        return dir;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) {
        break;
      }
      dir = parent;
    }
  }
  return null;
}

/// Đọc `.env` (KEY=VALUE). Chỉ dùng để biết khóa nào đã có, không in giá trị.
Map<String, String> readEnvFile(File file) {
  final values = <String, String>{};
  if (!file.existsSync()) {
    return values;
  }
  for (final line in file.readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      continue;
    }
    final eq = trimmed.indexOf('=');
    if (eq > 0) {
      values[trimmed.substring(0, eq).trim()] = trimmed
          .substring(eq + 1)
          .trim()
          .replaceAll(RegExp(r'''^["']|["']$'''), '');
    }
  }
  return values;
}
