import 'dart:io';

import 'dart_source.dart';

/// Thư mục con thường chứa view của một module; module là thư mục cha.
const _viewDirs = {
  'views',
  'view',
  'ui',
  'screens',
  'screen',
  'pages',
  'page',
  'widgets',
  'presentation',
};

/// Số class tối đa lần theo từ một màn hình.
const _maxClasses = 40;

/// Class được lần theo dù nằm ngoài module (controller, state…).
final _stateHolder = RegExp(
  r'(?:Controller|Logic|ViewModel|Bloc|Cubit|Store|Notifier)$',
);

final _signals = <String, RegExp>{
  'camera/quét mã': RegExp(
    r'\b(?:MobileScanner\w*|CameraController|CameraPreview|availableCameras|'
    r'ImagePicker|QRView\w*|FlutterBarcodeScanner|BarcodeScanner\w*)\b',
  ),
  'nhập liệu': RegExp(
    r'\b(?:TextFormField|TextField|CupertinoTextField|TextEditingController)\b',
  ),
  'trả kết quả': RegExp(
    r'\bGet\.back\s*(?:<[^>()]*>)?\(\s*result\s*:|'
    r'\bNavigator\.(?:of\([^)]*\)\.)?pop\s*(?:<[^>()]*>)?\(\s*\w+\s*,\s*[^)\s]',
  ),
  'dữ liệu động (controller/API)': RegExp(
    r'\b(?:GetxController|GetxService|GetView\s*<|GetWidget\s*<|'
    r'Get\.find\s*[<(]|Get\.put\s*[<(]|Obx\s*\(|GetX\s*<|GetBuilder\s*<|'
    r'FutureBuilder|StreamBuilder|ChangeNotifier|Cubit\s*<|Bloc\s*<)',
  ),
  'cần arguments': RegExp(r'\bGet\.arguments\b'),
};

/// Nhận diện màn native có chức năng mà layout JSON thay hẳn sẽ làm mất:
/// camera, ô nhập, trả kết quả, dữ liệu từ controller/API, `arguments`, hoặc
/// được mở bằng `await Get.toNamed(...)`. Chỉ đọc văn bản nên có thể báo
/// thừa; báo thừa thì an toàn (màn chỉ bị khoá giữ native).
class ScreenRiskScanner {
  ScreenRiskScanner._(
    this._lib,
    this._classes,
    this._awaited,
    this._withArguments,
  );

  factory ScreenRiskScanner.scan(Directory root, ConstIndex index) {
    final lib = Directory('${root.path}/lib').absolute;
    final classes = <String, List<_ClassSource>>{};
    final awaited = <String>{};
    final withArguments = <String>{};
    final classPattern = RegExp(
      r'^[ \t]*(?:(?:abstract|final|base|sealed|interface)\s+)*class\s+(\w+)',
      multiLine: true,
    );
    final navigation = RegExp(
      r'\bGet\.(?:toNamed|offNamed|offAndToNamed|offAllNamed)\s*'
      r'(?:<[^>()]*>)?\s*\(',
    );
    for (final file in dartFiles(lib)) {
      final src = file.readAsStringSync();
      final code = DartSource.codeMask(src);
      for (final match in classPattern.allMatches(src)) {
        if (!code[match.start]) {
          continue;
        }
        final open = src.indexOf('{', match.end);
        final close = open < 0 ? -1 : DartSource.matchingClose(src, open);
        if (close < 0) {
          continue;
        }
        classes
            .putIfAbsent(match.group(1)!, () => [])
            .add(_ClassSource(file, src.substring(match.start, close + 1)));
      }
      if (!src.contains('Get.')) {
        continue;
      }
      for (final call in DartSource.findCalls(src, navigation)) {
        final first = call.args.where((a) => a.name == null).firstOrNull;
        final path = first == null ? null : index.resolve(first.value(src));
        if (path == null) {
          continue;
        }
        final before = src.substring(
          call.start < 40 ? 0 : call.start - 40,
          call.start,
        );
        final after = src.substring(
          call.close + 1,
          call.close + 40 > src.length ? src.length : call.close + 40,
        );
        if (RegExp(r'\bawait\s*\(?\s*$').hasMatch(before) ||
            RegExp(r'^\s*\.then\s*[<(]').hasMatch(after)) {
          awaited.add(path);
        }
        if (call.arg('arguments') != null) {
          withArguments.add(path);
        }
      }
    }
    return ScreenRiskScanner._(lib, classes, awaited, withArguments);
  }

  final Directory _lib;
  final Map<String, List<_ClassSource>> _classes;
  final Set<String> _awaited;
  final Set<String> _withArguments;
  final Map<String, List<String>> _cache = {};

  /// Lý do màn hiện bởi biểu thức [widget] (vd. `const ScannerView()`) tại
  /// route [path] cần giữ native; rỗng nếu có vẻ là màn tĩnh.
  List<String> reasons(String widget, String? path) {
    final reasons = <String>[...?_classReasons(_widgetClass(widget))];
    if (path != null) {
      if (_awaited.any((p) => routeMatches(path, p))) {
        reasons.add('nơi mở chờ kết quả');
      }
      if (_withArguments.any((p) => routeMatches(path, p)) &&
          !reasons.contains('cần arguments')) {
        reasons.add('được mở kèm arguments');
      }
    }
    return reasons;
  }

  List<String>? _classReasons(String? name) {
    if (name == null) {
      return null;
    }
    final root = _classes[name]?.firstOrNull;
    if (root == null) {
      return null;
    }
    return _cache.putIfAbsent(name, () {
      final code = _closure(name, root).map((c) => _stripComments(c.source));
      final text = code.join('\n');
      return [
        for (final MapEntry(key: label, value: pattern) in _signals.entries)
          if (pattern.hasMatch(text)) label,
      ];
    });
  }

  /// Class của màn hình và các class nó dùng: class riêng (`_X`) cùng file,
  /// class trong cùng module, và controller/state ở bất kỳ đâu.
  List<_ClassSource> _closure(String name, _ClassSource root) {
    final module = _moduleDir(root.file);
    final seen = <String>{name};
    final result = <_ClassSource>[root];
    for (var i = 0; i < result.length && result.length < _maxClasses; i++) {
      final current = result[i];
      for (final match in RegExp(r'\b_?[A-Z]\w*').allMatches(current.source)) {
        final ref = match.group(0)!;
        if (!seen.add(ref)) {
          continue;
        }
        final candidates = _classes[ref];
        if (candidates == null) {
          continue;
        }
        final target = ref.startsWith('_')
            ? candidates
                  .where((c) => c.file.path == current.file.path)
                  .firstOrNull
            : candidates.first;
        if (target == null) {
          continue;
        }
        final inModule =
            module != null && target.file.absolute.path.startsWith(module);
        if (ref.startsWith('_') || inModule || _stateHolder.hasMatch(ref)) {
          result.add(target);
        }
      }
    }
    return result;
  }

  /// Thư mục module của [file] (bỏ cấp `views/`, `ui/`…), `null` nếu là
  /// chính `lib/`.
  String? _moduleDir(File file) {
    var dir = file.parent.absolute;
    final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
    if (_viewDirs.contains(name)) {
      dir = dir.parent;
    }
    if (dir.path == _lib.path || !dir.path.startsWith(_lib.path)) {
      return null;
    }
    return '${dir.path}/';
  }

  static String? _widgetClass(String widget) => RegExp(
    r'^(?:const\s+|new\s+)?([A-Z]\w*)(?:\.\w+)?\s*(?:<[^>()]*>)?\s*\(',
  ).firstMatch(widget.trim())?.group(1);

  static String _stripComments(String source) => source
      .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
      .replaceAllMapped(RegExp(r'(^|[^:])//[^\n]*'), (m) => m[1]!);
}

class _ClassSource {
  _ClassSource(this.file, this.source);

  final File file;
  final String source;
}

/// Đường dẫn [called] (vd. `/scan/qr`) có mở route [route] (vd.
/// `/scan/:type`) không.
bool routeMatches(String route, String called) {
  final path = called.split('?').first;
  if (route == path) {
    return true;
  }
  final a = route.split('/');
  final b = path.split('/');
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (!a[i].startsWith(':') && a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
