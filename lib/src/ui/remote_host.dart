import 'dart:async';

import 'package:flutter/widgets.dart';

import 'remote_api.dart';
import 'remote_values.dart';

/// Một action trong JSON: `{"actionType": "<tên>", ...tham số}`.
typedef RemoteActionHandler =
    FutureOr<void> Function(BuildContext context, Map<String, dynamic> args);

/// Thành phần native dùng trong JSON: `{"type": "appXxx", ...props}`.
typedef RemoteComponentBuilder =
    Widget Function(BuildContext context, Map<String, dynamic> props);

enum RemoteToastType { info, success, warning, error }

typedef RemoteToast =
    void Function(String message, {String? title, RemoteToastType type});

typedef RemoteWebViewOpener =
    Future<void> Function(BuildContext context, Uri uri, String title);

/// Chuỗi package tự hiển thị. App có l10n riêng thì truyền
/// `RemoteHost(texts: () => RemoteTexts(...))` để lấy chuỗi đã dịch/ghi đè.
class RemoteTexts {
  const RemoteTexts({
    this.unavailableTitle = 'Nội dung chưa sẵn sàng',
    this.unavailableMessage =
        'Trang này hiện chưa mở được. Vui lòng thử lại sau.',
    this.back = 'Quay lại',
    this.envSwitchTitle = 'Nguồn nội dung',
    this.envSwitchConfirm = _envSwitchConfirm,
    this.envSwitched = _envSwitched,
    this.envSwitchUnavailable =
        'Nội dung từ xa chưa được cấu hình cho bản build này.',
    this.cancel = 'Hủy',
    this.confirm = 'Xác nhận',
    this.apiError = 'Không tải được dữ liệu. Vui lòng thử lại.',
    this.retry = 'Thử lại',
  });

  final String unavailableTitle;
  final String unavailableMessage;
  final String back;
  final String envSwitchTitle;
  final String Function(String env) envSwitchConfirm;
  final String Function(String env) envSwitched;
  final String envSwitchUnavailable;
  final String cancel;
  final String confirm;

  /// Lỗi khi gọi API từ layout (`appData`, `apiSubmit`).
  final String apiError;
  final String retry;

  static String _envSwitchConfirm(String env) =>
      'Chuyển ứng dụng sang nội dung $env? Thay đổi áp dụng ngay và được giữ '
      'cho tới khi bạn chuyển lại.';

  static String _envSwitched(String env) => 'Đang dùng nội dung $env';
}

/// Phần riêng của từng app mà package cần biết. Tạo một lần và truyền vào
/// `RemoteContent.init(host: ...)`.
///
/// Các hàm ở đây được gọi lúc cần (không gọi lúc khởi tạo), nên có thể tham
/// chiếu service đăng ký sau, vd. `() => Get.find<AuthService>().isLoggedIn`.
class RemoteHost {
  const RemoteHost({
    this.allowedRoutes = const {},
    this.allowedUrlHosts = const {},
    this.actions = const {},
    this.components = const {},
    this.isLoggedIn,
    this.loginRoute,
    this.onLoginRequired,
    this.globalData,
    this.openWebView,
    this.showToast,
    this.unavailableBuilder,
    this.api,
    this.formatters = const {},
    this.translate,
    this.texts = _defaultTexts,
  }) : assert(
         isLoggedIn == null || loginRoute != null,
         'Có isLoggedIn thì phải có loginRoute',
       );

  /// Route native mở được bằng action `navigate` và dùng làm
  /// `fallback_route`. Chỉ nên gồm route không cần `arguments`.
  final Set<String> allowedRoutes;

  /// Host mở được bằng `openUrl` (kể cả subdomain), chỉ https.
  final Set<String> allowedUrlHosts;

  /// Action riêng của app (vd. `selectTab`). Trùng tên action có sẵn thì
  /// bản của app được dùng.
  final Map<String, RemoteActionHandler> actions;

  /// Thành phần native. Tên phải bắt đầu bằng `app`.
  final Map<String, RemoteComponentBuilder> components;

  /// `null`: app không có đăng nhập, mọi màn hình từ xa đều mở được.
  final bool Function()? isLoggedIn;

  /// Route đăng nhập, để chuyển tới khi màn hình từ xa cần đăng nhập.
  final String? loginRoute;

  /// Gọi với route màn từ xa (gồm query, vd. `/remote/promo?code=A1`) ngay
  /// trước khi chuyển sang [loginRoute], để app lưu lại và mở tiếp sau khi
  /// đăng nhập (vd. `AuthMiddleware.saveReturnRoute`).
  final void Function(String route)? onLoginRequired;

  /// Biến dùng chung cho mọi slot/màn hình, vd. `{'user.name': ...}`.
  /// `data` riêng của slot/màn hình được ưu tiên khi trùng khóa.
  final Map<String, Object?> Function()? globalData;

  /// Mở URL trong app (WebView riêng của app). `null`: dùng trình duyệt
  /// trong app của hệ điều hành.
  final RemoteWebViewOpener? openWebView;

  /// Hiện thông báo ngắn. `null`: dùng snackbar của GetX.
  final RemoteToast? showToast;

  /// Trang khi màn hình từ xa không dùng được và không có màn native thay.
  final WidgetBuilder? unavailableBuilder;

  /// API của app cho `appData`/`apiSubmit`. `null`: layout không gọi API.
  final RemoteApi? api;

  /// Định dạng thêm/ghi đè cho `{{giá_trị|tên}}` (mặc định: `number`,
  /// `money`, `date`, `datetime`, `upper`, `lower`, `trim`, `json`).
  final Map<String, RemoteFormatter> formatters;

  /// Dịch khoá cho `{{t.<khoá>}}` trong layout, theo ngôn ngữ đang hiển thị
  /// (vd. `tr` của easy_localization, `(k) => k.tr` của GetX). Trả về `null`
  /// hoặc chính khoá khi không có: package tìm tiếp trong chuỗi từ xa
  /// (`strings/<locale>.json`) của ngôn ngữ đó, cuối cùng hiện khoá.
  final String? Function(String key)? translate;

  final RemoteTexts Function() texts;

  bool get loggedIn => isLoggedIn?.call() ?? true;

  static RemoteTexts _defaultTexts() => const RemoteTexts();
}
