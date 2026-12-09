import 'dart:io';

/// Công cụ đọc mã Dart ở mức văn bản: khớp ngoặc (bỏ qua chuỗi, comment,
/// `${...}`), tách tham số của một lời gọi. Đủ cho các chỉnh sửa có cấu trúc
/// rõ ràng (GetPage, runApp, EasyLocalization), không thay cho analyzer.
abstract final class DartSource {
  /// Vị trí ký tự đóng khớp với ký tự mở `(`, `[` hoặc `{` tại [open],
  /// hoặc -1.
  static int matchingClose(String src, int open) {
    var depth = 0;
    var i = open;
    while (i < src.length) {
      final skipped = skipNonCode(src, i);
      if (skipped != i) {
        i = skipped;
        continue;
      }
      final c = src[i];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        depth--;
        if (depth == 0) {
          return i;
        }
      }
      i++;
    }
    return -1;
  }

  /// Nếu tại [i] là comment hoặc chuỗi thì trả vị trí ngay sau nó, ngược
  /// lại trả [i].
  static int skipNonCode(String src, int i) {
    if (src.startsWith('//', i)) {
      final end = src.indexOf('\n', i);
      return end < 0 ? src.length : end + 1;
    }
    if (src.startsWith('/*', i)) {
      final end = src.indexOf('*/', i + 2);
      return end < 0 ? src.length : end + 2;
    }
    final c = src[i];
    if (c == "'" || c == '"') {
      final raw = i > 0 && src[i - 1] == 'r' && !_isIdentChar(src, i - 2);
      return _skipString(src, i, raw: raw);
    }
    return i;
  }

  static bool _isIdentChar(String src, int i) {
    if (i < 0) {
      return false;
    }
    final c = src.codeUnitAt(i);
    return (c >= 48 && c <= 57) ||
        (c >= 65 && c <= 90) ||
        (c >= 97 && c <= 122) ||
        c == 95 ||
        c == 36;
  }

  static int _skipString(String src, int start, {required bool raw}) {
    final quote = src[start];
    final triple = src.startsWith('$quote$quote$quote', start);
    final close = triple ? '$quote$quote$quote' : quote;
    var i = start + close.length;
    while (i < src.length) {
      if (!raw && src[i] == r'\') {
        i += 2;
        continue;
      }
      if (!raw && src.startsWith(r'${', i)) {
        final end = matchingClose(src, i + 1);
        i = end < 0 ? src.length : end + 1;
        continue;
      }
      if (src.startsWith(close, i)) {
        return i + close.length;
      }
      if (!triple && src[i] == '\n') {
        return i + 1;
      }
      i++;
    }
    return src.length;
  }

  /// Tách tham số của lời gọi có ngoặc mở tại [open] và đóng tại [close].
  static List<CallArg> splitArgs(String src, int open, int close) {
    final args = <CallArg>[];
    var depth = 0;
    var start = open + 1;
    var i = open + 1;
    void add(int end) {
      // Bỏ khoảng trắng và comment ở hai đầu tham số.
      var s = -1;
      var e = -1;
      var j = start;
      while (j < end) {
        final skipped = skipNonCode(src, j);
        final isComment =
            skipped != j &&
            (src.startsWith('//', j) || src.startsWith('/*', j));
        if (isComment) {
          j = skipped;
          continue;
        }
        if (src[j].trim().isNotEmpty) {
          if (s < 0) {
            s = j;
          }
          e = skipped != j ? skipped : j + 1;
        }
        j = skipped != j ? skipped : j + 1;
      }
      if (s < 0) {
        return;
      }
      if (e > end) {
        e = end;
      }
      final named = RegExp(
        r'^(\w+)\s*:(?!:)\s*',
      ).firstMatch(src.substring(s, e));
      args.add(
        CallArg(
          name: named?.group(1),
          start: s,
          valueStart: s + (named?.end ?? 0),
          end: e,
        ),
      );
    }

    while (i < close) {
      final skipped = skipNonCode(src, i);
      if (skipped != i) {
        i = skipped;
        continue;
      }
      final c = src[i];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        depth--;
      } else if (c == ',' && depth == 0) {
        add(i);
        start = i + 1;
      }
      i++;
    }
    add(close);
    return args;
  }

  /// Mọi lời gọi khớp [pattern] (phải kết thúc bằng `(`), bỏ qua lời gọi
  /// nằm trong chuỗi/comment.
  static List<Call> findCalls(String src, RegExp pattern) {
    final calls = <Call>[];
    final code = codeMask(src);
    for (final match in pattern.allMatches(src)) {
      if (!code[match.start]) {
        continue;
      }
      final open = match.end - 1;
      final close = matchingClose(src, open);
      if (close < 0) {
        continue;
      }
      calls.add(
        Call(
          start: match.start,
          open: open,
          close: close,
          args: splitArgs(src, open, close),
        ),
      );
    }
    return calls;
  }

  /// `true` tại vị trí là mã (không phải chuỗi/comment).
  static List<bool> codeMask(String src) {
    final mask = List<bool>.filled(src.length + 1, true);
    var i = 0;
    while (i < src.length) {
      final skipped = skipNonCode(src, i);
      if (skipped != i) {
        for (var j = i; j < skipped && j < mask.length; j++) {
          mask[j] = false;
        }
        i = skipped;
      } else {
        i++;
      }
    }
    return mask;
  }

  /// Thụt lề của dòng chứa [offset].
  static String indentAt(String src, int offset) {
    final lineStart = src.lastIndexOf('\n', offset - 1) + 1;
    return RegExp(r'^[ \t]*').firstMatch(src.substring(lineStart))!.group(0)!;
  }

  /// Thêm `import '<uri>';` (nếu chưa có), giữ thứ tự dart: → package: (theo
  /// abc) → tương đối như lint `directives_ordering`.
  static String addImport(String src, String uri) {
    if (src.contains("import '$uri'") || src.contains('import "$uri"')) {
      return src;
    }
    final imports = RegExp(
      r'''^import\s+['"]([^'"]+)['"][^;]*;[ \t]*$''',
      multiLine: true,
    ).allMatches(src).toList();
    final line = "import '$uri';";
    if (imports.isEmpty) {
      return '$line\n\n$src';
    }
    String insertBefore(RegExpMatch m) =>
        '${src.substring(0, m.start)}$line\n${src.substring(m.start)}';
    String insertAfter(RegExpMatch m) =>
        '${src.substring(0, m.end)}\n$line${src.substring(m.end)}';

    final group = uri.startsWith('dart:')
        ? 'dart:'
        : uri.startsWith('package:')
        ? 'package:'
        : '';
    bool inGroup(RegExpMatch m) {
      final u = m.group(1)!;
      return group.isEmpty
          ? !u.startsWith('dart:') && !u.startsWith('package:')
          : u.startsWith(group);
    }

    final same = imports.where(inGroup).toList();
    if (same.isNotEmpty) {
      final next = same.where((m) => m.group(1)!.compareTo(uri) > 0);
      return next.isNotEmpty
          ? insertBefore(next.first)
          : insertAfter(same.last);
    }
    if (group == 'dart:') {
      return insertBefore(imports.first);
    }
    if (group == 'package:') {
      final relative = imports.where((m) => !m.group(1)!.startsWith('dart:'));
      return relative.isNotEmpty
          ? insertBefore(relative.first)
          : insertAfter(imports.last);
    }
    return insertAfter(imports.last);
  }
}

class CallArg {
  const CallArg({
    required this.name,
    required this.start,
    required this.valueStart,
    required this.end,
  });

  /// Tên tham số, `null` nếu là tham số vị trí.
  final String? name;
  final int start;
  final int valueStart;
  final int end;

  String value(String src) => src.substring(valueStart, end);
}

class Call {
  const Call({
    required this.start,
    required this.open,
    required this.close,
    required this.args,
  });

  final int start;
  final int open;
  final int close;
  final List<CallArg> args;

  CallArg? arg(String name) {
    for (final arg in args) {
      if (arg.name == name) {
        return arg;
      }
    }
    return null;
  }

  bool contains(Call other) =>
      other.start > start && other.close < close && other != this;
}

/// Một thay đổi văn bản: thay đoạn [start, end) bằng [text].
class TextEdit {
  const TextEdit(this.start, this.end, this.text);

  final int start;
  final int end;
  final String text;

  static String apply(String src, List<TextEdit> edits) {
    final sorted = [...edits]..sort((a, b) => b.start.compareTo(a.start));
    var result = src;
    for (final edit in sorted) {
      result =
          result.substring(0, edit.start) +
          edit.text +
          result.substring(edit.end);
    }
    return result;
  }
}

/// Bảng hằng trong `lib/` (`static const|final` trong class và `const|final`
/// cấp cao nhất) để đọc giá trị tên route, id, tập type: `Routes.orders`,
/// `OrderScreen.routeName`, `_Paths.HOME`, `accountRequiredComponents`…
class ConstIndex {
  ConstIndex._(this._raw);

  factory ConstIndex.scan(Directory lib) {
    final raw = <String, String>{};
    final classPattern = RegExp(
      r'^[ \t]*(?:(?:abstract|final|base|sealed|interface)\s+)*(?:class|mixin|enum)\s+(\w+)',
      multiLine: true,
    );
    final constPattern = RegExp(
      r'static\s+(?:const|final)\s+(?:String\s+)?(\w+)\s*=\s*([^;]+);',
    );
    final topLevelPattern = RegExp(
      r'^(?:const|final)\s+(?:[\w<>?, ]+?\s+)?(\w+)\s*=\s*([^;]+);',
      multiLine: true,
    );
    for (final file in dartFiles(lib)) {
      final src = file.readAsStringSync();
      final classes = classPattern.allMatches(src).toList();
      for (final match in constPattern.allMatches(src)) {
        String? owner;
        for (final cls in classes) {
          if (cls.start < match.start) {
            owner = cls.group(1);
          } else {
            break;
          }
        }
        if (owner != null) {
          raw['$owner.${match.group(1)}'] = match.group(2)!.trim();
        }
      }
      for (final match in topLevelPattern.allMatches(src)) {
        raw.putIfAbsent(match.group(1)!, () => match.group(2)!.trim());
      }
    }
    return ConstIndex._(raw);
  }

  final Map<String, String> _raw;

  /// Giá trị chuỗi của biểu thức [expression], hoặc `null`. Hiểu chuỗi
  /// thường, chuỗi nội suy (`'${Routes.a}/:id'`, `'$routeName/x'`), nối
  /// bằng `+` và tham chiếu tới hằng khác.
  String? resolve(String expression, {String? owner, int depth = 0}) {
    final expr = expression.trim();
    if (depth > 8 || expr.isEmpty) {
      return null;
    }
    final parts = _splitPlus(expr);
    if (parts.length > 1) {
      final buffer = StringBuffer();
      for (final part in parts) {
        final value = resolve(part, owner: owner, depth: depth + 1);
        if (value == null) {
          return null;
        }
        buffer.write(value);
      }
      return buffer.toString();
    }
    final literal = RegExp(r'''^(r?)(['"])(.*)\2$''').firstMatch(expr);
    if (literal != null) {
      final body = literal.group(3)!;
      if (body.contains(literal.group(2)!) && !body.contains(r'\')) {
        return null; // hai chuỗi liền nhau, không phải một literal
      }
      return literal.group(1)!.isNotEmpty
          ? body
          : _interpolate(body, owner, depth);
    }
    final found = _lookup(expr, owner);
    return found == null
        ? null
        : resolve(found.raw, owner: found.owner, depth: depth + 1);
  }

  /// Mã nguồn giá trị của hằng [expression] (`A.b` hoặc `b`), hoặc `null`.
  String? rawOf(String expression, {String? owner}) =>
      _lookup(expression.trim(), owner)?.raw;

  ({String raw, String? owner})? _lookup(String expr, String? owner) {
    final ref = RegExp(r'^(?:(\w+)\.)?(\w+)$').firstMatch(expr);
    if (ref == null) {
      return null;
    }
    final name = ref.group(2)!;
    final cls = ref.group(1) ?? owner;
    final member = cls == null ? null : _raw['$cls.$name'];
    if (member != null) {
      return (raw: member, owner: cls);
    }
    final topLevel = ref.group(1) == null ? _raw[name] : null;
    return topLevel == null ? null : (raw: topLevel, owner: null);
  }

  String? _interpolate(String body, String? owner, int depth) {
    final out = StringBuffer();
    var i = 0;
    while (i < body.length) {
      final c = body[i];
      if (c == r'\' && i + 1 < body.length) {
        out.write(body[i + 1]);
        i += 2;
        continue;
      }
      if (c != r'$') {
        out.write(c);
        i++;
        continue;
      }
      String expr;
      if (body.startsWith(r'${', i)) {
        final close = DartSource.matchingClose(body, i + 1);
        if (close < 0) {
          return null;
        }
        expr = body.substring(i + 2, close);
        i = close + 1;
      } else {
        final name = RegExp(r'^[A-Za-z_]\w*').firstMatch(body.substring(i + 1));
        if (name == null) {
          return null;
        }
        expr = name.group(0)!;
        i += 1 + expr.length;
      }
      final value = resolve(expr, owner: owner, depth: depth + 1);
      if (value == null) {
        return null;
      }
      out.write(value);
    }
    return out.toString();
  }

  /// Tách [expr] theo dấu `+` ở cấp ngoài cùng (ngoài chuỗi/ngoặc).
  static List<String> _splitPlus(String expr) {
    final parts = <String>[];
    var depth = 0;
    var start = 0;
    var i = 0;
    while (i < expr.length) {
      final skipped = DartSource.skipNonCode(expr, i);
      if (skipped != i) {
        i = skipped;
        continue;
      }
      final c = expr[i];
      if (c == '(' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == ']' || c == '}') {
        depth--;
      } else if (c == '+' && depth == 0) {
        parts.add(expr.substring(start, i));
        start = i + 1;
      }
      i++;
    }
    parts.add(expr.substring(start));
    return parts;
  }
}

Iterable<File> dartFiles(Directory dir) => dir.existsSync()
    ? dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
    : const <File>[];
