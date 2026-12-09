import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../blocks.dart';
import 'project.dart';
import 'requirements.dart';
import 'signing.dart';

/// Action có sẵn trong package (khớp `RemoteActions.builtIns` +
/// `RemoteActions.safeBuiltIns`). Action riêng của app khai báo trong
/// `content.json` → `policy.actions`.
const builtInActions = {
  'navigate',
  'back',
  'openRemote',
  'openUrl',
  'call',
  'toast',
  'copy',
  'none',
  'multiAction',
  'delay',
  'validateForm',
  RemoteBlocks.submit,
};

/// Widget Stac bị chặn (khớp `StacEngine.blockedWidgets`).
const blockedWidgets = {'dynamicView', 'networkWidget'};

/// Widget có sẵn của Stac có tên bắt đầu bằng `app` (không phải thành phần
/// native của app).
const stacAppPrefixedWidgets = {'appBar'};

const contentKinds = ['strings', 'slots', 'screens'];
const maxObjectBytes = 512 * 1024;
final screenIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

/// Chính sách đọc từ `content.json`:
///
/// ```json
/// "policy": {
///   "actions": ["selectTab"],
///   "routes": ["/inventory", "/create-order"],
///   "components": ["appLoginButton"],
///   "api": {"read": ["12"], "write": ["17"]},
///   "formatters": ["phone"]
/// }
/// ```
///
/// - `actions`: action riêng của app (`RemoteHost.actions`).
/// - `routes`: route native mở được (`RemoteHost.allowedRoutes`); kiểm cả
///   `navigate` lẫn `fallback_route`. Bỏ trống thì không kiểm.
/// - `components`: thành phần native (`RemoteHost.components`). Bỏ trống
///   thì không kiểm tên `app…`.
/// - `api`: endpoint mà `appData` (`read`) và `apiSubmit` (`write`) được
///   gọi. Được ghi vào manifest đã ký; app bật `trustSignedContent` thì
///   nhận thêm các endpoint này ngoài danh sách trong mã.
/// - `formatters`: định dạng riêng của app (`RemoteHost.formatters`).
class ContentPolicy {
  ContentPolicy({
    required this.actions,
    required this.routes,
    required this.components,
    this.apiRead,
    this.apiWrite,
    this.formatters = RemoteBlocks.formatters,
  });

  factory ContentPolicy.fromConfig(Map<String, dynamic> config) {
    final raw = config['policy'];
    final policy = raw is Map ? raw : const {};
    Set<String>? list(String key) {
      final value = policy[key];
      return value is List ? value.whereType<String>().toSet() : null;
    }

    final api = policy['api'];
    Set<String>? apiList(String key) {
      final value = api is Map ? api[key] : null;
      return value is List ? value.whereType<String>().toSet() : null;
    }

    return ContentPolicy(
      actions: {...builtInActions, ...?list('actions')},
      routes: list('routes'),
      components: list('components'),
      apiRead: apiList('read'),
      apiWrite: apiList('write'),
      formatters: {...RemoteBlocks.formatters, ...?list('formatters')},
    );
  }

  final Set<String> actions;
  final Set<String>? routes;
  final Set<String>? components;
  final Set<String>? apiRead;
  final Set<String>? apiWrite;
  final Set<String> formatters;

  /// Mục `api` của manifest, `null` nếu không khai báo.
  Map<String, dynamic>? get apiManifest {
    final read = apiRead?.toList() ?? const <String>[];
    final write = apiWrite?.toList() ?? const <String>[];
    if (read.isEmpty && write.isEmpty) {
      return null;
    }
    return {
      if (read.isNotEmpty) 'read': read..sort(),
      if (write.isNotEmpty) 'write': write..sort(),
    };
  }

  bool isAllowedRoute(String route) {
    final allowed = routes;
    if (allowed == null || allowed.contains(route)) {
      return true;
    }
    return route.startsWith('/remote/') &&
        screenIdPattern.hasMatch(route.substring('/remote/'.length));
  }
}

class BuildOutput {
  BuildOutput({
    required this.manifest,
    required this.version,
    required this.objects,
    required this.warnings,
  });

  final Map<String, dynamic> manifest;
  final int version;

  /// sha256 → byte của file nội dung.
  final Map<String, List<int>> objects;
  final List<String> warnings;
}

/// Đóng gói `content/<app>/` cho [env]. Ném [CliException] (mã 65) kèm danh
/// sách lỗi nếu nội dung không hợp lệ. Chưa ký, chưa ghi đĩa.
BuildOutput buildManifest(
  ContentProject project, {
  required String env,
  int? version,
}) {
  final config = project.readConfig();
  final policy = ContentPolicy.fromConfig(config);
  final strings = StringsSource.fromConfig(project, config);
  final errors = <String>[];
  final warnings = <String>[];
  // requiredTypes khai báo trong mã app (màn/slot có chức năng native).
  final requirements = scanLayoutRequirements(project.root, warnings: warnings);
  if (policy.routes == null) {
    warnings.add(
      'content.json chưa có policy.routes: không kiểm được route của '
      'navigate/fallback_route trước khi publish.',
    );
  }

  final resolvedVersion =
      version ?? DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
  final manifest = <String, dynamic>{
    'schema': 1,
    'version': resolvedVersion,
    'env': env,
  };
  final objects = <String, List<int>>{};
  final remoteStrings = <String, Map>{};
  final translationUses = <String, Set<String>>{};

  for (final kind in contentKinds) {
    final section = <String, dynamic>{};
    final entries = config[kind];
    if (entries != null && entries is! Map) {
      errors.add('$kind phải là object');
      continue;
    }
    for (final MapEntry(key: id, value: raw)
        in ((entries as Map?) ?? const {}).entries) {
      if (id is! String || raw is! Map) {
        errors.add('$kind/$id: phải là object');
        continue;
      }
      final entry = Map<String, dynamic>.from(raw);
      if (kind == 'screens') {
        _validateScreenEntry(id, entry, policy, errors);
      }
      final envs = (entry['envs'] as List?)?.cast<String>();
      if (envs != null && !envs.contains(env)) {
        continue;
      }
      final relative = entry['file'];
      if (relative is! String) {
        errors.add('$kind/$id: thiếu "file"');
        continue;
      }
      final file = File('${project.sourceDir.path}/$relative');
      if (!file.existsSync()) {
        errors.add('$kind/$id: không thấy ${file.path}');
        continue;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(readJsonText(file));
      } on FormatException catch (error) {
        errors.add('$kind/$id: JSON lỗi: ${error.message}');
        continue;
      }

      if (kind == 'strings') {
        strings.validate(id, decoded, errors);
        if (decoded is Map) {
          remoteStrings[id] = decoded;
        }
      } else {
        final keys = <String>{};
        validateUi(
          '$kind/$id',
          decoded,
          policy,
          errors,
          warnings: warnings,
          translationKeys: keys,
        );
        for (final key in keys) {
          translationUses.putIfAbsent(key, () => {}).add('$kind/$id');
        }
        _checkRequirement('$kind/$id', decoded, requirements, errors);
      }

      final bytes = utf8.encode(jsonEncode(decoded));
      if (bytes.length > maxObjectBytes) {
        errors.add('$kind/$id: lớn hơn ${maxObjectBytes ~/ 1024}KB');
      }
      final sha = sha256.convert(bytes).toString();
      objects[sha] = bytes;

      section[id] = {
        'sha256': sha,
        if (entry['min_app'] != null) 'min_app': entry['min_app'],
        if (entry['max_app'] != null) 'max_app': entry['max_app'],
        if (kind != 'strings') 'schema': entry['schema'] ?? 1,
        if (kind != 'strings') 'engine': entry['engine'] ?? 'stac',
        if (kind == 'screens') 'auth': entry['auth'] ?? true,
        if (kind == 'screens' && entry['fallback_route'] != null)
          'fallback_route': entry['fallback_route'],
      };
    }
    manifest[kind] = section;
  }
  manifest['kill'] = config['kill'] ?? const [];
  _checkTranslations(
    config,
    strings,
    remoteStrings,
    translationUses,
    env,
    warnings,
  );
  final api = policy.apiManifest;
  if (api != null) {
    manifest['api'] = api;
  }

  if (errors.isNotEmpty) {
    throw CliException(
      'Nội dung không hợp lệ:\n${errors.map((e) => '  - $e').join('\n')}',
      65,
    );
  }
  return BuildOutput(
    manifest: manifest,
    version: resolvedVersion,
    objects: objects,
    warnings: warnings,
  );
}

/// Nội dung file JSON, bỏ BOM UTF-8 ở đầu (file lưu bằng một số editor
/// Windows có BOM, `jsonDecode` không đọc được).
String readJsonText(File file) {
  final text = file.readAsStringSync();
  return text.startsWith('\uFEFF') ? text.substring(1) : text;
}

/// Khoá mới chỉ dùng cho layout từ xa: không cần có trong chuỗi gốc của app.
const remoteOnlyKeyPrefix = 'remote.';

/// `{{t.<khoá>}}` phải dịch được ở mọi ngôn ngữ (`"locales"` trong
/// content.json, mặc định các ngôn ngữ trong `strings`): có trong chuỗi từ xa
/// của bản build này, hoặc trong chuỗi gốc của app (khoá `remote.*` luôn phải
/// có trong chuỗi từ xa).
void _checkTranslations(
  Map<String, dynamic> config,
  StringsSource source,
  Map<String, Map> remoteStrings,
  Map<String, Set<String>> uses,
  String env,
  List<String> warnings,
) {
  if (uses.isEmpty) {
    return;
  }
  final declared = config['locales'];
  final locales = <String>{
    if (declared is List) ...declared.whereType<String>(),
    if (declared is! List && config['strings'] is Map)
      ...(config['strings'] as Map).keys.whereType<String>(),
  };
  if (locales.isEmpty) {
    final remoteKeys = uses.keys.where(
      (key) => key.startsWith(remoteOnlyKeyPrefix),
    );
    for (final key in remoteKeys) {
      warnings.add(
        '${uses[key]!.join(', ')}: {{t.$key}} cần bản dịch trong '
        'strings/<locale>.json',
      );
    }
    return;
  }
  for (final MapEntry(:key, value: where) in uses.entries) {
    final missing = [
      for (final locale in locales)
        if (!(remoteStrings[locale]?.containsKey(key) ?? false) &&
            (key.startsWith(remoteOnlyKeyPrefix) ||
                source.hasKey(locale, key) == false))
          locale,
    ];
    if (missing.isNotEmpty) {
      warnings.add(
        '${where.join(', ')}: {{t.$key}} chưa có bản dịch '
        '${missing.join(', ')} ($env) — thêm vào strings/<locale>.json',
      );
    }
  }
}

/// Ký và ghi kết quả vào [out]: `objects/<sha>.json`, `manifest.json`,
/// `version.txt`.
Future<Map<String, dynamic>> writeBuild(
  ContentProject project,
  BuildOutput output,
  Directory out,
) async {
  if (out.existsSync()) {
    out.deleteSync(recursive: true);
  }
  Directory('${out.path}/objects').createSync(recursive: true);
  for (final MapEntry(key: sha, value: bytes) in output.objects.entries) {
    File('${out.path}/objects/$sha.json').writeAsBytesSync(bytes);
  }
  final signed = await signIfConfigured(output.manifest, project.app);
  File(
    '${out.path}/manifest.json',
  ).writeAsStringSync(prettyJson.convert(signed));
  File('${out.path}/version.txt').writeAsStringSync('${output.version}');
  return signed;
}

void _validateScreenEntry(
  String id,
  Map<String, dynamic> entry,
  ContentPolicy policy,
  List<String> errors,
) {
  if (!screenIdPattern.hasMatch(id)) {
    errors.add('screens/$id: id chỉ gồm chữ, số, . _ - (tối đa 64 ký tự)');
  }
  final auth = entry['auth'];
  if (auth != null && auth is! bool) {
    errors.add('screens/$id: "auth" phải là true/false');
  }
  final fallback = entry['fallback_route'];
  if (fallback == null) {
    return;
  }
  if (fallback is! String ||
      !fallback.startsWith('/') ||
      fallback.startsWith('/remote/') ||
      !policy.isAllowedRoute(fallback)) {
    errors.add(
      'screens/$id: fallback_route "$fallback" không nằm trong policy.routes'
      '${policy.routes == null ? '' : ' (${policy.routes!.join(', ')})'}',
    );
  }
}

/// Layout của màn/slot mà app khai báo `requiredTypes` phải có đủ các type đó
/// (thường là `appFallback`: nhúng màn native thay vì thay hẳn).
void _checkRequirement(
  String key,
  Object? decoded,
  Map<String, LayoutRequirement> requirements,
  List<String> errors,
) {
  final requirement = requirements[key];
  if (requirement == null) {
    return;
  }
  final found = <String>{};
  void walk(Object? node) {
    if (node is Map) {
      final type = node['type'];
      if (type is String) {
        found.add(type);
      }
      node.values.forEach(walk);
    } else if (node is List) {
      node.forEach(walk);
    }
  }

  walk(decoded);
  final missing = requirement.types.difference(found);
  if (missing.isEmpty) {
    return;
  }
  final hint = missing.contains(fallbackComponent)
      ? ' Màn/slot này có chức năng native (camera, form, API, trả kết quả): '
            'layout từ xa phải nhúng {"type": "$fallbackComponent"} và chỉ '
            'trang trí quanh nó.'
      : '';
  errors.add(
    '$key: thiếu ${missing.join(', ')} mà app yêu cầu '
    '(${requirement.where.join(', ')}), app sẽ bỏ qua layout này.$hint',
  );
}

/// Kiểm JSON UI: có `type`, không dùng widget bị chặn, chỉ dùng action được
/// phép, route `navigate` nằm trong policy, thành phần `app…` có trong app,
/// `appFallback` không quá một lần, khối dữ liệu gọi endpoint có trong
/// `policy.api`, định dạng `{{x|tên}}` có thật. [warnings] nhận biến
/// `{{data.*}}`/`{{item.*}}`… dùng ngoài khối gán chúng (sẽ thành rỗng).
void validateUi(
  String key,
  Object? decoded,
  ContentPolicy policy,
  List<String> errors, {
  List<String>? warnings,
  Set<String>? translationKeys,
}) {
  if (decoded is! Map || decoded['type'] is! String) {
    errors.add('$key: phải là widget JSON có "type"');
    return;
  }
  var fallbacks = 0;
  final blockNames = <String>{'data', 'item', 'index', 'response', 'error'};
  void collectNames(Object? node) {
    if (node is Map) {
      for (final names in RemoteBlocks.boundNames(node).values) {
        blockNames.addAll(names);
      }
      node.values.forEach(collectNames);
    } else if (node is List) {
      node.forEach(collectNames);
    }
  }

  collectNames(decoded);
  final warned = <String>{};

  void checkEndpoint(Map node, String path, {required bool write}) {
    final endpoint = node['endpoint'];
    final allowed = write ? policy.apiWrite : policy.apiRead;
    final what = write
        ? '${RemoteBlocks.submit} (api.write)'
        : '${RemoteBlocks.data} (api.read)';
    if (endpoint is! String || endpoint.isEmpty) {
      errors.add('$key: $what cần "endpoint" ($path)');
    } else if (allowed == null || !allowed.contains(endpoint)) {
      errors.add(
        '$key: endpoint "$endpoint" chưa khai báo trong policy.$what ($path)',
      );
    }
    final params = node['params'];
    if (params != null && params is! Map) {
      errors.add('$key: "params" phải là object ($path)');
    }
  }

  void checkBlock(Map node, String type, String path) {
    final as = node['as'];
    if (as != null &&
        (as is! String || !RemoteBlocks.namePattern.hasMatch(as))) {
      errors.add('$key: "as" phải là tên biến ($path)');
    } else if (as == 't') {
      errors.add('$key: "as": "t" trùng biến dịch {{t.<khoá>}} ($path)');
    }
    if (type == RemoteBlocks.data) {
      checkEndpoint(node, path, write: false);
      if (node['child'] is! Map) {
        errors.add('$key: ${RemoteBlocks.data} cần "child" ($path)');
      }
    } else if (type == RemoteBlocks.repeat) {
      if (node['template'] is! Map) {
        errors.add('$key: ${RemoteBlocks.repeat} cần "template" ($path)');
      }
      final items = node['items'];
      if (items is! String && items is! List) {
        errors.add(
          '$key: ${RemoteBlocks.repeat} cần "items", vd. "{{data.orders}}" '
          '($path)',
        );
      }
      final layout = node['layout'];
      if (layout != null && !RemoteBlocks.repeatLayouts.contains(layout)) {
        errors.add(
          '$key: layout "$layout" không có (${RemoteBlocks.repeatLayouts.join(', ')}) ($path)',
        );
      }
    } else if (type == RemoteBlocks.when) {
      if (node['child'] is! Map && node['else'] is! Map) {
        errors.add(
          '$key: ${RemoteBlocks.when} cần "child" hoặc "else" ($path)',
        );
      }
    }
  }

  void checkTemplates(String text, Set<String> bound, String path) {
    for (final match in templateUsePattern.allMatches(text)) {
      final variable = match.group(1)!;
      final formatter = match.group(2);
      if (variable.startsWith('t.') && !bound.contains('t')) {
        if (variable.length > 2) {
          translationKeys?.add(variable.substring(2));
        }
        continue;
      }
      if (formatter != null && !policy.formatters.contains(formatter)) {
        errors.add(
          '$key: định dạng "$formatter" không có '
          '(${policy.formatters.join(', ')}) ($path)',
        );
      }
      final root = variable.split('.').first;
      if (warnings != null &&
          blockNames.contains(root) &&
          !bound.contains(root) &&
          warned.add('$root $path')) {
        warnings.add(
          '$key: {{$variable}} nằm ngoài khối gán "$root" nên sẽ rỗng ($path)',
        );
      }
    }
  }

  void walk(Object? node, String path, Set<String> bound) {
    if (node is String) {
      checkTemplates(node, bound, path);
    } else if (node is Map) {
      final type = node['type'];
      if (type is String) {
        if (blockedWidgets.contains(type)) {
          errors.add('$key: widget "$type" bị chặn ($path)');
        }
        if (type == fallbackComponent && ++fallbacks == 2) {
          errors.add('$key: "$fallbackComponent" chỉ dùng một lần ($path)');
        }
        if (RemoteBlocks.types.contains(type)) {
          checkBlock(node, type, path);
        }
        final components = policy.components;
        if (components != null &&
            type.startsWith('app') &&
            type != fallbackComponent &&
            !RemoteBlocks.types.contains(type) &&
            !stacAppPrefixedWidgets.contains(type) &&
            !components.contains(type)) {
          errors.add(
            '$key: thành phần native "$type" không có trong app ($path)',
          );
        }
      }
      final action = node['actionType'];
      if (action != null) {
        if (action is! String || !policy.actions.contains(action)) {
          errors.add('$key: action "$action" không được phép ($path)');
        } else if (action == 'navigate') {
          final route = node['routeName'];
          if (route is! String || !policy.isAllowedRoute(route)) {
            errors.add(
              '$key: navigate tới "$route" không nằm trong policy.routes ($path)',
            );
          }
        } else if (action == 'openRemote' &&
            (node['id'] is! String ||
                !screenIdPattern.hasMatch(node['id'] as String))) {
          errors.add('$key: openRemote cần "id" hợp lệ ($path)');
        } else if (action == RemoteBlocks.submit) {
          checkEndpoint(node, path, write: true);
        }
      }
      final names = RemoteBlocks.boundNames(node);
      node.forEach((k, v) {
        final extra = names[k];
        walk(v, '$path.$k', extra == null ? bound : {...bound, ...extra});
      });
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        walk(node[i], '$path[$i]', bound);
      }
    }
  }

  walk(decoded, r'$', const {});
}

/// `{{biến}}` hoặc `{{biến|định_dạng}}` (khớp mẫu của app).
final templateUsePattern = RegExp(r'\{\{\s*([\w.]+)\s*(?:\|\s*(\w+)\s*)?\}\}');

/// Bản gốc của chuỗi để kiểm file `strings/<locale>`:
/// - `"arb": "lib/l10n/app_vi.arb"` (gen-l10n): khóa phải có trong ARB,
///   không ghi đè chuỗi plural/select/định dạng, đúng placeholder.
/// - `"json": "assets/langs/{locale}.json"` (easy_localization): khóa dạng
///   `a.b.c` phải có trong file gốc, placeholder `{}`/`{tên}` không nhiều
///   hơn bản gốc.
/// - Không khai báo: chỉ kiểm file là `{khóa: chuỗi}`.
abstract class StringsSource {
  static StringsSource fromConfig(
    ContentProject project,
    Map<String, dynamic> config,
  ) {
    final arb = config['arb'];
    if (arb is String) {
      return _ArbSource(project.file(arb));
    }
    final json = config['json'];
    if (json is String) {
      return _JsonSource(project, json);
    }
    return _AnySource();
  }

  void validate(String locale, Object? decoded, List<String> errors) {
    if (decoded is! Map) {
      errors.add('strings/$locale: phải là object {khóa: chuỗi}');
      return;
    }
    for (final MapEntry(:key, :value) in decoded.entries) {
      if (key is! String || value is! String) {
        errors.add('strings/$locale: "$key" phải là chuỗi');
        continue;
      }
      if (key.startsWith(remoteOnlyKeyPrefix)) {
        // Khoá chỉ dùng cho {{t.remote.*}} trong layout từ xa.
        continue;
      }
      validateKey(locale, key, value, errors);
    }
  }

  /// Chuỗi gốc của app có [key] ở [locale] không; `null` nếu không biết.
  bool? hasKey(String locale, String key) => null;

  void validateKey(
    String locale,
    String key,
    String value,
    List<String> errors,
  );
}

class _AnySource extends StringsSource {
  @override
  void validateKey(
    String locale,
    String key,
    String value,
    List<String> errors,
  ) {}
}

class _ArbSource extends StringsSource {
  _ArbSource(this.file);

  final File file;
  Map<String, Set<String>>? _allowed;

  Map<String, Set<String>> get allowed => _allowed ??= arbOverridableKeys(
    jsonDecode(readJsonText(file)) as Map<String, dynamic>,
  );

  @override
  void validateKey(
    String locale,
    String key,
    String value,
    List<String> errors,
  ) {
    if (!file.existsSync()) {
      errors.add('strings: không thấy ARB ${file.path}');
      return;
    }
    final names = allowed[key];
    if (names == null) {
      errors.add(
        'strings/$locale: khóa "$key" không có trong ARB hoặc không được ghi đè',
      );
      return;
    }
    for (final match in RegExp(r'\{(\w+)\}').allMatches(value)) {
      if (!names.contains(match.group(1))) {
        errors.add(
          'strings/$locale: "$key" dùng {${match.group(1)}} không có trong ARB '
          '(${names.join(', ')})',
        );
      }
    }
  }
}

/// Khóa ARB được phép ghi đè → tên placeholder. Bỏ chuỗi plural/select và
/// chuỗi có placeholder định dạng (ngày, số).
Map<String, Set<String>> arbOverridableKeys(Map<String, dynamic> arb) {
  final result = <String, Set<String>>{};
  for (final key in arb.keys.where((k) => !k.startsWith('@'))) {
    final message = arb[key];
    if (message is! String) {
      continue;
    }
    final placeholders = arbPlaceholders(arb, key);
    if (isIcuMessage(message) || hasFormattedPlaceholder(placeholders)) {
      continue;
    }
    result[key] = placeholders.keys.toSet();
  }
  return result;
}

bool isIcuMessage(String message) =>
    RegExp(r'\{\s*\w+\s*,\s*(plural|select)').hasMatch(message);

bool hasFormattedPlaceholder(Map<String, Map<String, dynamic>> placeholders) =>
    placeholders.values.any(
      (p) => p['format'] != null || p['type'] == 'DateTime',
    );

/// Placeholder của [key]: khai báo trong `@key.placeholders`, cộng các
/// `{tên}` có trong chuỗi (không phải ICU) mà chưa khai báo (kiểu `Object`).
Map<String, Map<String, dynamic>> arbPlaceholders(
  Map<String, dynamic> arb,
  String key,
) {
  final placeholders = <String, Map<String, dynamic>>{};
  final meta = arb['@$key'];
  if (meta is Map && meta['placeholders'] is Map) {
    (meta['placeholders'] as Map).forEach((name, value) {
      placeholders[name as String] = value is Map
          ? Map<String, dynamic>.from(value)
          : <String, dynamic>{};
    });
  }
  final message = arb[key];
  if (message is String && !isIcuMessage(message)) {
    for (final match in RegExp(r'\{(\w+)\}').allMatches(message)) {
      placeholders.putIfAbsent(match.group(1)!, () => <String, dynamic>{});
    }
  }
  return placeholders;
}

class _JsonSource extends StringsSource {
  _JsonSource(this.project, this.pattern);

  final ContentProject project;
  final String pattern;
  final _cache = <String, Map<String, String>?>{};

  Map<String, String>? _base(String locale) => _cache.putIfAbsent(locale, () {
    final file = project.file(pattern.replaceAll('{locale}', locale));
    if (!file.existsSync()) {
      return null;
    }
    return flattenTranslations(jsonDecode(readJsonText(file)));
  });

  @override
  bool? hasKey(String locale, String key) => _base(locale)?.containsKey(key);

  @override
  void validateKey(
    String locale,
    String key,
    String value,
    List<String> errors,
  ) {
    final base = _base(locale);
    if (base == null) {
      errors.add(
        'strings/$locale: không thấy file gốc '
        '${pattern.replaceAll('{locale}', locale)}',
      );
      return;
    }
    final original = base[key];
    if (original == null) {
      errors.add('strings/$locale: khóa "$key" không có trong file gốc');
      return;
    }
    final named = RegExp(r'\{(\w+)\}');
    final allowedNames = named
        .allMatches(original)
        .map((m) => m.group(1))
        .toSet();
    for (final match in named.allMatches(value)) {
      if (!allowedNames.contains(match.group(1))) {
        errors.add(
          'strings/$locale: "$key" dùng {${match.group(1)}} không có trong bản gốc',
        );
      }
    }
    final positional = '{}'.allMatches(value).length;
    if (positional > '{}'.allMatches(original).length) {
      errors.add('strings/$locale: "$key" có nhiều {} hơn bản gốc');
    }
  }
}

/// `{"a": {"b": "x"}}` → `{"a.b": "x"}` (chỉ giữ giá trị chuỗi).
Map<String, String> flattenTranslations(Object? json, [String prefix = '']) {
  final result = <String, String>{};
  if (json is Map) {
    json.forEach((key, value) {
      final path = prefix.isEmpty ? '$key' : '$prefix.$key';
      if (value is String) {
        result[path] = value;
      } else {
        result.addAll(flattenTranslations(value, path));
      }
    });
  }
  return result;
}
