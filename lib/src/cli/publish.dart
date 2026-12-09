import 'dart:convert';
import 'dart:io';

import 'build.dart';
import 'project.dart';
import 'signing.dart';
import 'snapshot.dart';

const manifestCache = 'public, max-age=60';
const objectCache = 'public, max-age=31536000, immutable';

/// Gọi `wrangler r2 object ...`. Lệnh wrangler lấy từ `WRANGLER` (mặc định
/// `npx wrangler`), bucket từ `CONTENT_R2_BUCKET` (mặc định `app-content`).
class R2Client {
  R2Client({
    required this.bucket,
    required this.command,
    required this.workingDirectory,
  });

  factory R2Client.fromEnvironment(ContentProject project) {
    final env = Platform.environment;
    final wrangler = (env['WRANGLER'] ?? 'npx wrangler')
        .split(' ')
        .where((part) => part.isNotEmpty)
        .toList();
    return R2Client(
      bucket: env['CONTENT_R2_BUCKET'] ?? 'app-content',
      command: wrangler,
      workingDirectory: project.root.path,
    );
  }

  final String bucket;
  final List<String> command;
  final String workingDirectory;

  Future<void> put(String key, File file, String cacheControl) => _run([
    'r2',
    'object',
    'put',
    '$bucket/$key',
    '--file',
    file.path,
    '--content-type',
    'application/json; charset=utf-8',
    '--cache-control',
    cacheControl,
    '--remote',
  ]);

  Future<void> get(String key, File file) async {
    file.parent.createSync(recursive: true);
    await _run([
      'r2',
      'object',
      'get',
      '$bucket/$key',
      '--file',
      file.path,
      '--remote',
    ], quiet: true);
  }

  Future<void> _run(List<String> args, {bool quiet = false}) async {
    final process = await Process.start(
      command.first,
      [...command.skip(1), ...args],
      workingDirectory: workingDirectory,
      mode: quiet ? ProcessStartMode.normal : ProcessStartMode.inheritStdio,
      runInShell: Platform.isWindows,
    );
    final List<String> output;
    if (quiet) {
      final results = await Future.wait([
        process.stdout.transform(utf8.decoder).join(),
        process.stderr.transform(utf8.decoder).join(),
      ]);
      output = results;
    } else {
      output = const [];
    }
    final code = await process.exitCode;
    if (code != 0) {
      throw CliException(
        'wrangler ${args.take(4).join(' ')} lỗi (mã $code)'
        '${output.isEmpty ? '' : '\n${output.join('\n').trim()}'}',
        code,
      );
    }
  }
}

/// Các lệnh đẩy nội dung lên R2. File bất biến được đẩy trước, manifest đẩy
/// sau cùng, nên app không bao giờ thấy manifest trỏ tới file chưa có.
class Publisher {
  Publisher(
    this.project, {
    R2Client? r2,
    this.assumeYes = false,
    MirrorTree? mirror,
  }) : r2 = r2 ?? R2Client.fromEnvironment(project),
       mirror = mirror ?? MirrorTree.fromSettings(project);

  final ContentProject project;
  final R2Client r2;
  final bool assumeYes;

  /// Thư mục bản sao tĩnh (`CONTENT_MIRROR_DIR`): mọi file và manifest đẩy
  /// lên R2 cũng được ghi vào đây, để deploy lên host dự phòng.
  final MirrorTree? mirror;

  String get app => project.app;

  String _manifestKey(String env, [int? version]) => version == null
      ? 'apps/$app/manifests/$env/current.json'
      : 'apps/$app/manifests/$env/history/$version.json';

  Future<void> publish(String env, {bool dryRun = false}) async {
    // Version phải lớn hơn bản đang chạy, kể cả khi đồng hồ máy lệch.
    final floor = dryRun ? 0 : await _currentVersion(env);
    final output = buildManifest(
      project,
      env: env,
      version: nextManifestVersion(floor),
    );
    output.warnings.forEach(_warn);
    final out = Directory('${project.workDir.path}/$env');
    await writeBuild(project, output, out);
    final version = output.version;
    stdout.writeln(
      'Đã đóng gói $app/$env v$version (${output.objects.length} file) '
      'vào ${out.path}',
    );
    if (dryRun) {
      stdout.writeln('--dry-run: không đẩy lên R2.');
      return;
    }
    _confirmProd(env, 'Publish nội dung $app v$version lên PROD?');
    for (final sha in output.objects.keys) {
      final file = File('${out.path}/objects/$sha.json');
      await r2.put('apps/$app/objects/$sha.json', file, objectCache);
      mirror?.writeObject(sha, file.readAsBytesSync());
    }
    await _putManifest(env, File('${out.path}/manifest.json'), version);
  }

  /// Chép manifest staging hiện tại sang prod (file nội dung dùng chung).
  /// Mục mà `content.json` giới hạn `envs` không có `prod` bị bỏ ra.
  Future<void> promote() async {
    final dir = Directory('${project.workDir.path}/promote');
    final source = File('${dir.path}/staging.json');
    await r2.get(_manifestKey('staging'), source);
    final next = rewriteManifest(
      _readManifest(source),
      env: 'prod',
      drop: _notForEnv('prod'),
      floor: await _currentVersion('prod'),
    );
    for (final key in _notForEnv('prod')) {
      if (_hasEntry(_readManifest(source), key)) {
        stdout.writeln('Bỏ $key (content.json chỉ bật ở staging)');
      }
    }
    final file = await _writeSigned(next, File('${dir.path}/prod.json'));
    final version = next['version'] as int;
    _confirmProd('prod', 'Đưa manifest staging hiện tại lên PROD (v$version)?');
    await _putManifest('prod', file, version);
  }

  Future<void> rollback(String env, int target) async {
    final dir = Directory('${project.workDir.path}/rollback');
    final source = File('${dir.path}/source.json');
    await r2.get(_manifestKey(env, target), source);
    final next = rewriteManifest(
      _readManifest(source),
      env: env,
      floor: await _currentVersion(env),
    );
    final file = await _writeSigned(next, File('${dir.path}/next.json'));
    final version = next['version'] as int;
    _confirmProd(
      env,
      'Rollback $app/$env về nội dung v$target (publish thành v$version)?',
    );
    await _putManifest(env, file, version);
  }

  Future<void> kill(String env, String id, {String? appLt}) async {
    final dir = Directory('${project.workDir.path}/kill');
    final source = File('${dir.path}/current.json');
    await r2.get(_manifestKey(env), source);
    final next = rewriteManifest(
      _readManifest(source),
      addKill: id,
      appLt: appLt,
    );
    final file = await _writeSigned(next, File('${dir.path}/next.json'));
    final version = next['version'] as int;
    _confirmProd(env, "Tắt '$id' trên $app/$env (v$version)?");
    await _putManifest(env, file, version);
    stdout.writeln(
      "Lưu ý: thêm '$id' vào mục kill trong content/$app/content.json để lần "
      'publish sau không bật lại.',
    );
  }

  Future<Map<String, dynamic>> status(String env) async {
    final file = File('${project.workDir.path}/status/current.json');
    await r2.get(_manifestKey(env), file);
    return _readManifest(file);
  }

  /// Version của manifest đang chạy ở [env], 0 nếu chưa có.
  Future<int> _currentVersion(String env) async {
    final file = File('${project.workDir.path}/current-$env.json');
    try {
      await r2.get(_manifestKey(env), file);
    } on CliException catch (error) {
      final message = error.message.toLowerCase();
      if (const [
        'nosuchkey',
        'not found',
        'does not exist',
        '404',
      ].any(message.contains)) {
        return 0;
      }
      rethrow;
    }
    final version = _readManifest(file)['version'];
    return version is int ? version : 0;
  }

  /// Khóa `<kind>/<id>` có `envs` không gồm [env] trong `content.json`.
  Set<String> _notForEnv(String env) {
    final config = project.readConfig();
    return {
      for (final kind in contentKinds)
        for (final MapEntry(key: id, value: entry)
            in ((config[kind] as Map?) ?? const {}).entries)
          if (entry is Map &&
              entry['envs'] is List &&
              !(entry['envs'] as List).contains(env))
            '$kind/$id',
    };
  }

  static bool _hasEntry(Map<String, dynamic> manifest, String key) {
    final slash = key.indexOf('/');
    final section = manifest[key.substring(0, slash)];
    return section is Map && section.containsKey(key.substring(slash + 1));
  }

  Future<void> _putManifest(String env, File file, int version) async {
    await r2.put(_manifestKey(env, version), file, objectCache);
    await r2.put(_manifestKey(env), file, manifestCache);
    stdout.writeln('Đã publish $app/$env v$version');
    final tree = mirror;
    if (tree != null) {
      tree.writeManifest(env, file.readAsBytesSync());
      stdout.writeln(
        'Đã ghi bản sao vào ${tree.root.path}: nhớ deploy thư mục này lên '
        'host dự phòng.',
      );
    }
  }

  Future<File> _writeSigned(Map<String, dynamic> manifest, File file) async {
    final signed = await signIfConfigured(manifest, app);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(prettyJson.convert(signed));
    return file;
  }

  Map<String, dynamic> _readManifest(File file) {
    try {
      return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    } on Object catch (error) {
      throw CliException('Manifest ${file.path} lỗi: $error', 65);
    }
  }

  void _confirmProd(String env, String message) {
    if (env != 'prod' ||
        assumeYes ||
        Platform.environment['CONTENT_YES'] == '1') {
      return;
    }
    if (!stdin.hasTerminal) {
      throw const CliException(
        'Thao tác trên prod cần xác nhận. Thêm --yes hoặc đặt CONTENT_YES=1 '
        'khi chạy không tương tác.',
      );
    }
    stdout.write('$message [y/N] ');
    final answer = stdin.readLineSync()?.trim().toLowerCase();
    if (answer != 'y' && answer != 'yes') {
      throw const CliException('Đã hủy.');
    }
  }

  void _warn(String message) => stderr.writeln('CẢNH BÁO: $message');
}

/// Viết lại một manifest đã publish: đổi môi trường (promote), đặt version
/// mới (rollback) hoặc thêm luật kill. Version mới luôn lớn hơn bản cũ.
Map<String, dynamic> rewriteManifest(
  Map<String, dynamic> manifest, {
  String? env,
  String? addKill,
  String? appLt,
  Set<String> drop = const {},
  int floor = 0,
  DateTime? now,
}) {
  final next = Map<String, dynamic>.of(manifest)..remove('signature');
  for (final key in drop) {
    final slash = key.indexOf('/');
    final kind = key.substring(0, slash);
    final section = next[kind];
    if (section is Map) {
      next[kind] = Map<String, dynamic>.from(section)
        ..remove(key.substring(slash + 1));
    }
  }
  final previous = manifest['version'] is int ? manifest['version'] as int : 0;
  next['version'] = nextManifestVersion(
    previous > floor ? previous : floor,
    now: now,
  );
  if (env != null) {
    next['env'] = requireEnv(env);
  }
  if (addKill != null) {
    next['kill'] = [
      ...(manifest['kill'] as List? ?? const []),
      appLt == null ? addKill : {'id': addKill, 'app_lt': appLt},
    ];
  }
  return next;
}

/// Version manifest mới: giây Unix hiện tại, nhưng luôn lớn hơn [floor]
/// (version đang chạy), để app không bỏ qua bản mới khi đồng hồ máy lệch hoặc
/// hai lần publish trong cùng một giây.
int nextManifestVersion(int floor, {DateTime? now}) {
  final seconds =
      (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
  return seconds > floor ? seconds : floor + 1;
}
