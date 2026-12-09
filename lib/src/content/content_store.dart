import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'content_config.dart';
import 'env_override_store.dart';

/// Lưu manifest và file nội dung trên đĩa.
///
/// ```
/// <app support>/remote_content/
///   objects/<sha256>.json        dùng chung cho mọi môi trường
///   <env>/manifest.json          manifest cuối cùng đã kiểm tra xong
///   <env>/etag                   ETag của manifest để gửi If-None-Match
///   env_override                 môi trường QA chọn (xem [envOverrideStore])
/// ```
class ContentStore {
  ContentStore(this._root);

  final Directory _root;

  static Future<ContentStore> open() async {
    final support = await getApplicationSupportDirectory();
    final root = Directory('${support.path}/remote_content');
    await Directory('${root.path}/objects').create(recursive: true);
    return ContentStore(root);
  }

  File _objectFile(String sha256) => File('${_root.path}/objects/$sha256.json');

  File _manifestFile(ContentEnv env) =>
      File('${_root.path}/${env.name}/manifest.json');

  File _etagFile(ContentEnv env) => File('${_root.path}/${env.name}/etag');

  /// Lưu môi trường QA chọn ngay trong thư mục cache.
  EnvOverrideStore get envOverrideStore =>
      _FileEnvOverrideStore(File('${_root.path}/env_override'));

  Future<Map<String, dynamic>?> readManifest(ContentEnv env) async {
    final file = _manifestFile(env);
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> writeManifest(
    ContentEnv env,
    Map<String, dynamic> json, {
    String? etag,
  }) async {
    await _atomicWrite(_manifestFile(env), utf8.encode(jsonEncode(json)));
    final etagFile = _etagFile(env);
    if (etag == null || etag.isEmpty) {
      if (await etagFile.exists()) {
        await etagFile.delete();
      }
    } else {
      await _atomicWrite(etagFile, utf8.encode(etag));
    }
  }

  Future<String?> readEtag(ContentEnv env) async {
    final file = _etagFile(env);
    try {
      return await file.exists() ? (await file.readAsString()).trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasObject(String sha256) => _objectFile(sha256).exists();

  /// Đọc file nội dung và kiểm lại sha256. Trả về `null` nếu thiếu hoặc
  /// hỏng (file hỏng sẽ bị xóa để lần sau tải lại).
  Future<List<int>?> readObject(String sha256) async {
    final file = _objectFile(sha256);
    try {
      if (!await file.exists()) {
        return null;
      }
      final bytes = await file.readAsBytes();
      if (sha256OfBytes(bytes) != sha256) {
        await file.delete();
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Ghi file nội dung. Người gọi phải kiểm sha256 trước.
  Future<void> writeObject(String sha256, List<int> bytes) =>
      _atomicWrite(_objectFile(sha256), bytes);

  /// Xóa các file nội dung không còn được manifest nào tham chiếu.
  Future<void> collectGarbage(Set<String> keep) async {
    final dir = Directory('${_root.path}/objects');
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) {
          continue;
        }
        final name = entity.uri.pathSegments.last;
        final sha = name.endsWith('.json')
            ? name.substring(0, name.length - 5)
            : name;
        if (!keep.contains(sha)) {
          await entity.delete();
        }
      }
    } catch (_) {
      // Dọn dẹp thất bại không ảnh hưởng tới app.
    }
  }

  Future<void> _atomicWrite(File target, List<int> bytes) async {
    await target.parent.create(recursive: true);
    final temp = File('${target.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(target.path);
  }
}

class _FileEnvOverrideStore implements EnvOverrideStore {
  _FileEnvOverrideStore(this._file);

  final File _file;

  @override
  Future<String?> read() async {
    try {
      if (!await _file.exists()) {
        return null;
      }
      final value = (await _file.readAsString()).trim();
      return value.isEmpty ? null : value;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String? value) async {
    if (value == null) {
      if (await _file.exists()) {
        await _file.delete();
      }
      return;
    }
    await _file.parent.create(recursive: true);
    await _file.writeAsString(value, flush: true);
  }
}

String sha256OfBytes(List<int> bytes) => sha256.convert(bytes).toString();
