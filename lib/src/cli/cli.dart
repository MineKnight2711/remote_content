import 'dart:convert';
import 'dart:io';

import '../content/content_config.dart';
import '../content/manifest_signature.dart';
import 'automate/doctor.dart';
import 'automate/init.dart';
import 'automate/wrap_routes.dart';
import 'build.dart';
import 'gen_l10n.dart';
import 'project.dart';
import 'publish.dart';
import 'signing.dart';
import 'snapshot.dart';

const _usage = '''
Nội dung từ xa (R2 + Worker). Chạy ở thư mục gốc của app:

  dart run remote_content <lệnh> [tham số]

Nội dung:
  build    <staging|prod> [--out DIR] [--version N]
                                   đóng gói + kiểm + ký, không đẩy lên R2
  publish  <staging|prod> [--dry-run]
                                   đóng gói content/<app>/ và đẩy lên R2
  promote                          chép manifest staging hiện tại sang prod
  bundle   [env] [--out DIR]        chép bản đang chạy (mặc định prod) vào
                                   assets/remote_content/ để đóng kèm bản
                                   build (chạy trước mỗi lần build phát hành)
  export   [env] --out DIR         dựng bản sao tĩnh (v1/<app>/...) của bản
                                   đang chạy để host dự phòng
  rollback <staging|prod> <version>
                                   dùng lại manifest version cũ
  kill     <staging|prod> <id> [app_lt]
                                   tắt khẩn cấp (vd. slots/home.notice, *)
  status   <staging|prod> [--json] in manifest đang chạy

Ký manifest:
  keygen   [--out FILE]            tạo key Ed25519 (một lần, trên máy publish)
  verify   <manifest.json> [--keys K1,K2]
                                   kiểm chữ ký (mặc định đọc .env)

Chuỗi (gen-l10n):
  gen-l10n [--check]               sinh lớp Remote<AppLocalizations>

Tích hợp vào app (mặc định chỉ in kế hoạch, thêm --write để ghi):
  doctor                           kiểm mức sẵn sàng (chỉ đọc)
  init [--app ID] [--host-file F] [--package DIR] [--write]
                                   thêm package, RemoteHost, gọi init trong
                                   main, content.json mẫu, khóa .env
  wrap-routes [--file F,..] [--include id,..] [--skip id,..] [--replaceable id,..] [--write]
                                   bọc GetPage bằng RemoteScreenView (màn có
                                   chức năng native: khoá giữ native) + thêm
                                   RemoteRoutes.page()

Tham số chung:
  --app ID      mã app (mặc định CONTENT_APP_ID hoặc thư mục duy nhất trong content/)
  --root DIR    thư mục gốc app (mặc định thư mục hiện tại)
  --yes         không hỏi xác nhận khi đụng tới prod (hoặc CONTENT_YES=1)

Biến môi trường: WRANGLER (mặc định "npx wrangler"), CONTENT_R2_BUCKET
(app-content), CONTENT_SIGNING_KEY_FILE, CONTENT_REQUIRE_SIGNING=1.''';

Future<int> runCli(List<String> arguments) async {
  try {
    final args = CliArgs.parse(arguments);
    final command = args.at(0);
    if (command == null || command == 'help' || args.flag('help')) {
      stdout.writeln(_usage);
      return command == null ? 64 : 0;
    }
    switch (command) {
      case 'doctor':
        return await runDoctor(args);
      case 'init':
        return await runInit(args);
      case 'wrap-routes':
        return await runWrapRoutes(args);
      case 'build':
        return await _build(args);
      case 'publish':
        await _publisher(
          args,
        ).publish(requireEnv(args.at(1)), dryRun: args.flag('dry-run'));
        return 0;
      case 'bundle':
        return await _bundle(args);
      case 'export':
        return await _export(args);
      case 'promote':
        await _publisher(args).promote();
        return 0;
      case 'rollback':
        final target = int.tryParse(args.at(2) ?? '');
        if (target == null) {
          throw const CliException('Cần số version để rollback', 64);
        }
        await _publisher(args).rollback(requireEnv(args.at(1)), target);
        return 0;
      case 'kill':
        final id = args.at(2);
        if (id == null || id.isEmpty) {
          throw const CliException(
            'Cần id, vd: slots/home.notice hoặc strings/vi hoặc *',
            64,
          );
        }
        await _publisher(
          args,
        ).kill(requireEnv(args.at(1)), id, appLt: args.at(3));
        return 0;
      case 'status':
        final manifest = await _publisher(args).status(requireEnv(args.at(1)));
        stdout.writeln(
          args.flag('json')
              ? jsonEncode(manifest)
              : prettyJson.convert(manifest),
        );
        return 0;
      case 'keygen':
        return await _keygen(args);
      case 'verify':
        return await _verify(args);
      case 'gen-l10n':
        final root = Directory(args['root'] ?? Directory.current.path);
        return generateL10nOverlay(root, check: args.flag('check')) ? 0 : 1;
      default:
        throw CliException('Lệnh không rõ: $command. Xem: help', 64);
    }
  } on CliException catch (error) {
    stderr.writeln(error.message);
    return error.code;
  }
}

Future<int> _bundle(CliArgs args) async {
  final project = ContentProject.resolve(args);
  final env = requireEnv(args.at(1) ?? 'prod');
  final snapshot = await fetchLiveSnapshot(
    project,
    env,
    warn: (message) => stderr.writeln('⚠ $message'),
  );
  final dir = Directory(
    args['out'] ?? '${project.root.path}/${ContentConfig.defaultBundleDir}',
  );
  writeBundle(snapshot, dir);
  stdout.writeln(
    'Đã đóng kèm ${project.app}/$env v${snapshot.version} '
    '(${snapshot.objects.length} file, từ ${snapshot.source.host}) vào ${dir.path}',
  );
  final pubspec = File('${project.root.path}/pubspec.yaml');
  final assetLine = ContentConfig.defaultBundleDir;
  if (args['out'] == null &&
      pubspec.existsSync() &&
      !pubspec.readAsStringSync().contains(assetLine)) {
    stderr.writeln(
      '⚠ pubspec.yaml chưa khai báo asset "$assetLine" (flutter: assets:), '
      'bản build sẽ không có snapshot.',
    );
  }
  return 0;
}

Future<int> _export(CliArgs args) async {
  final project = ContentProject.resolve(args);
  final out = args['out'];
  if (out == null) {
    throw const CliException('Cách dùng: export [env] --out DIR', 64);
  }
  final envs = args.at(1) == null
      ? const ['prod', 'staging']
      : [requireEnv(args.at(1))];
  final tree = MirrorTree(Directory(out).absolute, project.app);
  for (final env in envs) {
    final LiveSnapshot snapshot;
    try {
      snapshot = await fetchLiveSnapshot(
        project,
        env,
        warn: (message) => stderr.writeln('⚠ $message'),
      );
    } on CliException catch (error) {
      if (envs.length == 1) {
        rethrow;
      }
      stderr.writeln('Bỏ qua $env: ${error.message}');
      continue;
    }
    tree.writeSnapshot(snapshot);
    stdout.writeln(
      'Đã xuất ${project.app}/$env v${snapshot.version} '
      '(${snapshot.objects.length} file) vào ${tree.root.path}',
    );
  }
  return 0;
}

Publisher _publisher(CliArgs args) =>
    Publisher(ContentProject.resolve(args), assumeYes: args.flag('yes'));

Future<int> _build(CliArgs args) async {
  final project = ContentProject.resolve(args);
  final env = requireEnv(args.at(1));
  final version = args['version'] == null
      ? null
      : int.tryParse(args['version']!) ??
            (throw const CliException('--version phải là số', 64));
  final output = buildManifest(project, env: env, version: version);
  for (final warning in output.warnings) {
    stderr.writeln('CẢNH BÁO: $warning');
  }
  final out = Directory(args['out'] ?? '${project.workDir.path}/$env');
  await writeBuild(project, output, out);
  stdout.writeln(
    'Đã đóng gói ${project.app}/$env v${output.version} '
    '(${output.objects.length} file) vào ${out.path}',
  );
  return 0;
}

Future<int> _keygen(CliArgs args) async {
  final project = ContentProject.resolve(args);
  final key = await generateSigningKey(project.app, out: args['out']);
  stdout
    ..writeln('Private key: ${key.file.path}  (giữ bí mật, sao lưu an toàn)')
    ..writeln('Key id:      ${key.kid}')
    ..writeln('Public key:  ${key.publicKey}')
    ..writeln()
    ..writeln('Thêm vào .env của app:')
    ..writeln('CONTENT_PUBLIC_KEYS=${key.publicKey}');
  return 0;
}

Future<int> _verify(CliArgs args) async {
  final path = args.at(1);
  if (path == null) {
    throw const CliException('Cách dùng: verify <manifest.json>', 64);
  }
  final root = Directory(args['root'] ?? Directory.current.path);
  final rawKeys = args['keys'] ?? readDotEnv(root)['CONTENT_PUBLIC_KEYS'];
  if (rawKeys == null || rawKeys.isEmpty) {
    throw const CliException(
      'Không có public key (truyền --keys hoặc thêm CONTENT_PUBLIC_KEYS vào .env)',
      78,
    );
  }
  final manifest =
      jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
  final ok = await verifyManifestSignature(manifest, parsePublicKeys(rawKeys));
  final kid = (manifest['signature'] as Map?)?['kid'];
  stdout.writeln(
    ok ? 'Chữ ký hợp lệ (key $kid)' : 'Chữ ký KHÔNG hợp lệ hoặc thiếu',
  );
  return ok ? 0 : 1;
}

/// Đọc `.env` (KEY=VALUE, bỏ dòng `#`, bỏ nháy).
Map<String, String> readDotEnv(Directory root) {
  final file = File('${root.path}/.env');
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
    if (eq <= 0) {
      continue;
    }
    values[trimmed.substring(0, eq).trim()] = trimmed
        .substring(eq + 1)
        .trim()
        .replaceAll(RegExp(r'''^["']|["']$'''), '');
  }
  return values;
}
