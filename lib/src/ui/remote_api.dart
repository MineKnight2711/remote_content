import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:stac/stac.dart' as stac;

import '../remote_content_base.dart';
import 'remote_actions.dart';
import 'remote_host.dart';
import 'remote_native.dart';
import 'remote_values.dart';

/// Một lần gọi API từ layout từ xa.
class RemoteApiRequest {
  const RemoteApiRequest({
    required this.endpoint,
    required this.params,
    required this.write,
  });

  /// Tên endpoint do app tự định nghĩa (vd. mã `type` của API cũ, `"12"`).
  final String endpoint;

  /// Tham số dạng chuỗi, đã bỏ các khoá trong `RemoteApi.reservedParams`.
  final Map<String, String> params;

  /// `true` cho `apiSubmit`, `false` cho `appData`.
  final bool write;

  @override
  String toString() => 'RemoteApiRequest($endpoint, write: $write)';
}

/// Lỗi có câu thông báo hiện được cho người dùng (`{{error.message}}`).
class RemoteApiException implements Exception {
  const RemoteApiException(this.message);

  final String message;

  @override
  String toString() => 'RemoteApiException: $message';
}

typedef RemoteApiCall = Future<Object?> Function(RemoteApiRequest request);

/// Cho layout từ xa gọi API của chính app (`appData`, `apiSubmit`).
///
/// App tự gọi bằng client của mình trong [call] (gắn token, base URL, kiểm
/// lỗi), nên JSON không thấy và không đổi được token. Endpoint dùng được:
/// [reads]/[writes] trong mã app, cộng `api.read`/`api.write` của manifest
/// nếu [trustSignedContent] và app bắt buộc chữ ký; trừ [denied].
class RemoteApi {
  const RemoteApi({
    required this.call,
    this.reads = const {},
    this.writes = const {},
    this.denied = const {},
    this.reservedParams = const {},
    this.trustSignedContent = false,
    this.timeout = const Duration(seconds: 20),
    this.errorMessage,
  });

  /// Gọi API, trả về phần dữ liệu (đã kiểm lỗi). Ném [RemoteApiException]
  /// để hiện câu lỗi riêng.
  final RemoteApiCall call;

  /// Endpoint đọc (`appData`) cho phép sẵn trong bản app này.
  final Set<String> reads;

  /// Endpoint ghi (`apiSubmit`) cho phép sẵn trong bản app này.
  final Set<String> writes;

  /// Không bao giờ cho gọi từ layout (đăng nhập, đổi mật khẩu…), kể cả khi
  /// manifest khai báo.
  final Set<String> denied;

  /// Khoá tham số do app tự gắn (vd. `idkey`, `type`): bị bỏ khỏi `params`
  /// của JSON để layout không ghi đè được.
  final Set<String> reservedParams;

  /// Nhận thêm endpoint từ `api` của manifest đã ký (chỉ khi app bắt buộc
  /// chữ ký). Cho phép thêm tính năng gọi API mới mà không ra bản app.
  final bool trustSignedContent;

  final Duration timeout;

  /// Câu lỗi cho người dùng từ lỗi bất kỳ của [call]. `null`: lấy
  /// [RemoteApiException.message], còn lại dùng `RemoteTexts.apiError`.
  final String? Function(Object error)? errorMessage;
}

/// Kiểm quyền và gọi API cho các khối dữ liệu.
abstract final class RemoteApiGate {
  static final _reloads = StreamController<Set<String>?>.broadcast();
  static final Map<String, Future<Object?>> _reading = {};
  static final Set<String> _submitting = {};

  /// Yêu cầu tải lại: `null` là mọi `appData`, còn lại là các endpoint.
  static Stream<Set<String>?> get reloads => _reloads.stream;

  /// Cho các `appData` đang hiện tải lại (sau khi app tự ghi dữ liệu chẳng
  /// hạn). [endpoints] `null`: tất cả.
  static void reload([Set<String>? endpoints]) => _reloads.add(endpoints);

  static bool canRead(String endpoint) => _allowed(endpoint, write: false);

  static bool canWrite(String endpoint) => _allowed(endpoint, write: true);

  static bool _allowed(String endpoint, {required bool write}) {
    final api = RemoteContent.host.api;
    if (api == null || endpoint.isEmpty || api.denied.contains(endpoint)) {
      return false;
    }
    if ((write ? api.writes : api.reads).contains(endpoint)) {
      return true;
    }
    final repository = RemoteContent.repository;
    if (!api.trustSignedContent ||
        repository == null ||
        !repository.config.requiresSignature) {
      return false;
    }
    final policy = repository.activeManifest?.api;
    return (write ? policy?.write : policy?.read)?.contains(endpoint) ?? false;
  }

  /// Gọi endpoint đọc. Hai `appData` giống nhau cùng lúc dùng chung một lần
  /// gọi.
  static Future<Object?> read(String endpoint, Map<String, String> params) {
    if (!canRead(endpoint)) {
      _log('appData bị chặn: endpoint "$endpoint" chưa được cho phép');
      return Future.error(RemoteApiException(_texts.apiError));
    }
    final key = '$endpoint ${jsonEncode(_sorted(params))}';
    return _reading[key] ??= _send(endpoint, params, write: false).whenComplete(
      () {
        // Không trả về Future đã xoá: whenComplete sẽ chờ chính nó.
        _reading.remove(key);
      },
    );
  }

  static Future<Object?> _send(
    String endpoint,
    Map<String, String> params, {
    required bool write,
  }) {
    final api = RemoteContent.host.api!;
    final reserved = api.reservedParams.map((k) => k.toLowerCase()).toSet();
    final clean = {
      for (final entry in params.entries)
        if (!reserved.contains(entry.key.toLowerCase())) entry.key: entry.value,
    };
    return api
        .call(RemoteApiRequest(endpoint: endpoint, params: clean, write: write))
        .timeout(api.timeout);
  }

  /// Câu lỗi hiện cho người dùng.
  static String messageOf(Object error) {
    final custom = RemoteContent.host.api?.errorMessage?.call(error);
    if (custom != null && custom.isNotEmpty) {
      return custom;
    }
    return error is RemoteApiException ? error.message : _texts.apiError;
  }

  /// `params` trong JSON → chuỗi (bỏ giá trị `null`).
  static Map<String, String> paramsOf(Object? value) => {
    if (value is Map)
      for (final entry in value.entries)
        if (entry.key is String && entry.value != null)
          entry.key as String: RemoteFormatters.textOf(entry.value),
  };

  /// Action `apiSubmit`. Thứ tự: kiểm form (`"validate": true`), gửi
  /// `params` (+ ô nhập của form nếu `"form": true`; `params` thắng khi
  /// trùng), tải lại `appData` (`"reload": true` hoặc danh sách endpoint), rồi
  /// chạy `onSuccess` (`{{response.*}}`) hoặc `onError` (`{{error.message}}`,
  /// mặc định hiện thông báo lỗi). Trong lúc gửi hiện vòng chờ (tắt bằng
  /// `"busy": false`), bấm lại không gửi thêm.
  static Future<void> submit(
    BuildContext context,
    Map<String, dynamic> args,
  ) async {
    final endpoint = args['endpoint'];
    if (endpoint is! String || !canWrite(endpoint)) {
      _log('apiSubmit bị chặn: endpoint "$endpoint" chưa được cho phép');
      return;
    }
    final params = {
      if (args['form'] == true) ...paramsOf(RemoteForm.values(context)),
      ...paramsOf(args['params']),
    };
    if (!_submitting.add(endpoint)) {
      return;
    }
    final navigator = args['busy'] == false
        ? null
        : Navigator.maybeOf(context, rootNavigator: true);
    if (navigator != null) {
      unawaited(
        showDialog<void>(
          context: navigator.context,
          barrierDismissible: false,
          useRootNavigator: true,
          builder: (_) => const PopScope(
            canPop: false,
            child: Center(child: CircularProgressIndicator.adaptive()),
          ),
        ),
      );
    }
    Object? response;
    Object? failure;
    try {
      response = await _send(endpoint, params, write: true);
    } catch (error) {
      failure = error;
      _log('apiSubmit "$endpoint" lỗi: $error');
    } finally {
      _submitting.remove(endpoint);
      if (navigator != null && navigator.mounted) {
        navigator.pop();
      }
    }
    if (failure == null) {
      final reloadArg = args['reload'];
      if (reloadArg == true) {
        reload();
      } else if (reloadArg is String) {
        reload({reloadArg});
      } else if (reloadArg is List) {
        reload(reloadArg.whereType<String>().toSet());
      }
    }
    if (!context.mounted) {
      return;
    }
    if (failure == null) {
      await _run(args['onSuccess'], {'response': response}, context);
      return;
    }
    final message = messageOf(failure);
    final onError = args['onError'];
    if (onError is Map) {
      await _run(onError, {
        'error': {'message': message},
      }, context);
    } else {
      RemoteActions.showToast(message, type: RemoteToastType.error);
    }
  }

  static Future<void> _run(
    Object? action,
    Map<String, Object?> values,
    BuildContext context,
  ) async {
    if (action is! Map) {
      return;
    }
    final json = applyTemplate(action, values);
    if (json is Map<String, dynamic>) {
      await stac.Stac.onCallFromJson(json, context);
    }
  }

  static RemoteTexts get _texts => RemoteContent.host.texts();

  static Map<String, String> _sorted(Map<String, String> params) =>
      Map.fromEntries(
        params.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
      );

  static void _log(String message) => developer.log(message, name: 'RemoteUi');
}
