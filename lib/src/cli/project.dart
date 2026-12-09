import 'dart:convert';
import 'dart:io';

/// Lỗi dừng CLI với mã thoát [code] (theo sysexits).
class CliException implements Exception {
  const CliException(this.message, [this.code = 1]);

  final String message;
  final int code;

  @override
  String toString() => message;
}

/// Tham số dòng lệnh: vị trí, `--khóa giá_trị` / `--khóa=giá_trị`, và cờ.
class CliArgs {
  CliArgs._(this.positional, this.options, this.flags);

  factory CliArgs.parse(List<String> args) {
    final positional = <String>[];
    final options = <String, String>{};
    final flags = <String>{};
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (!arg.startsWith('--') || arg == '--') {
        positional.add(arg);
        continue;
      }
      final body = arg.substring(2);
      final eq = body.indexOf('=');
      if (eq > 0) {
        options[body.substring(0, eq)] = body.substring(eq + 1);
      } else if (knownFlags.contains(body)) {
        flags.add(body);
      } else if (i + 1 < args.length) {
        options[body] = args[++i];
      } else {
        throw CliException('Thiếu giá trị cho --$body', 64);
      }
    }
    return CliArgs._(positional, options, flags);
  }

  static const knownFlags = {
    'check',
    'dry-run',
    'force',
    'help',
    'json',
    'no-pub',
    'write',
    'yes',
  };

  final List<String> positional;
  final Map<String, String> options;
  final Set<String> flags;

  String? operator [](String name) => options[name];

  bool flag(String name) => flags.contains(name);

  String? at(int index) => index < positional.length ? positional[index] : null;
}

/// Một app trong repo: nguồn nội dung ở `content/<app>/`.
class ContentProject {
  ContentProject(this.root, this.app);

  /// Thư mục gốc repo app ([--root], mặc định thư mục hiện tại); [app] lấy
  /// từ `--app`, `CONTENT_APP_ID`, hoặc thư mục duy nhất trong `content/`.
  factory ContentProject.resolve(CliArgs args) {
    final root = Directory(args['root'] ?? Directory.current.path).absolute;
    var app = args['app'] ?? Platform.environment['CONTENT_APP_ID'];
    if (app == null || app.isEmpty) {
      final contentDir = Directory('${root.path}/content');
      final apps = contentDir.existsSync()
          ? contentDir
                .listSync()
                .whereType<Directory>()
                .where((d) => File('${d.path}/content.json').existsSync())
                .map((d) => d.uri.pathSegments.where((s) => s.isNotEmpty).last)
                .toList()
          : <String>[];
      if (apps.length != 1) {
        throw CliException(
          apps.isEmpty
              ? 'Không thấy content/<app>/content.json trong ${root.path}. '
                    'Chạy "remote_content init" hoặc truyền --app.'
              : 'Có nhiều app (${apps.join(', ')}), truyền --app.',
          64,
        );
      }
      app = apps.single;
    }
    if (!RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(app)) {
      throw CliException('Mã app "$app" chỉ gồm a-z 0-9 _ -', 64);
    }
    return ContentProject(root, app);
  }

  final Directory root;
  final String app;

  Directory get sourceDir => Directory('${root.path}/content/$app');

  File get configFile => File('${sourceDir.path}/content.json');

  Directory get workDir => Directory('${root.path}/build/content/$app');

  Map<String, dynamic> readConfig() {
    if (!configFile.existsSync()) {
      throw CliException('Không thấy ${configFile.path}', 66);
    }
    try {
      return jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
    } on Object catch (error) {
      throw CliException('${configFile.path} lỗi: $error', 65);
    }
  }

  File file(String relative) => File('${root.path}/$relative');
}

String requireEnv(String? env) {
  if (env == 'staging' || env == 'prod') {
    return env!;
  }
  throw const CliException('Môi trường phải là staging hoặc prod', 64);
}

const prettyJson = JsonEncoder.withIndent('  ');
