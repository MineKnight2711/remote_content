import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../content/content_config.dart';
import '../content/manifest_signature.dart';
import 'build.dart';
import 'cli.dart' show readDotEnv;
import 'project.dart';

/// Nội dung đang chạy của một môi trường: manifest (đã ký) và các file nó
/// tham chiếu, lấy qua HTTP từ `CONTENT_BASE_URL` giống như app.
class LiveSnapshot {
  const LiveSnapshot({
    required this.env,
    required this.manifest,
    required this.manifestBytes,
    required this.objects,
    required this.source,
  });

  final String env;
  final Map<String, dynamic> manifest;

  /// Bytes nguyên bản của manifest (giữ nguyên để chữ ký không đổi).
  final List<int> manifestBytes;
  final Map<String, List<int>> objects;
  final Uri source;

  int get version => (manifest['version'] as num).toInt();
}

/// Giá trị cấu hình: biến môi trường trước, rồi `.env` của app.
String? projectSetting(ContentProject project, String key) {
  final value = Platform.environment[key] ?? readDotEnv(project.root)[key];
  return value == null || value.trim().isEmpty ? null : value.trim();
}

/// Tải bản đang chạy của [env] (thử lần lượt các địa chỉ trong
/// `CONTENT_BASE_URL`), kiểm chữ ký theo `CONTENT_PUBLIC_KEYS` và sha256 của
/// từng file.
Future<LiveSnapshot> fetchLiveSnapshot(
  ContentProject project,
  String env, {
  http.Client? client,
  void Function(String message)? warn,
}) async {
  final bases = ContentConfig.parseBaseUrls(
    projectSetting(project, 'CONTENT_BASE_URL') ?? '',
  );
  if (bases.isEmpty) {
    throw const CliException(
      'Thiếu CONTENT_BASE_URL (https) trong .env hoặc biến môi trường',
      78,
    );
  }
  final keys = parsePublicKeys(
    projectSetting(project, 'CONTENT_PUBLIC_KEYS') ?? '',
  );
  final http_ = client ?? http.Client();
  final errors = <String>[];
  try {
    for (final base in bases) {
      final manifestUri = base.resolve('v1/${project.app}/$env/manifest.json');
      final http.Response response;
      try {
        response = await http_
            .get(manifestUri)
            .timeout(const Duration(seconds: 20));
      } catch (error) {
        errors.add('$manifestUri: $error');
        continue;
      }
      if (response.statusCode != 200) {
        errors.add('$manifestUri: HTTP ${response.statusCode}');
        continue;
      }
      final Map<String, dynamic> manifest;
      try {
        manifest =
            jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      } catch (error) {
        errors.add('$manifestUri: JSON lỗi');
        continue;
      }
      if (manifest['env'] != env) {
        errors.add('$manifestUri: manifest của "${manifest['env']}"');
        continue;
      }
      if (keys.isEmpty) {
        warn?.call(
          'Không có CONTENT_PUBLIC_KEYS: không kiểm được chữ ký manifest.',
        );
      } else if (!await verifyManifestSignature(manifest, keys)) {
        errors.add('$manifestUri: chữ ký không hợp lệ');
        continue;
      }

      final objects = <String, List<int>>{};
      for (final sha in referencedShas(manifest)) {
        final bytes = await _fetchObject(http_, project.app, sha, [
          base,
          ...bases.where((url) => url != base),
        ]);
        if (bytes == null) {
          throw CliException(
            'Không tải được file $sha của $env (manifest v${manifest['version']})',
            69,
          );
        }
        objects[sha] = bytes;
      }
      return LiveSnapshot(
        env: env,
        manifest: manifest,
        manifestBytes: response.bodyBytes,
        objects: objects,
        source: base,
      );
    }
  } finally {
    if (client == null) {
      http_.close();
    }
  }
  throw CliException(
    'Không lấy được manifest $env:\n${errors.map((e) => '  - $e').join('\n')}',
    69,
  );
}

Future<List<int>?> _fetchObject(
  http.Client client,
  String app,
  String sha,
  List<Uri> bases,
) async {
  for (final base in bases) {
    try {
      final response = await client
          .get(base.resolve('v1/$app/o/$sha.json'))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 200 &&
          sha256.convert(response.bodyBytes).toString() == sha) {
        return response.bodyBytes;
      }
    } catch (_) {
      // Thử địa chỉ kế tiếp.
    }
  }
  return null;
}

/// sha256 của mọi file mà [manifest] tham chiếu.
Set<String> referencedShas(Map<String, dynamic> manifest) => {
  for (final kind in contentKinds)
    for (final entry in ((manifest[kind] as Map?) ?? const {}).values)
      if (entry is Map && entry['sha256'] is String) entry['sha256'] as String,
};

/// Ghi snapshot đóng kèm vào [dir] (một thư mục phẳng để khai báo asset một
/// dòng): `manifest.<env>.json` và `<sha256>.json`. File cũ không còn được
/// manifest nào trong thư mục tham chiếu sẽ bị xoá.
void writeBundle(LiveSnapshot snapshot, Directory dir) {
  dir.createSync(recursive: true);
  File(
    '${dir.path}/manifest.${snapshot.env}.json',
  ).writeAsBytesSync(snapshot.manifestBytes);
  for (final MapEntry(key: sha, value: bytes) in snapshot.objects.entries) {
    final file = File('${dir.path}/$sha.json');
    if (!file.existsSync()) {
      file.writeAsBytesSync(bytes);
    }
  }
  final keep = <String>{};
  for (final entity in dir.listSync()) {
    final name = entity.uri.pathSegments.last;
    if (entity is File && RegExp(r'^manifest\.\w+\.json$').hasMatch(name)) {
      keep.addAll(
        referencedShas(
          jsonDecode(entity.readAsStringSync()) as Map<String, dynamic>,
        ),
      );
    }
  }
  for (final entity in dir.listSync()) {
    final match = RegExp(
      r'^([a-f0-9]{64})\.json$',
    ).firstMatch(entity.uri.pathSegments.last);
    if (entity is File && match != null && !keep.contains(match.group(1))) {
      entity.deleteSync();
    }
  }
}

/// Bản sao tĩnh cùng cấu trúc với Worker (`v1/<app>/<env>/manifest.json`,
/// `v1/<app>/o/<sha>.json`) để host ở bất kỳ đâu (Firebase Hosting, GitHub
/// Pages, S3, server riêng). File cũ được giữ cho bản app cũ.
class MirrorTree {
  MirrorTree(this.root, this.app);

  final Directory root;
  final String app;

  void writeObject(String sha, List<int> bytes) {
    final file = File('${root.path}/v1/$app/o/$sha.json');
    if (!file.existsSync()) {
      file
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    }
  }

  void writeManifest(String env, List<int> bytes) {
    File('${root.path}/v1/$app/$env/manifest.json')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
  }

  void writeSnapshot(LiveSnapshot snapshot) {
    snapshot.objects.forEach(writeObject);
    writeManifest(snapshot.env, snapshot.manifestBytes);
  }

  /// `CONTENT_MIRROR_DIR` (biến môi trường hoặc `.env`), hoặc `null`.
  static MirrorTree? fromSettings(ContentProject project) {
    final path = projectSetting(project, 'CONTENT_MIRROR_DIR');
    if (path == null) {
      return null;
    }
    final dir = Directory(path);
    return MirrorTree(
      dir.isAbsolute ? dir : Directory('${project.root.path}/$path'),
      project.app,
    );
  }
}
