import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../remote_content_base.dart';
import 'remote_api.dart';
import 'remote_host.dart';
import 'remote_native.dart';
import 'remote_screen_view.dart';

/// Chính sách cho action trong JSON từ xa, lấy từ `RemoteContent.host`.
abstract final class RemoteActionPolicy {
  /// Route `navigate` được mở: route trong `RemoteHost.allowedRoutes` hoặc
  /// màn hình từ xa `/remote/<id>`.
  static bool isAllowedRoute(String route) =>
      RemoteContent.host.allowedRoutes.contains(route) ||
      RemoteRoutes.isRemoteRoute(route);

  static bool isAllowedUrl(Uri uri) {
    if (uri.scheme != 'https') {
      return false;
    }
    final host = uri.host.toLowerCase();
    return RemoteContent.host.allowedUrlHosts.any(
      (allowed) => host == allowed || host.endsWith('.$allowed'),
    );
  }
}

/// Bảng ánh xạ actionType → handler Dart. Chỉ action ở đây (và
/// [safeBuiltIns] của Stac) chạy được; mọi thứ khác bị bỏ qua.
abstract final class RemoteActions {
  /// Action có sẵn của Stac được phép dùng (không gọi mạng, không điều
  /// hướng). `validateForm` chạy validator của `form` rồi action
  /// `isValid`/`isNotValid` (cũng được kiểm như mọi action khác).
  static const safeBuiltIns = <String>{
    'none',
    'multiAction',
    'delay',
    'validateForm',
  };

  /// Action có sẵn của Stac bị chặn (gọi mạng hoặc tải UI từ URL). Gửi form
  /// thì dùng `apiSubmit` (API app cho phép) hoặc action riêng của app +
  /// [RemoteForm].
  static const blockedBuiltIns = <String>{
    'networkRequest',
    'showDialog',
    'showModalBottomSheet',
    'setValue',
    'getFormValue',
  };

  /// Action package cung cấp sẵn cho mọi app.
  static final Map<String, RemoteActionHandler> builtIns = {
    'navigate': _navigate,
    'back': _back,
    'openRemote': _openRemote,
    'openUrl': _openUrl,
    'call': _call,
    'toast': _toast,
    'copy': _copy,
    'apiSubmit': RemoteApiGate.submit,
  };

  /// Action có sẵn + action riêng của app (`RemoteHost.actions`).
  static Map<String, RemoteActionHandler> get handlers => {
    ...builtIns,
    ...RemoteContent.host.actions,
  };

  static bool isAllowed(String actionType) =>
      builtIns.containsKey(actionType) ||
      RemoteContent.host.actions.containsKey(actionType) ||
      safeBuiltIns.contains(actionType);

  /// Hiện thông báo qua `RemoteHost.showToast` (mặc định snackbar GetX).
  static void showToast(
    String message, {
    String? title,
    RemoteToastType type = RemoteToastType.info,
  }) {
    final toast = RemoteContent.host.showToast;
    if (toast != null) {
      toast(message, title: title, type: type);
      return;
    }
    Get.rawSnackbar(title: title, message: message);
  }

  static void _navigate(BuildContext context, Map<String, dynamic> args) {
    final route = args['routeName'];
    if (route is! String || !RemoteActionPolicy.isAllowedRoute(route)) {
      _log('navigate bị chặn: $route');
      return;
    }
    Get.toNamed<void>(route);
  }

  /// Đóng màn hiện tại, trả kết quả cho nơi mở (`await Get.toNamed(...)`):
  /// `{"actionType": "back"}`, `{"actionType": "back", "result": "A1"}`, hoặc
  /// lấy từ ô nhập của form: `{"actionType": "back", "resultFromForm": "code",
  /// "validate": true}`. Nơi mở chờ kiểu nào (thường là String) thì kết quả
  /// phải đúng kiểu đó.
  static Future<void> _back(
    BuildContext context,
    Map<String, dynamic> args,
  ) async {
    var result = args['result'];
    final field = args['resultFromForm'];
    if (field is String) {
      result = RemoteForm.values(context)[field];
    }
    await Navigator.of(context).maybePop(result);
  }

  /// `{"actionType": "openRemote", "id": "promo", "params": {"code": "A1"}}`
  /// mở màn hình từ xa; `params` thành biến `{{param.code}}`.
  static void _openRemote(BuildContext context, Map<String, dynamic> args) {
    final id = args['id'];
    if (id is! String || !remoteScreenIdPattern.hasMatch(id)) {
      _log('openRemote bị chặn: $id');
      return;
    }
    final params = args['params'];
    RemoteRoutes.open(
      id,
      parameters: params is Map
          ? {
              for (final entry in params.entries)
                if (entry.key is String) entry.key as String: '${entry.value}',
            }
          : null,
    );
  }

  static Future<void> _openUrl(
    BuildContext context,
    Map<String, dynamic> args,
  ) async {
    final raw = args['url'];
    final uri = raw is String ? Uri.tryParse(raw) : null;
    if (uri == null || !RemoteActionPolicy.isAllowedUrl(uri)) {
      _log('openUrl bị chặn: $raw');
      return;
    }
    if (args['external'] == true) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    final title = args['title'] is String ? args['title'] as String : uri.host;
    final opener = RemoteContent.host.openWebView;
    if (opener != null) {
      await opener(context, uri, title);
      return;
    }
    await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  }

  static Future<void> _call(
    BuildContext context,
    Map<String, dynamic> args,
  ) async {
    final phone = args['phone'];
    if (phone is! String) {
      return;
    }
    final digits = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (digits.isEmpty) {
      return;
    }
    await launchUrl(
      Uri(scheme: 'tel', path: digits),
      mode: LaunchMode.externalApplication,
    );
  }

  static void _toast(BuildContext context, Map<String, dynamic> args) {
    final message = args['message'];
    if (message is! String || message.isEmpty) {
      return;
    }
    final type = RemoteToastType.values.firstWhereOrNull(
      (value) => value.name == args['toastType'],
    );
    showToast(
      message,
      title: args['title'] is String ? args['title'] as String : null,
      type: type ?? RemoteToastType.info,
    );
  }

  static Future<void> _copy(
    BuildContext context,
    Map<String, dynamic> args,
  ) async {
    final text = args['text'];
    if (text is! String) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    final message = args['message'];
    if (message is String && message.isNotEmpty) {
      showToast(message, type: RemoteToastType.success);
    }
  }

  static void _log(String message) {
    developer.log(message, name: 'RemoteUi');
  }
}
