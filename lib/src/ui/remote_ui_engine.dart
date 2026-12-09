import 'package:flutter/widgets.dart';

/// Engine render JSON thành widget. Bọc sau interface để có thể đổi Stac
/// sang engine khác mà không đụng tới `RemoteSlot` hay màn hình.
abstract interface class RemoteUiEngine {
  /// Tên engine, khớp với trường `engine` trong manifest.
  String get name;

  Future<void> init();

  /// Kiểm JSON lúc tải về (chưa có BuildContext). Trả về `false` thì file
  /// bị loại, app dùng fallback.
  bool validate(Map<String, dynamic> json);

  /// Render JSON. Trả về `null` nếu không render được.
  Widget? build(BuildContext context, Map<String, dynamic> json);
}
