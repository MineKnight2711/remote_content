import 'app_version.dart';

/// Loại nội dung trong manifest. Khóa đầy đủ có dạng `<kind>/<id>`,
/// ví dụ `strings/vi`, `slots/home.notice`, `screens/promo`.
enum ContentKind { strings, slots, screens }

final _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');

class ContentManifestException implements Exception {
  const ContentManifestException(this.message);

  final String message;

  @override
  String toString() => 'ContentManifestException: $message';
}

/// Một mục nội dung trỏ tới file bất biến `objects/<sha256>.json`.
class ContentEntry {
  const ContentEntry({
    required this.kind,
    required this.id,
    required this.sha256,
    this.minApp,
    this.maxApp,
    this.schema = 1,
    this.engine,
    this.requiresAuth = true,
    this.fallbackRoute,
  });

  factory ContentEntry.fromJson(
    ContentKind kind,
    String id,
    Map<String, dynamic> json,
  ) {
    final sha = json['sha256'];
    if (sha is! String || !_sha256Pattern.hasMatch(sha)) {
      throw ContentManifestException(
        'Mục ${kind.name}/$id thiếu sha256 hợp lệ',
      );
    }
    final schema = json['schema'];
    return ContentEntry(
      kind: kind,
      id: id,
      sha256: sha,
      minApp: _optionalString(json['min_app']),
      maxApp: _optionalString(json['max_app']),
      schema: schema is int ? schema : 1,
      engine: _optionalString(json['engine']),
      requiresAuth: json['auth'] != false,
      fallbackRoute: _optionalString(json['fallback_route']),
    );
  }

  final ContentKind kind;
  final String id;
  final String sha256;
  final String? minApp;
  final String? maxApp;
  final int schema;
  final String? engine;

  /// Chỉ cho màn hình: cần đăng nhập mới mở được (mặc định `true`).
  final bool requiresAuth;

  /// Chỉ cho màn hình: route native mở thay khi màn từ xa không dùng được.
  final String? fallbackRoute;

  String get key => '${kind.name}/$id';

  bool supportsAppVersion(String appVersion) {
    final min = minApp;
    if (min != null && compareAppVersions(appVersion, min) < 0) {
      return false;
    }
    final max = maxApp;
    if (max != null && compareAppVersions(appVersion, max) > 0) {
      return false;
    }
    return true;
  }

  Map<String, dynamic> toJson() => {
    'sha256': sha256,
    if (minApp != null) 'min_app': minApp,
    if (maxApp != null) 'max_app': maxApp,
    if (kind != ContentKind.strings) 'schema': schema,
    if (engine != null) 'engine': engine,
    if (kind == ContentKind.screens) 'auth': requiresAuth,
    if (fallbackRoute != null) 'fallback_route': fallbackRoute,
  };
}

/// Luật tắt nội dung. `id` là khóa đầy đủ, hỗ trợ `*` (tất cả) và
/// `slots/*` (mọi mục cùng loại). `appLt` giới hạn luật cho các bản app
/// thấp hơn phiên bản đó.
class KillRule {
  const KillRule({required this.id, this.appLt});

  factory KillRule.fromJson(Object? json) {
    if (json is String && json.trim().isNotEmpty) {
      return KillRule(id: json.trim());
    }
    if (json is Map) {
      final id = json['id'];
      if (id is String && id.trim().isNotEmpty) {
        return KillRule(id: id.trim(), appLt: _optionalString(json['app_lt']));
      }
    }
    throw const ContentManifestException('Luật kill không hợp lệ');
  }

  final String id;
  final String? appLt;

  bool matches(String key, String appVersion) {
    final lt = appLt;
    if (lt != null && compareAppVersions(appVersion, lt) >= 0) {
      return false;
    }
    if (id == '*' || id == key) {
      return true;
    }
    if (id.endsWith('/*')) {
      return key.startsWith(id.substring(0, id.length - 1));
    }
    return false;
  }

  Object toJson() => appLt == null ? id : {'id': id, 'app_lt': appLt};
}

/// Endpoint API mà layout trong manifest được gọi (`appData`, `apiSubmit`).
/// App chỉ tin danh sách này khi bật `RemoteApi.trustSignedContent` và bắt
/// buộc chữ ký manifest; ngược lại chỉ dùng danh sách trong mã app.
class ContentApiPolicy {
  const ContentApiPolicy({this.read = const {}, this.write = const {}});

  factory ContentApiPolicy.fromJson(Object? json) {
    if (json == null) {
      return none;
    }
    if (json is! Map) {
      throw const ContentManifestException('Mục api phải là object');
    }
    Set<String> names(String key) {
      final value = json[key];
      if (value == null) {
        return const {};
      }
      if (value is! List || value.any((e) => e is! String || e.isEmpty)) {
        throw ContentManifestException('api.$key phải là danh sách chuỗi');
      }
      return Set.unmodifiable(value.cast<String>());
    }

    return ContentApiPolicy(read: names('read'), write: names('write'));
  }

  static const none = ContentApiPolicy();

  final Set<String> read;
  final Set<String> write;

  bool get isEmpty => read.isEmpty && write.isEmpty;

  Map<String, dynamic> toJson() => {
    if (read.isNotEmpty) 'read': read.toList()..sort(),
    if (write.isNotEmpty) 'write': write.toList()..sort(),
  };
}

class ContentManifest {
  const ContentManifest({
    required this.schema,
    required this.version,
    required this.env,
    required this.entries,
    required this.kill,
    this.api = ContentApiPolicy.none,
  });

  factory ContentManifest.fromJson(Map<String, dynamic> json) {
    final schema = json['schema'];
    final version = json['version'];
    final env = json['env'];
    if (schema is! int || version is! int || env is! String) {
      throw const ContentManifestException('Manifest thiếu schema/version/env');
    }

    final entries = <String, ContentEntry>{};
    for (final kind in ContentKind.values) {
      final section = json[kind.name];
      if (section == null) {
        continue;
      }
      if (section is! Map) {
        throw ContentManifestException('Mục ${kind.name} phải là object');
      }
      section.forEach((id, value) {
        if (id is! String || value is! Map) {
          throw ContentManifestException('Mục ${kind.name}/$id không hợp lệ');
        }
        final entry = ContentEntry.fromJson(
          kind,
          id,
          Map<String, dynamic>.from(value),
        );
        entries[entry.key] = entry;
      });
    }

    final rawKill = json['kill'];
    final kill = rawKill is List
        ? rawKill.map(KillRule.fromJson).toList(growable: false)
        : const <KillRule>[];

    return ContentManifest(
      schema: schema,
      version: version,
      env: env,
      entries: entries,
      kill: kill,
      api: ContentApiPolicy.fromJson(json['api']),
    );
  }

  final int schema;
  final int version;
  final String env;

  /// Theo khóa đầy đủ `<kind>/<id>`.
  final Map<String, ContentEntry> entries;
  final List<KillRule> kill;

  /// Endpoint API khai báo trong `policy.api` của content.json lúc build.
  final ContentApiPolicy api;

  ContentEntry? entry(ContentKind kind, String id) =>
      entries['${kind.name}/$id'];

  bool isKilled(String key, String appVersion) =>
      kill.any((rule) => rule.matches(key, appVersion));

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{
      'schema': schema,
      'version': version,
      'env': env,
    };
    for (final kind in ContentKind.values) {
      final section = <String, dynamic>{};
      for (final entry in entries.values.where((e) => e.kind == kind)) {
        section[entry.id] = entry.toJson();
      }
      json[kind.name] = section;
    }
    json['kill'] = kill.map((rule) => rule.toJson()).toList();
    if (!api.isEmpty) {
      json['api'] = api.toJson();
    }
    return json;
  }
}

String? _optionalString(Object? value) {
  if (value is String && value.trim().isNotEmpty) {
    return value.trim();
  }
  return null;
}
