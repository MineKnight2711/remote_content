import 'package:flutter/widgets.dart';
import 'package:get/get.dart';

import '../remote_content_base.dart';
import 'remote_native.dart';
import 'remote_ui.dart';

/// Chỗ cắm widget từ xa. Khi manifest có slot [id] hợp lệ thì render JSON,
/// ngược lại (chưa có, bị kill, sai phiên bản, lỗi render) hiện [fallback].
///
/// [data] là các biến được phép dùng trong JSON dưới dạng `{{key}}`.
/// [requiredTypes]: JSON phải chứa đủ các `type` này (vd. ô nhập và nút đăng
/// nhập), thiếu thì dùng [fallback]. Widget native có chức năng thì dùng
/// [remoteKeepNative]: JSON phải nhúng `{"type": "appFallback"}` (chính
/// [fallback]) và chỉ trang trí quanh nó. [wrapRemote] bọc riêng bản từ xa
/// (vd. `Scaffold` + `Form`).
class RemoteSlot extends StatefulWidget {
  const RemoteSlot({
    super.key,
    required this.id,
    required this.fallback,
    this.data = const {},
    this.requiredTypes = const {},
    this.wrapRemote,
  });

  final String id;
  final Widget fallback;
  final Map<String, Object?> data;
  final Set<String> requiredTypes;
  final Widget Function(Widget remote)? wrapRemote;

  @override
  State<RemoteSlot> createState() => _RemoteSlotState();
}

class _RemoteSlotState extends State<RemoteSlot> {
  // Giữ state của bản native khi nó chuyển giữa vị trí riêng và vị trí
  // `appFallback` trong layout từ xa.
  final _fallbackKey = GlobalKey();

  Widget get _fallback =>
      KeyedSubtree(key: _fallbackKey, child: widget.fallback);

  @override
  Widget build(BuildContext context) {
    final repository = RemoteContent.repository;
    if (repository == null) {
      return _fallback;
    }
    return Obx(() {
      repository.uiRevision.value;
      final document = repository.slot(widget.id);
      if (document == null ||
          !acceptsRemoteLayout(document.json, widget.requiredTypes)) {
        return _fallback;
      }
      final remote = RemoteUi.render(context, document, data: widget.data);
      if (remote == null) {
        return _fallback;
      }
      final scoped = RemoteFallbackScope(fallback: _fallback, child: remote);
      return widget.wrapRemote?.call(scoped) ?? scoped;
    });
  }
}
