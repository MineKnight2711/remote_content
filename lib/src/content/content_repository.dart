import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import 'content_config.dart';
import 'content_manifest.dart';
import 'content_store.dart';
import 'env_override_store.dart';
import 'manifest_signature.dart';

/// Kiểm tra JSON của slot/screen trước khi nhận vào cache.
typedef RemoteUiValidator =
    bool Function(ContentEntry entry, Map<String, dynamic> json);

/// Nội dung UI đã sẵn sàng để render.
class RemoteUiDocument {
  const RemoteUiDocument({required this.entry, required this.json});

  final ContentEntry entry;
  final Map<String, dynamic> json;
}

/// Nguồn nội dung từ xa: đọc cache trên đĩa trước, tải bản mới ở nền,
/// kiểm sha256 rồi áp dụng ngay. Mọi lỗi đều dẫn về UI/ARB có sẵn.
class ContentRepository extends GetxService with WidgetsBindingObserver {
  ContentRepository({
    required this._config,
    required ContentStore store,
    EnvOverrideStore? envOverrideStore,
    http.Client? httpClient,
  }) : _store = store,
       _envStore = envOverrideStore ?? store.envOverrideStore,
       _http = httpClient ?? http.Client();

  final ContentConfig _config;
  final ContentStore _store;
  final EnvOverrideStore _envStore;
  final http.Client _http;

  /// Tăng khi bộ chuỗi đang dùng thay đổi (bản mới, bị kill, đổi môi trường).
  final RxInt stringsRevision = 0.obs;

  /// Tăng khi nội dung slot/screen thay đổi.
  final RxInt uiRevision = 0.obs;

  late final Rx<ContentEnv> env = _config.defaultEnv.obs;

  /// Bộ kiểm tra JSON UI, do lớp render đăng ký (xem `RemoteUi.init`).
  RemoteUiValidator? uiValidator;

  ContentManifest? _active;
  final Map<String, Object?> _objects = {};
  final Set<String> _rejected = {};
  final Set<String> _sessionKills = {};
  Future<void>? _inflight;
  DateTime? _lastRefreshAt;

  ContentConfig get config => _config;
  ContentManifest? get activeManifest => _active;
  bool get isEnvOverridden => env.value != _config.defaultEnv;

  Future<ContentRepository> init() async {
    final override = ContentEnv.tryParse(await _readEnvOverride());
    if (override != null) {
      env.value = override;
    }
    await _loadFromDisk();
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh(force: true));
    return this;
  }

  Future<String?> _readEnvOverride() async {
    try {
      return await _envStore.read();
    } catch (error) {
      _log('Không đọc được môi trường đã chọn: $error');
      return null;
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _http.close();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(refresh());
    }
  }

  // ---------------------------------------------------------------------------
  // Đọc nội dung
  // ---------------------------------------------------------------------------

  /// Bản ghi đè chuỗi cho [languageCode], hoặc `null` nếu không có/bị tắt.
  Map<String, String>? strings(String languageCode) {
    final entry = _active?.entry(ContentKind.strings, languageCode);
    if (entry == null || !_isUsable(entry)) {
      return null;
    }
    final value = _objects[entry.sha256];
    return value is Map<String, String> ? value : null;
  }

  RemoteUiDocument? slot(String id) => _ui(ContentKind.slots, id);

  RemoteUiDocument? screen(String id) => _ui(ContentKind.screens, id);

  /// Mục màn hình trong manifest đang dùng, kể cả khi không render được
  /// (bị kill, sai phiên bản…), để đọc `auth` và `fallback_route`.
  ContentEntry? screenEntry(String id) =>
      _active?.entry(ContentKind.screens, id);

  RemoteUiDocument? _ui(ContentKind kind, String id) {
    final entry = _active?.entry(kind, id);
    if (entry == null || !_isUsable(entry)) {
      return null;
    }
    final value = _objects[entry.sha256];
    return value is Map<String, dynamic>
        ? RemoteUiDocument(entry: entry, json: value)
        : null;
  }

  /// Lớp render gọi khi một mục bị lỗi lúc render: tắt mục đó tới hết phiên.
  void reportRenderFailure(String key, Object error) {
    _log('Render lỗi $key: $error');
    if (_sessionKills.add(key)) {
      uiRevision.value++;
    }
  }

  bool _isUsable(ContentEntry entry) {
    final manifest = _active;
    if (manifest == null) {
      return false;
    }
    final appVersion = _config.appVersion;
    if (!entry.supportsAppVersion(appVersion) ||
        manifest.isKilled(entry.key, appVersion) ||
        _sessionKills.contains(entry.key) ||
        _rejected.contains(entry.sha256) ||
        !_objects.containsKey(entry.sha256)) {
      return false;
    }
    if (entry.kind != ContentKind.strings) {
      if (entry.schema > ContentConfig.supportedUiSchema ||
          !ContentConfig.supportedEngines.contains(entry.engine ?? 'stac')) {
        return false;
      }
    }
    return true;
  }

  // ---------------------------------------------------------------------------
  // Đổi môi trường (công tắc ẩn cho QA, xem ContentEnvTapSwitch)
  // ---------------------------------------------------------------------------

  Future<void> switchEnv(ContentEnv next) async {
    if (next == env.value) {
      return;
    }
    await _envStore.write(next == _config.defaultEnv ? null : next.name);
    env.value = next;
    _active = null;
    _objects.clear();
    _rejected.clear();
    _sessionKills.clear();
    await _loadFromDisk();
    _bumpAll();
    await refresh(force: true);
  }

  // ---------------------------------------------------------------------------
  // Tải bản mới
  // ---------------------------------------------------------------------------

  Future<void> refresh({bool force = false}) {
    if (!_config.enabled) {
      return Future.value();
    }
    final last = _lastRefreshAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < ContentConfig.refreshInterval) {
      return Future.value();
    }
    return _inflight ??= _refresh().whenComplete(() => _inflight = null);
  }

  Future<void> _refresh() async {
    final currentEnv = env.value;
    _lastRefreshAt = DateTime.now();
    try {
      final etag = _active == null ? null : await _store.readEtag(currentEnv);
      final response = await _http
          .get(
            _config.manifestUri(currentEnv),
            headers: {'If-None-Match': ?etag},
          )
          .timeout(ContentConfig.requestTimeout);

      if (response.statusCode == 304 || currentEnv != env.value) {
        return;
      }
      if (response.statusCode != 200) {
        _log('Manifest HTTP ${response.statusCode}');
        return;
      }
      if (response.bodyBytes.length > ContentConfig.maxObjectBytes) {
        _log('Manifest quá lớn');
        return;
      }

      final raw = jsonDecode(utf8.decode(response.bodyBytes));
      if (raw is! Map<String, dynamic>) {
        return;
      }
      if (!await _signatureOk(raw)) {
        _log('Manifest không có chữ ký hợp lệ, bỏ qua');
        return;
      }
      final manifest = ContentManifest.fromJson(raw);
      if (!_acceptable(manifest, currentEnv)) {
        return;
      }

      final current = _active;
      if (current != null && manifest.version < current.version) {
        _log(
          'Bỏ qua manifest cũ hơn (${manifest.version} < ${current.version})',
        );
        return;
      }

      // Luật kill có hiệu lực ngay, kể cả khi tải file bên dưới thất bại.
      if (current != null && manifest.version > current.version) {
        _active = ContentManifest(
          schema: current.schema,
          version: current.version,
          env: current.env,
          entries: current.entries,
          kill: manifest.kill,
          api: current.api,
        );
        _bumpAll();
      }

      final complete = await _downloadObjects(manifest);
      if (!complete || currentEnv != env.value) {
        // Lỗi mạng: giữ bản đang dùng, lần sau thử lại.
        return;
      }

      await _store.writeManifest(
        currentEnv,
        raw,
        etag: response.headers['etag'],
      );
      await _activate(manifest);
      await _store.collectGarbage(await _referencedShas());
    } catch (error) {
      _log('Refresh lỗi: $error');
    }
  }

  Future<bool> _signatureOk(Map<String, dynamic> raw) async {
    if (!_config.requiresSignature) {
      return true;
    }
    try {
      return await verifyManifestSignature(raw, _config.publicKeys);
    } catch (error) {
      _log('Kiểm chữ ký lỗi: $error');
      return false;
    }
  }

  bool _acceptable(ContentManifest manifest, ContentEnv expectedEnv) {
    if (manifest.schema > ContentConfig.supportedManifestSchema) {
      _log('Manifest schema ${manifest.schema} chưa được hỗ trợ');
      return false;
    }
    if (manifest.env != expectedEnv.name) {
      _log('Manifest sai môi trường: ${manifest.env}');
      return false;
    }
    return true;
  }

  /// Tải các file còn thiếu. Trả về `false` khi gặp lỗi mạng (thử lại sau).
  /// File sai sha256 hoặc sai định dạng bị đánh dấu `_rejected`, không chặn
  /// các mục khác.
  Future<bool> _downloadObjects(ContentManifest manifest) async {
    final appVersion = _config.appVersion;
    final needed = manifest.entries.values.where(
      (entry) =>
          entry.supportsAppVersion(appVersion) &&
          !manifest.isKilled(entry.key, appVersion),
    );

    for (final entry in needed) {
      if (await _store.hasObject(entry.sha256)) {
        continue;
      }
      final http.Response response;
      try {
        response = await _http
            .get(_config.objectUri(entry.sha256))
            .timeout(ContentConfig.requestTimeout);
      } catch (error) {
        _log('Tải ${entry.key} lỗi: $error');
        return false;
      }
      if (response.statusCode != 200) {
        _log('Tải ${entry.key} HTTP ${response.statusCode}');
        return false;
      }
      final bytes = response.bodyBytes;
      if (bytes.length > ContentConfig.maxObjectBytes ||
          sha256OfBytes(bytes) != entry.sha256) {
        _log('File ${entry.key} sai sha256 hoặc quá lớn');
        _rejected.add(entry.sha256);
        continue;
      }
      if (_decode(entry, bytes) == null) {
        _log('File ${entry.key} sai định dạng');
        _rejected.add(entry.sha256);
        continue;
      }
      await _store.writeObject(entry.sha256, bytes);
    }
    return true;
  }

  Future<void> _activate(ContentManifest manifest) async {
    final previous = _active;
    final objects = <String, Object?>{};
    for (final entry in manifest.entries.values) {
      if (objects.containsKey(entry.sha256)) {
        continue;
      }
      final bytes = await _store.readObject(entry.sha256);
      if (bytes == null) {
        continue;
      }
      final decoded = _decode(entry, bytes);
      if (decoded != null) {
        objects[entry.sha256] = decoded;
      }
    }

    _active = manifest;
    _objects
      ..clear()
      ..addAll(objects);
    _sessionKills.clear();

    final stringsChanged = !_sameStrings(previous, manifest);
    if (stringsChanged) {
      stringsRevision.value++;
    }
    uiRevision.value++;
    _log('Đã áp dụng manifest ${manifest.env} v${manifest.version}');
  }

  Future<void> _loadFromDisk() async {
    final raw = await _store.readManifest(env.value);
    if (raw == null) {
      return;
    }
    if (!await _signatureOk(raw)) {
      _log('Manifest trên đĩa không có chữ ký hợp lệ, bỏ qua');
      return;
    }
    try {
      final manifest = ContentManifest.fromJson(raw);
      if (_acceptable(manifest, env.value)) {
        await _activate(manifest);
      }
    } catch (error) {
      _log('Manifest trên đĩa hỏng: $error');
    }
  }

  Object? _decode(ContentEntry entry, List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (entry.kind == ContentKind.strings) {
        if (decoded is! Map) {
          return null;
        }
        final result = <String, String>{};
        for (final MapEntry(:key, :value) in decoded.entries) {
          if (key is String && value is String && !key.startsWith('@')) {
            result[key] = value;
          }
        }
        return result;
      }
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      final validator = uiValidator;
      if (validator != null && !validator(entry, decoded)) {
        return null;
      }
      return decoded;
    } catch (_) {
      return null;
    }
  }

  bool _sameStrings(ContentManifest? a, ContentManifest b) {
    if (a == null) {
      return !b.entries.values.any((e) => e.kind == ContentKind.strings);
    }
    String signature(ContentManifest m) {
      final parts =
          m.entries.values
              .where((e) => e.kind == ContentKind.strings)
              .map((e) => '${e.id}:${e.sha256}')
              .toList()
            ..sort();
      return parts.join(',');
    }

    return signature(a) == signature(b);
  }

  /// File được giữ lại: của manifest đang dùng và của môi trường còn lại
  /// (để đổi qua lại staging/prod không phải tải lại).
  Future<Set<String>> _referencedShas() async {
    final keep = <String>{
      for (final entry in _active?.entries.values ?? const <ContentEntry>[])
        entry.sha256,
    };
    for (final other in ContentEnv.values.where((e) => e != env.value)) {
      final raw = await _store.readManifest(other);
      if (raw == null) {
        continue;
      }
      try {
        keep.addAll(
          ContentManifest.fromJson(raw).entries.values.map((e) => e.sha256),
        );
      } catch (_) {
        // Manifest hỏng thì không cần giữ file của nó.
      }
    }
    return keep;
  }

  void _bumpAll() {
    stringsRevision.value++;
    uiRevision.value++;
  }

  void _log(String message) {
    developer.log(message, name: 'RemoteContent');
  }
}
