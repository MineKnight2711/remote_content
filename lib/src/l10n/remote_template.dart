final _placeholderPattern = RegExp(r'\{(\w+)\}');

/// Điền `{name}` trong chuỗi ghi đè từ xa.
///
/// Trả về `null` nếu chuỗi dùng placeholder không có trong [args], để
/// người gọi quay về bản trong ARB thay vì hiện `{abc}` cho người dùng.
String? fillRemoteTemplate(String template, Map<String, Object?> args) {
  var valid = true;
  final result = template.replaceAllMapped(_placeholderPattern, (match) {
    final name = match.group(1)!;
    if (!args.containsKey(name)) {
      valid = false;
      return match.group(0)!;
    }
    return '${args[name] ?? ''}';
  });
  return valid ? result : null;
}
