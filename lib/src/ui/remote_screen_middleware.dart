import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../remote_content_base.dart';

/// Middleware cho route `/remote/:id` (đã gắn sẵn trong
/// `RemoteRoutes.page()`).
///
/// - Cần đăng nhập trừ khi manifest ghi `"auth": false` cho màn hình đó
///   (màn chưa có trong manifest cũng coi như cần đăng nhập). Chưa đăng nhập
///   thì chuyển tới `RemoteHost.loginRoute`, sau khi báo route đang mở cho
///   `RemoteHost.onLoginRequired` (để app mở lại sau khi đăng nhập).
/// - Màn không render được mà có `fallback_route` (thuộc
///   `RemoteHost.allowedRoutes`) thì chuyển sang route native đó.
class RemoteScreenMiddleware extends GetMiddleware {
  @override
  int? get priority => 1;

  @override
  RouteSettings? redirect(String? route) {
    final id = Get.parameters['id'] ?? '';
    final host = RemoteContent.host;
    final repository = RemoteContent.repository;
    final entry = repository?.screenEntry(id);

    final requiresAuth = entry?.requiresAuth ?? true;
    final loginRoute = host.loginRoute;
    if (requiresAuth && loginRoute != null && !host.loggedIn) {
      host.onLoginRequired?.call(route ?? RemoteRoutes.remote(id));
      return RouteSettings(name: loginRoute);
    }

    final fallbackRoute = entry?.fallbackRoute;
    if (fallbackRoute != null &&
        repository?.screen(id) == null &&
        host.allowedRoutes.contains(fallbackRoute)) {
      return RouteSettings(name: fallbackRoute);
    }
    return null;
  }
}
