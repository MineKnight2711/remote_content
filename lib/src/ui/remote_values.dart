import 'dart:convert';

import '../blocks.dart';
import '../remote_content_base.dart';

/// Định dạng dùng trong `{{giá_trị|tên}}`.
typedef RemoteFormatter = String Function(Object? value);

/// Định dạng có sẵn. App đổi hoặc thêm bằng `RemoteHost.formatters`.
abstract final class RemoteFormatters {
  static final Map<String, RemoteFormatter> defaults = {
    'number': (value) => _group(_number(value)),
    'money': (value) {
      final number = _number(value);
      return number == null ? textOf(value) : '${_group(number)}đ';
    },
    'date': (value) => _date(value, time: false),
    'datetime': (value) => _date(value, time: true),
    'upper': (value) => textOf(value).toUpperCase(),
    'lower': (value) => textOf(value).toLowerCase(),
    'trim': (value) => textOf(value).trim(),
    'json': jsonEncode,
  };

  /// Định dạng đang dùng: mặc định + của app.
  static Map<String, RemoteFormatter> get current => {
    ...defaults,
    ...RemoteContent.host.formatters,
  };

  /// Giá trị → chữ: `null` thành rỗng, object/danh sách thành JSON.
  static String textOf(Object? value) => switch (value) {
    null => '',
    String() => value,
    Map() || List() => jsonEncode(value),
    _ => '$value',
  };

  static num? _number(Object? value) => switch (value) {
    num() => value,
    String() => num.tryParse(value.trim()),
    _ => null,
  };

  /// 1250000 → `1.250.000`; số lẻ giữ 2 chữ số sau dấu phẩy.
  static String _group(num? value) {
    if (value == null) {
      return '';
    }
    final negative = value < 0;
    final abs = value.abs();
    final whole = abs.truncate();
    final digits = '$whole';
    final buffer = StringBuffer(negative ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) {
        buffer.write('.');
      }
      buffer.write(digits[i]);
    }
    final fraction = abs - whole;
    if (fraction > 0.000001) {
      final decimals = fraction.toStringAsFixed(2).substring(2);
      final trimmed = decimals.replaceFirst(RegExp(r'0+$'), '');
      if (trimmed.isNotEmpty) {
        buffer.write(',$trimmed');
      }
    }
    return buffer.toString();
  }

  /// Nhận ISO 8601 (`2025-01-02 10:11:12`), Unix giây hoặc mili giây.
  static String _date(Object? value, {required bool time}) {
    DateTime? date;
    if (value is DateTime) {
      date = value;
    } else if (value is num) {
      date = _fromEpoch(value);
    } else if (value is String) {
      final trimmed = value.trim();
      final number = num.tryParse(trimmed);
      date = number != null ? _fromEpoch(number) : DateTime.tryParse(trimmed);
    }
    if (date == null) {
      return textOf(value);
    }
    final local = date.isUtc ? date.toLocal() : date;
    String two(int n) => n.toString().padLeft(2, '0');
    final day = '${two(local.day)}/${two(local.month)}/${local.year}';
    return time ? '$day ${two(local.hour)}:${two(local.minute)}' : day;
  }

  static DateTime _fromEpoch(num value) => DateTime.fromMillisecondsSinceEpoch(
    (value > 100000000000 ? value : value * 1000).round(),
  );
}

final _templatePattern = RegExp(r'\{\{\s*([\w.]+)\s*(?:\|\s*(\w+)\s*)?\}\}');

/// Thay `{{key}}` / `{{key|định_dạng}}` trong mọi chuỗi của [json] bằng giá
/// trị trong [data].
///
/// - Khoá có thể là khoá phẳng (`user.name`) hoặc đường dẫn vào object/danh
///   sách (`data.orders.0.total`, `data.orders.length`).
/// - Khoá không có được thay bằng chuỗi rỗng; object/danh sách thành JSON.
/// - Nhánh con của khối dữ liệu (`appData.child`, `appRepeat.template`,
///   `apiSubmit.onSuccess`…) giữ nguyên các biến mà khối đó gán (`data`,
///   `item`, `response`…) để điền sau; [pending] là các biến như vậy.
/// - `{{t.<khoá>}}` là chuỗi dịch của khoá theo [translate] (mặc định
///   `RemoteHost.translate`); không có bản dịch thì hiện khoá.
/// - Giá trị chèn vào không được tạo biến mới: `{{` trong giá trị bị tách.
Object? applyTemplate(
  Object? json,
  Map<String, Object?> data, {
  Set<String> pending = const {},
  Map<String, RemoteFormatter>? formatters,
  String? Function(String key)? translate,
}) => _apply(
  json,
  data,
  pending,
  formatters ?? RemoteFormatters.current,
  translate ?? RemoteContent.host.translate,
);

/// Tiền tố biến dịch: `{{t.<khoá>}}`.
const translationPrefix = 't.';

Object? _apply(
  Object? json,
  Map<String, Object?> data,
  Set<String> pending,
  Map<String, RemoteFormatter> formatters,
  String? Function(String key)? translate,
) {
  if (json is String) {
    if (!json.contains('{{')) {
      return json;
    }
    return json.replaceAllMapped(_templatePattern, (match) {
      final path = match.group(1)!;
      if (pending.contains(path.split('.').first)) {
        return match.group(0)!;
      }
      final Object? value;
      if (path.startsWith(translationPrefix) &&
          path.length > translationPrefix.length) {
        final key = path.substring(translationPrefix.length);
        value = translate?.call(key) ?? key;
      } else {
        value = lookupValue(data, path);
      }
      final formatter = match.group(2) == null
          ? null
          : formatters[match.group(2)];
      final text = formatter != null
          ? formatter(value)
          : RemoteFormatters.textOf(value);
      return text.replaceAll('{{', '{ {');
    });
  }
  if (json is Map) {
    final bound = RemoteBlocks.boundNames(json);
    return <String, dynamic>{
      for (final entry in json.entries)
        entry.key as String: _apply(
          entry.value,
          data,
          bound[entry.key] == null
              ? pending
              : {...pending, ...?bound[entry.key]},
          formatters,
          translate,
        ),
    };
  }
  if (json is List) {
    return [
      for (final item in json)
        _apply(item, data, pending, formatters, translate),
    ];
  }
  return json;
}

/// Giá trị của [path] trong [data]: khoá phẳng trước (`user.name`), rồi tới
/// đường dẫn (`data.orders.0.total`, `.length`). Không có thì `null`.
Object? lookupValue(Map<String, Object?> data, String path) {
  if (data.containsKey(path)) {
    return data[path];
  }
  final parts = path.split('.');
  for (var i = parts.length - 1; i >= 1; i--) {
    final head = parts.take(i).join('.');
    if (data.containsKey(head)) {
      return _walk(data[head], parts.skip(i));
    }
  }
  return null;
}

Object? _walk(Object? value, Iterable<String> parts) {
  var current = value;
  for (final part in parts) {
    if (current is Map) {
      if (current.containsKey(part)) {
        current = current[part];
      } else if (part == 'length') {
        current = current.length;
      } else {
        return null;
      }
    } else if (current is List) {
      if (part == 'length') {
        current = current.length;
        continue;
      }
      final index = int.tryParse(part);
      if (index == null || index < 0 || index >= current.length) {
        return null;
      }
      current = current[index];
    } else if (current is String && part == 'length') {
      current = current.length;
    } else {
      return null;
    }
  }
  return current;
}
