import 'dart:io';

import 'automate/dart_source.dart';

/// Thành phần có sẵn của package (khớp `remoteFallbackType`).
const fallbackComponent = 'appFallback';

/// Một yêu cầu `requiredTypes` đọc từ mã app.
class LayoutRequirement {
  LayoutRequirement(this.types, this.where);

  final Set<String> types;

  /// `lib/...:dòng` nơi khai báo.
  final List<String> where;
}

/// Đọc `RemoteScreenView(id: ..., requiredTypes: ...)` và
/// `RemoteSlot(id: ..., requiredTypes: ...)` trong `lib/` của app, trả về
/// `screens/<id>` / `slots/<id>` → các `type` layout từ xa phải có. CLI dùng
/// để từ chối publish layout thay hẳn màn native có chức năng.
///
/// [warnings] nhận các khai báo không đọc được (id hay type không phải hằng).
Map<String, LayoutRequirement> scanLayoutRequirements(
  Directory root, {
  List<String>? warnings,
}) {
  final lib = Directory('${root.path}/lib');
  final result = <String, LayoutRequirement>{};
  if (!lib.existsSync()) {
    return result;
  }
  final index = ConstIndex.scan(lib);
  final base = root.absolute.path.endsWith('/')
      ? root.absolute.path
      : '${root.absolute.path}/';
  for (final file in dartFiles(lib)) {
    final src = file.readAsStringSync();
    if (!src.contains('requiredTypes')) {
      continue;
    }
    for (final (kind, pattern) in [
      ('screens', RegExp(r'\bRemoteScreenView\s*\(')),
      ('slots', RegExp(r'\bRemoteSlot\s*\(')),
    ]) {
      for (final call in DartSource.findCalls(src, pattern)) {
        final typesArg = call.arg('requiredTypes');
        if (typesArg == null) {
          continue;
        }
        final line = '\n'.allMatches(src.substring(0, call.start)).length + 1;
        final where = '${file.absolute.path.replaceFirst(base, '')}:$line';
        final idExpr = call.arg('id')?.value(src);
        final id = idExpr == null ? null : index.resolve(idExpr);
        final types = parseTypeSet(typesArg.value(src), index);
        if (id == null || types == null) {
          warnings?.add(
            '$where: không đọc được id/requiredTypes của $kind (cần hằng '
            'chuỗi), CLI không kiểm được layout của mục này',
          );
          continue;
        }
        if (types.isEmpty) {
          continue;
        }
        final existing = result['$kind/$id'];
        if (existing == null) {
          result['$kind/$id'] = LayoutRequirement(types, [where]);
        } else {
          existing.types.addAll(types);
          existing.where.add(where);
        }
      }
    }
  }
  return result;
}

/// `{'a', Types.b}`, `const {...}`, `<String>{...}`, tên hằng chứa tập đó,
/// `RemoteScreenView.keepNative`, `remoteKeepNative` → tập chuỗi; `null` nếu
/// không đọc được.
Set<String>? parseTypeSet(
  String expression,
  ConstIndex index, {
  int depth = 0,
}) {
  var expr = expression.trim();
  if (RegExp(
    r'^(?:RemoteScreenView\.keepNative|remoteKeepNative)$',
  ).hasMatch(expr)) {
    return {fallbackComponent};
  }
  final raw = depth < 4 ? index.rawOf(expr) : null;
  if (raw != null) {
    return parseTypeSet(raw, index, depth: depth + 1);
  }
  expr = expr
      .replaceFirst(RegExp(r'^const\s+'), '')
      .replaceFirst(RegExp(r'^<\s*String\s*>\s*'), '');
  if (!expr.startsWith('{') || !expr.endsWith('}')) {
    return null;
  }
  final types = <String>{};
  for (final arg in DartSource.splitArgs(expr, 0, expr.length - 1)) {
    final item = arg.value(expr).trim();
    final value = RegExp(r'^remoteFallbackType$').hasMatch(item)
        ? fallbackComponent
        : index.resolve(item);
    if (value == null) {
      return null;
    }
    types.add(value);
  }
  return types;
}
