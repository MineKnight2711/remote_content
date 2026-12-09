import 'dart:io';

import '../project.dart';
import 'dart_source.dart';
import 'screen_risk.dart';

/// Màn không nên thay bằng JSON tĩnh (mất chức năng đăng nhập, khởi động,
/// khung tab…). Bỏ qua trừ khi `--include`.
final defaultSkipPattern = RegExp(
  r'(^|[._-])(splash|start-?up|login|log-?in|auth|sign-?in|sign-?up|otp|root|dashboard|onboarding)($|[._-])',
  caseSensitive: false,
);

enum RouteStatus {
  /// Sẽ bọc `RemoteScreenView` (kèm `requiredTypes` nếu có chức năng).
  wrap,

  /// Đã bọc nhưng có chức năng native mà chưa khoá: sẽ thêm
  /// `requiredTypes: RemoteScreenView.keepNative`.
  lock,
  wrapped,
  skipped,
  unsupported,
}

class RouteInfo {
  RouteInfo({
    required this.file,
    required this.line,
    required this.nameExpr,
    required this.path,
    required this.id,
    required this.status,
    this.reason,
    this.edit,
    this.risks = const [],
  });

  final File file;
  final int line;
  final String nameExpr;

  /// Đường dẫn route đầy đủ (đã ghép route cha), `null` nếu không đọc được.
  final String? path;
  final String id;
  final RouteStatus status;
  final String? reason;
  final TextEdit? edit;

  /// Chức năng native tìm thấy (camera, nhập liệu…). Khác rỗng: layout từ
  /// xa chỉ được nhúng màn native (`appFallback`), không thay hẳn.
  final List<String> risks;

  bool get keepNative => risks.isNotEmpty;
}

class WrapResult {
  WrapResult(this.routes, this.fileEdits, this.listInsertions);

  final List<RouteInfo> routes;

  /// Nội dung mới của từng file (chỉ file có thay đổi).
  final Map<File, String> fileEdits;

  /// File đã được thêm `RemoteRoutes.page()`.
  final List<File> listInsertions;
}

/// Phân tích (và chuẩn bị thay đổi cho) mọi `GetPage` trong [files].
///
/// Màn có chức năng native (xem [ScreenRiskScanner]) được bọc kèm
/// `requiredTypes: RemoteScreenView.keepNative`, trừ id trong [replaceable].
WrapResult analyzeRoutes(
  Directory root,
  List<File> files, {
  Set<String> include = const {},
  Set<String> skip = const {},
  Set<String> replaceable = const {},
}) {
  final index = ConstIndex.scan(Directory('${root.path}/lib'));
  final risk = ScreenRiskScanner.scan(root, index);
  final routes = <RouteInfo>[];
  final fileEdits = <File, String>{};
  final listInsertions = <File>[];
  final usedIds = <String>{};
  // Cùng một đường dẫn (route khai báo trùng) dùng chung một id.
  final idByPath = <String, String>{};

  for (final file in files) {
    final src = file.readAsStringSync();
    final calls = DartSource.findCalls(
      src,
      RegExp(r'\bGetPage(?:<[^>()]*>)?\s*\('),
    );
    final views = DartSource.findCalls(src, RegExp(r'\bRemoteScreenView\s*\('));
    String? fullPath(Call call) {
      final own = call.arg('name');
      if (own == null) {
        return null;
      }
      final value = index.resolve(own.value(src));
      if (value == null) {
        return null;
      }
      Call? parent;
      for (final other in calls) {
        final children = other.arg('children');
        if (children != null &&
            call.start > children.valueStart &&
            call.close < children.end &&
            (parent == null || other.start > parent.start)) {
          parent = other;
        }
      }
      if (parent == null) {
        return value;
      }
      final prefix = fullPath(parent);
      return prefix == null ? null : _joinPath(prefix, value);
    }

    final edits = <TextEdit>[];
    for (final call in calls) {
      final nameArg = call.arg('name');
      final pageArg = call.arg('page');
      final line = '\n'.allMatches(src.substring(0, call.start)).length + 1;
      final nameExpr = nameArg?.value(src).trim() ?? '?';
      final path = fullPath(call);
      final duplicate = path != null && idByPath.containsKey(path);
      var id = duplicate
          ? idByPath[path]!
          : _unique(
              path != null
                  ? screenIdFromPath(path)
                  : screenIdFromExpr(nameExpr),
              usedIds,
            );
      if (path != null) {
        idByPath[path] = id;
      }

      RouteInfo info(
        RouteStatus status, [
        String? reason,
        TextEdit? edit,
        List<String> risks = const [],
      ]) => RouteInfo(
        file: file,
        line: line,
        nameExpr: nameExpr,
        path: path,
        id: id,
        status: status,
        reason: reason,
        edit: edit,
        risks: risks,
      );

      final before = src.substring(
        call.start < 80 ? 0 : call.start - 80,
        call.start,
      );
      if (RegExp(r'\bunknownRoute\s*:\s*(?:const\s+)?$').hasMatch(before)) {
        routes.add(info(RouteStatus.skipped, 'unknownRoute (trang 404)'));
        continue;
      }
      if (pageArg == null) {
        routes.add(info(RouteStatus.unsupported, 'không có page:'));
        continue;
      }
      final page = pageArg.value(src);
      final arrow = RegExp(r'^\(\s*\)\s*=>\s*').firstMatch(page);
      if (page.contains('RemoteScreenView')) {
        final view = views
            .where(
              (c) => c.start >= pageArg.valueStart && c.close < pageArg.end,
            )
            .firstOrNull;
        final existingId = view?.arg('id');
        final resolved = existingId == null
            ? null
            : index.resolve(existingId.value(src));
        if (resolved != null) {
          id = resolved;
        }
        final fallbackArg = view?.arg('fallback');
        if (view?.arg('requiredTypes') != null) {
          routes.add(info(RouteStatus.wrapped, 'đã bọc, giữ native'));
          continue;
        }
        final risks = fallbackArg == null || replaceable.contains(id)
            ? const <String>[]
            : risk.reasons(fallbackArg.value(src), path);
        if (risks.isEmpty) {
          routes.add(info(RouteStatus.wrapped, 'đã bọc'));
          continue;
        }
        final edit = TextEdit(
          fallbackArg!.start,
          fallbackArg.start,
          'requiredTypes: RemoteScreenView.keepNative, ',
        );
        edits.add(edit);
        routes.add(info(RouteStatus.lock, null, edit, risks));
        continue;
      }
      if (arrow == null) {
        routes.add(info(RouteStatus.unsupported, 'page dùng thân hàm { }'));
        continue;
      }
      // Mẫu màn hệ thống chỉ xét tên của chính route này, không xét route
      // cha (màn con của /root vẫn là màn thường).
      final ownValue = nameArg == null ? null : index.resolve(nameExpr);
      final ownId = ownValue != null
          ? screenIdFromPath(ownValue)
          : screenIdFromExpr(nameExpr);
      if (!include.contains(id) &&
          (skip.contains(id) ||
              defaultSkipPattern.hasMatch(ownId) ||
              defaultSkipPattern.hasMatch(nameExpr))) {
        routes.add(
          info(RouteStatus.skipped, 'màn hệ thống (dùng --include $id để bọc)'),
        );
        continue;
      }
      var body = page.substring(arrow.end).trim();
      final isConst = body.startsWith('const ');
      if (isConst) {
        body = body.substring(6).trim();
      }
      final risks = replaceable.contains(id)
          ? const <String>[]
          : risk.reasons(body, path);
      final required = risks.isEmpty
          ? ''
          : 'requiredTypes: RemoteScreenView.keepNative, ';
      final replacement =
          '() => ${isConst ? 'const ' : ''}RemoteScreenView(id: \'$id\', '
          '${required}fallback: $body)';
      final edit = TextEdit(pageArg.valueStart, pageArg.end, replacement);
      edits.add(edit);
      routes.add(
        info(
          RouteStatus.wrap,
          duplicate ? 'route khai báo trùng, dùng chung id' : null,
          edit,
          risks,
        ),
      );
    }

    var next = edits.isEmpty ? src : TextEdit.apply(src, edits);
    final withList = _insertRemotePage(next);
    if (withList != null) {
      next = withList;
      listInsertions.add(file);
    }
    if (next != src) {
      fileEdits[file] = DartSource.addImport(
        next,
        'package:remote_content/remote_content.dart',
      );
    }
  }
  return WrapResult(routes, fileEdits, listInsertions);
}

/// Thêm `RemoteRoutes.page(),` vào cuối danh sách GetPage gốc (khai báo
/// `routes`/`pages`/`getPages` là List), nếu chưa có trong file.
String? _insertRemotePage(String src) {
  if (src.contains('RemoteRoutes.page(')) {
    return null;
  }
  final decl = RegExp(
    r'(?:static\s+)?(?:final|const|var|List<GetPage(?:<[^>]*>)?>)\s+(?:List<GetPage(?:<[^>]*>)?>\s+)?\w*(?:routes|pages|Pages|Routes)\w*\s*=\s*(?:const\s+)?(?:<GetPage(?:<[^>]*>)?>)?\s*\[',
  ).firstMatch(src);
  if (decl == null) {
    return null;
  }
  final open = decl.end - 1;
  final close = DartSource.matchingClose(src, open);
  if (close < 0) {
    return null;
  }
  final before = src.substring(open + 1, close).trimRight();
  final indent = DartSource.indentAt(src, close);
  final itemIndent = '$indent  ';
  final needsComma = before.isNotEmpty && !before.endsWith(',');
  final insertAt = open + 1 + before.length;
  return '${src.substring(0, insertAt)}${needsComma ? ',' : ''}\n'
      '$itemIndent// Màn hình từ xa /remote/<id> (remote_content).\n'
      '${itemIndent}RemoteRoutes.page(),\n'
      '$indent${src.substring(close)}';
}

String _joinPath(String parent, String child) {
  final p = parent.endsWith('/')
      ? parent.substring(0, parent.length - 1)
      : parent;
  final c = child.startsWith('/') ? child : '/$child';
  return '$p$c';
}

/// `/shop-mall/:id/detail` → `shop-mall.detail`.
String screenIdFromPath(String path) {
  final segments = path
      .split('/')
      .where((s) => s.isNotEmpty && !s.startsWith(':'))
      .map((s) => s.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '-'))
      .toList();
  return _clean(segments.isEmpty ? 'home' : segments.join('.'));
}

/// `Routes.orderDetail` → `order-detail`; `OrderScreen.routeName` → `order`.
String screenIdFromExpr(String expr) {
  final parts = expr.split('.');
  var name = parts.last;
  if (parts.length > 1 &&
      (name == 'routeName' || name == 'route' || name == 'name')) {
    name = parts[parts.length - 2].replaceAll(
      RegExp(r'(Screen|View|Page)$'),
      '',
    );
  }
  final kebab = name
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}-${m[2]}')
      .replaceAll('_', '-')
      .toLowerCase();
  return _clean(kebab);
}

/// Id hợp lệ cho `/remote/<id>`: chỉ `[A-Za-z0-9._-]`, bắt đầu bằng chữ/số,
/// tối đa [maxLength] ký tự.
String _clean(String id, {int maxLength = 64}) {
  var value = id
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^[^A-Za-z0-9]+|[-.]+$'), '');
  if (value.length > maxLength) {
    value = value.substring(0, maxLength).replaceAll(RegExp(r'[-.]+$'), '');
  }
  return value.isEmpty ? 'screen' : value;
}

String _unique(String id, Set<String> used) {
  final base = _clean(id);
  if (used.add(base)) {
    return base;
  }
  for (var n = 2; ; n++) {
    final suffix = '-$n';
    final candidate = '${_clean(base, maxLength: 64 - suffix.length)}$suffix';
    if (used.add(candidate)) {
      return candidate;
    }
  }
}

/// File trong `lib/` có `GetPage(`.
List<File> findRouteFiles(Directory root) =>
    dartFiles(Directory('${root.path}/lib'))
        .where(
          (f) => RegExp(
            r'\bGetPage(?:<[^>()]*>)?\s*\(',
          ).hasMatch(f.readAsStringSync()),
        )
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

String relativePath(Directory root, File file) {
  final base = root.absolute.path.endsWith('/')
      ? root.absolute.path
      : '${root.absolute.path}/';
  final path = file.absolute.path;
  return path.startsWith(base) ? path.substring(base.length) : path;
}

/// `remote_content wrap-routes [--file F]... [--include id,..] [--skip id,..] [--replaceable id,..] [--write]`
Future<int> runWrapRoutes(CliArgs args) async {
  final root = Directory(args['root'] ?? Directory.current.path).absolute;
  final files = args['file'] != null
      ? args['file']!.split(',').map((p) => File('${root.path}/$p')).toList()
      : findRouteFiles(root);
  if (files.isEmpty) {
    throw const CliException('Không thấy file nào có GetPage( trong lib/', 66);
  }
  Set<String> list(String key) => (args[key] ?? '')
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet();
  final result = analyzeRoutes(
    root,
    files,
    include: list('include'),
    skip: list('skip'),
    replaceable: list('replaceable'),
  );
  printRouteReport(root, result);

  if (!args.flag('write')) {
    stdout.writeln('\nChưa ghi gì (chạy lại với --write để áp dụng).');
    return 0;
  }
  for (final MapEntry(key: file, value: content) in result.fileEdits.entries) {
    file.writeAsStringSync(content);
    stdout.writeln('Đã sửa ${relativePath(root, file)}');
  }
  if (result.listInsertions.isEmpty &&
      !result.fileEdits.values.any((c) => c.contains('RemoteRoutes.page(')) &&
      !files.any((f) => f.readAsStringSync().contains('RemoteRoutes.page('))) {
    stdout.writeln(
      'Chưa thêm được RemoteRoutes.page() (không thấy danh sách GetPage gốc): '
      'thêm tay vào getPages.',
    );
  }
  return 0;
}

void printRouteReport(Directory root, WrapResult result) {
  final groups = <RouteStatus, List<RouteInfo>>{};
  for (final route in result.routes) {
    groups.putIfAbsent(route.status, () => []).add(route);
  }
  const titles = {
    RouteStatus.wrap: 'Sẽ bọc RemoteScreenView',
    RouteStatus.lock: 'Đã bọc nhưng có chức năng native: sẽ khoá giữ native',
    RouteStatus.wrapped: 'Đã bọc từ trước',
    RouteStatus.skipped: 'Bỏ qua',
    RouteStatus.unsupported: 'Không tự bọc được',
  };
  for (final status in RouteStatus.values) {
    final items = groups[status];
    if (items == null) {
      continue;
    }
    stdout.writeln('\n${titles[status]} (${items.length}):');
    for (final route in items) {
      final where = '${relativePath(root, route.file)}:${route.line}';
      final native = route.keepNative
          ? '  [giữ native: ${route.risks.join(', ')}]'
          : '';
      stdout.writeln(
        '  ${route.id.padRight(28)} ${route.path ?? route.nameExpr}'
        '${route.reason == null ? '' : '  — ${route.reason}'}$native  ($where)',
      );
    }
  }
  if (result.listInsertions.isNotEmpty) {
    stdout.writeln(
      '\nThêm RemoteRoutes.page() vào: '
      '${result.listInsertions.map((f) => relativePath(root, f)).join(', ')}',
    );
  }
}
