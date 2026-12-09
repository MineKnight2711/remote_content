/// Khối dữ liệu có sẵn của package, dùng chung cho app (render) và CLI (kiểm
/// layout). Không phụ thuộc Flutter.
abstract final class RemoteBlocks {
  /// `{"type": "appData", "endpoint": "12", "params": {...}, "as": "data",
  /// "child": {...}, "loading": {...}, "error": {...}}`: gọi API đọc rồi render
  /// `child` với biến `{{data.*}}`.
  static const data = 'appData';

  /// `{"type": "appRepeat", "items": "{{data.orders}}", "as": "item",
  /// "template": {...}, "empty": {...}}`: lặp `template` theo danh sách, mỗi
  /// phần tử là `{{item.*}}`, vị trí là `{{index}}`.
  static const repeat = 'appRepeat';

  /// `{"type": "appIf", "value": "{{data.paid}}", "equals": "1",
  /// "child": {...}, "else": {...}}`.
  static const when = 'appIf';

  /// Action `{"actionType": "apiSubmit", "endpoint": "17", "params": {...},
  /// "form": true, "validate": true, "reload": true, "onSuccess": {...},
  /// "onError": {...}}`: gọi API ghi rồi chạy action theo kết quả.
  static const submit = 'apiSubmit';

  static const types = <String>{data, repeat, when};

  /// Kiểu bố cục của `appRepeat`.
  static const repeatLayouts = <String>{'column', 'list', 'wrap'};

  /// Định dạng có sẵn: `{{data.total|money}}`.
  static const formatters = <String>{
    'number',
    'money',
    'date',
    'datetime',
    'upper',
    'lower',
    'trim',
    'json',
  };

  /// Biến mà khối [node] gán cho từng nhánh con: nhánh đó được điền biến
  /// thường ngay, còn các biến này để sau, khi khối có dữ liệu.
  static Map<String, Set<String>> boundNames(Map<Object?, Object?> node) {
    final type = node['type'];
    if (type == data) {
      return {
        'child': {_name(node['as'], 'data')},
        'error': {'error'},
      };
    }
    if (type == repeat) {
      return {
        'template': {_name(node['as'], 'item'), 'index'},
      };
    }
    if (node['actionType'] == submit) {
      return {
        'onSuccess': {'response'},
        'onError': {'error'},
      };
    }
    return const {};
  }

  /// Tên biến hợp lệ cho `as`.
  static final namePattern = RegExp(r'^[A-Za-z_]\w*$');

  static String _name(Object? value, String fallback) =>
      value is String && namePattern.hasMatch(value) ? value : fallback;

  /// Tên biến `as` của khối (mặc định `data`/`item`).
  static String nameOf(Map<Object?, Object?> node) =>
      _name(node['as'], node['type'] == repeat ? 'item' : 'data');
}
