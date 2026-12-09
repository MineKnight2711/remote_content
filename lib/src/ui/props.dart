import 'package:flutter/widgets.dart';

/// Tiền tố tên thành phần native: `{"type": "appXxx"}`. JSON dùng tên
/// `app…` mà bản app không có sẽ bị từ chối khi tải về (trừ widget có sẵn
/// của Stac như `appBar`).
const remoteComponentPrefix = 'app';

bool isRemoteComponentType(String type) =>
    type.startsWith(remoteComponentPrefix);

/// Màu `#RRGGBB` hoặc `#AARRGGBB` trong props; sai định dạng thì `null`.
Color? remoteColor(Object? value) {
  if (value is! String || !value.startsWith('#')) {
    return null;
  }
  final hex = value.substring(1);
  final parsed = int.tryParse(hex, radix: 16);
  if (parsed == null) {
    return null;
  }
  return switch (hex.length) {
    6 => Color(0xFF000000 | parsed),
    8 => Color(parsed),
    _ => null,
  };
}

double? remoteDouble(Object? value) => value is num ? value.toDouble() : null;

String? remoteString(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

bool? remoteBool(Object? value) => value is bool ? value : null;
