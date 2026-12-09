import 'dart:developer' as developer;

import 'package:flutter/widgets.dart';
import 'package:stac/stac.dart' as stac;

/// Thành phần có sẵn `{"type": "appFallback"}`: đặt màn/widget native gốc
/// của `RemoteScreenView`/`RemoteSlot` vào trong layout từ xa. Layout từ xa
/// nhờ vậy thêm được banner, tiêu đề… quanh màn native mà không làm mất chức
/// năng (camera, form, gọi API, trả kết quả). Mỗi layout dùng tối đa một lần.
const remoteFallbackType = 'appFallback';

/// `requiredTypes` cho màn/slot có chức năng native: layout từ xa chỉ được
/// trang trí quanh bản native, không được thay hẳn.
const remoteKeepNative = <String>{remoteFallbackType};

/// Cung cấp widget native cho `appFallback` bên trong layout từ xa.
class RemoteFallbackScope extends InheritedWidget {
  const RemoteFallbackScope({
    super.key,
    required this.fallback,
    required super.child,
  });

  final Widget? fallback;

  static Widget? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<RemoteFallbackScope>()
      ?.fallback;

  @override
  bool updateShouldNotify(RemoteFallbackScope oldWidget) =>
      oldWidget.fallback != fallback;
}

/// Widget mà parser `appFallback` trả về. Stac parse bằng context gốc (phía
/// trên [RemoteFallbackScope]) nên phải tìm bản native lúc build, tại đúng
/// vị trí trong cây.
class RemoteFallbackSlot extends StatelessWidget {
  const RemoteFallbackSlot({super.key});

  @override
  Widget build(BuildContext context) =>
      RemoteFallbackScope.of(context) ?? const SizedBox.shrink();
}

/// Số node có `type` là [type] trong cây JSON.
int countType(Object? json, String type) {
  var count = 0;
  void walk(Object? node) {
    if (node is Map) {
      if (node['type'] == type) {
        count++;
      }
      node.values.forEach(walk);
    } else if (node is List) {
      node.forEach(walk);
    }
  }

  walk(json);
  return count;
}

/// `true` nếu cây JSON có đủ mọi `type` trong [types].
bool containsAllTypes(Object? json, Set<String> types) {
  if (types.isEmpty) {
    return true;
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

  walk(json);
  return found.containsAll(types);
}

/// Layout từ xa dùng được thay cho bản native: đủ [requiredTypes] và
/// `appFallback` không quá một lần.
bool acceptsRemoteLayout(Object? json, Set<String> requiredTypes) =>
    countType(json, remoteFallbackType) <= 1 &&
    containsAllTypes(json, requiredTypes);

/// Đọc form từ xa (`{"type": "form"}` chứa `textFormField` có `id`) trong
/// action riêng của app, để app tự kiểm và gọi API native, vd.
///
/// ```dart
/// actions: {
///   'registerSubmit': (context, args) async {
///     final values = RemoteForm.values(context); // {'name': ..., 'email': ...}
///     await api.register(values);
///   },
/// }
/// ```
///
/// Thêm `"validate": true` vào action để package chạy validator của form
/// trước; form không hợp lệ thì action không chạy.
abstract final class RemoteForm {
  /// Giá trị các ô nhập của `form` gần nhất (rỗng nếu không có form).
  static Map<String, dynamic> values(BuildContext context) =>
      Map<String, dynamic>.of(_scope(context)?.formData ?? const {});

  /// Chạy validator của `form` gần nhất. Không có form thì `false`.
  static bool validate(BuildContext context) {
    final scope = _scope(context);
    if (scope == null) {
      developer.log(
        'validate: action không nằm trong form nào',
        name: 'RemoteUi',
      );
      return false;
    }
    return scope.formKey.currentState?.validate() ?? false;
  }

  static stac.StacFormScope? _scope(BuildContext context) =>
      context.getInheritedWidgetOfExactType<stac.StacFormScope>();
}
