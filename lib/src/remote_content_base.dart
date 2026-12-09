import 'dart:developer' as developer;

import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import 'content/content_config.dart';
import 'content/content_repository.dart';
import 'content/content_store.dart';
import 'content/env_override_store.dart';
import 'ui/remote_host.dart';
import 'ui/remote_screen_middleware.dart';
import 'ui/remote_screen_view.dart';
import 'ui/remote_ui.dart';

/// Điểm vào của package.
///
/// ```dart
/// await RemoteContent.init(
///   config: ContentConfig.fromValues(dotenv.maybeGet,
///       appVersion: info.version, defaultAppId: 'my_app'),
///   host: RemoteHost(allowedRoutes: {...}, ...),
/// );
/// ```
abstract final class RemoteContent {
  /// Phần riêng của app đang chạy (route, action, thành phần native…).
  static RemoteHost host = const RemoteHost();

  /// `null` khi chưa khởi tạo hoặc khởi tạo lỗi.
  static ContentRepository? get repository =>
      Get.isRegistered<ContentRepository>()
      ? Get.find<ContentRepository>()
      : null;

  /// Tạo cache, đăng ký engine render và đưa [ContentRepository] vào GetX
  /// (permanent). Nội dung từ xa là tùy chọn: lỗi ở đây chỉ ghi log và trả
  /// `null`, app chạy bằng UI/chuỗi có sẵn.
  static Future<ContentRepository?> init({
    required ContentConfig config,
    RemoteHost host = const RemoteHost(),
    EnvOverrideStore? envOverrideStore,
    ContentStore? store,
    http.Client? httpClient,
    AssetBundle? bundle,
  }) async {
    RemoteContent.host = host;
    try {
      final repository = ContentRepository(
        config: config,
        store: store ?? await ContentStore.open(),
        envOverrideStore: envOverrideStore,
        httpClient: httpClient,
        bundle: bundle,
      );
      await RemoteUi.init(repository);
      return await Get.putAsync<ContentRepository>(
        repository.init,
        permanent: true,
      );
    } catch (error) {
      developer.log(
        'Không khởi tạo được nội dung từ xa: $error',
        name: 'RemoteContent',
      );
      return null;
    }
  }
}

/// Route của màn hình từ xa: `/remote/<id>?tham_so=...`.
abstract final class RemoteRoutes {
  static const screen = '/remote/:id';
  static const prefix = '/remote/';

  static String remote(String id) => '$prefix$id';

  /// `GetPage` cho [screen]; thêm vào `getPages` của app.
  static GetPage<dynamic> page({List<GetMiddleware> middlewares = const []}) =>
      GetPage<dynamic>(
        name: screen,
        page: () => const RemoteScreenView(),
        middlewares: [RemoteScreenMiddleware(), ...middlewares],
      );

  /// `true` nếu [route] là `/remote/<id>` với id hợp lệ.
  static bool isRemoteRoute(String route) =>
      route.startsWith(prefix) &&
      remoteScreenIdPattern.hasMatch(route.substring(prefix.length));

  /// Mở màn hình từ xa [id]; [parameters] thành biến `{{param.<tên>}}`.
  /// Kết quả là giá trị mà action `back` của màn đó trả về (`result` hoặc
  /// `resultFromForm`), `null` nếu không phải kiểu [T].
  static Future<T?>? open<T>(
    String id, {
    Map<String, String>? parameters,
    bool preventDuplicates = true,
  }) {
    if (!remoteScreenIdPattern.hasMatch(id)) {
      return null;
    }
    final params = parameters == null
        ? null
        : {
            for (final entry in parameters.entries)
              if (entry.key != 'id') entry.key: entry.value,
          };
    // Route /remote/:id là GetPage<dynamic>: GetX không cho toNamed<T> nên
    // điều hướng kiểu dynamic rồi lọc theo T (sai kiểu thì null).
    return Get.toNamed<dynamic>(
      remote(id),
      parameters: params == null || params.isEmpty ? null : params,
      preventDuplicates: preventDuplicates,
    )?.then((value) => value is T ? value : null);
  }
}

/// Deep link tới màn hình từ xa: `https://<domain>/r/<id>?...`.
abstract final class RemoteDeepLink {
  /// Id màn hình trong [uri] (`/<segment>/<id>`), hoặc `null`.
  static String? screenId(Uri uri, {String segment = 'r'}) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length != 2 || segments.first != segment) {
      return null;
    }
    return remoteScreenIdPattern.hasMatch(segments[1]) ? segments[1] : null;
  }

  /// Màn hình [id] có cần đăng nhập không (theo manifest đang dùng; chưa có
  /// trong manifest thì coi như cần).
  static bool requiresAuth(String id) =>
      RemoteContent.repository?.screenEntry(id)?.requiresAuth ?? true;
}
