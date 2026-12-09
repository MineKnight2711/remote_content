import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../remote_content_base.dart';
import 'remote_native.dart';
import 'remote_ui.dart';

/// Id màn hình hợp lệ trong route `/remote/<id>` và deep link `/r/<id>`.
final remoteScreenIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

/// Màn hình render từ JSON trong manifest (`screens/<id>`).
///
/// - Mở qua route `/remote/<id>`: [id] lấy từ route, query string thành biến
///   `{{param.<tên>}}`.
/// - Bọc một màn native: `RemoteScreenView(id: 'contact', fallback: ...)`.
///
/// Khi màn từ xa không dùng được (chưa có, bị kill, sai phiên bản, render
/// lỗi, thiếu [requiredTypes]) thì hiện [fallback], hoặc trang "không khả
/// dụng" nếu không có. Nội dung mới áp dụng ngay cả khi đang mở màn hình.
///
/// Màn native có chức năng (camera, form, gọi API, trả kết quả) nên dùng
/// `requiredTypes: RemoteScreenView.keepNative`: layout từ xa phải nhúng
/// `{"type": "appFallback"}` (chính [fallback]) và chỉ thêm banner, tiêu đề…
/// quanh nó; layout thay hẳn màn bị bỏ qua và CLI từ chối publish.
class RemoteScreenView extends StatefulWidget {
  const RemoteScreenView({
    super.key,
    this.id,
    this.fallback,
    this.requiredTypes = const {},
  });

  /// `requiredTypes` của màn có chức năng native: `{'appFallback'}`.
  static const keepNative = remoteKeepNative;

  final String? id;
  final Widget? fallback;

  /// Layout từ xa phải chứa đủ các `type` này, thiếu thì dùng [fallback].
  final Set<String> requiredTypes;

  @override
  State<RemoteScreenView> createState() => _RemoteScreenViewState();
}

class _RemoteScreenViewState extends State<RemoteScreenView> {
  late final String _id;
  late final Map<String, Object?> _data;

  @override
  void initState() {
    super.initState();
    // Get.parameters là biến toàn cục, đổi theo lần điều hướng sau nên phải
    // chụp lại ngay khi tạo màn hình.
    final parameters = Map<String, String>.of(Get.parameters.cast());
    _id = widget.id ?? parameters.remove('id') ?? '';
    _data = {
      for (final entry in parameters.entries) 'param.${entry.key}': entry.value,
    };
  }

  // Giữ state của màn native khi nó chuyển giữa vị trí riêng và vị trí
  // `appFallback` trong layout từ xa.
  final _fallbackKey = GlobalKey();

  Widget get _fallback => KeyedSubtree(
    key: _fallbackKey,
    child: widget.fallback ?? const RemoteScreenUnavailableView(),
  );

  @override
  Widget build(BuildContext context) {
    final repository = RemoteContent.repository;
    if (!remoteScreenIdPattern.hasMatch(_id) || repository == null) {
      return _fallback;
    }
    return Obx(() {
      repository.uiRevision.value;
      final document = repository.screen(_id);
      if (document == null ||
          !acceptsRemoteLayout(document.json, widget.requiredTypes)) {
        return _fallback;
      }
      final rendered = RemoteUi.render(context, document, data: _data);
      if (rendered == null) {
        return _fallback;
      }
      final scoped = RemoteFallbackScope(
        fallback: widget.fallback == null ? null : _fallback,
        child: rendered,
      );
      if (document.json['type'] == 'scaffold') {
        return scoped;
      }
      if (countType(document.json, remoteFallbackType) > 0) {
        // Màn native nhúng bên trong đã có AppBar riêng.
        return Scaffold(body: scoped);
      }
      return Scaffold(
        appBar: AppBar(),
        body: SafeArea(child: scoped),
      );
    });
  }
}

/// Trang hiện khi màn hình từ xa không dùng được và không có màn native thay.
/// App đổi giao diện bằng `RemoteHost.unavailableBuilder`, đổi chữ bằng
/// `RemoteHost.texts`.
class RemoteScreenUnavailableView extends StatelessWidget {
  const RemoteScreenUnavailableView({super.key});

  @override
  Widget build(BuildContext context) {
    final custom = RemoteContent.host.unavailableBuilder;
    if (custom != null) {
      return custom(context);
    }
    final theme = Theme.of(context);
    final texts = RemoteContent.host.texts();
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.cloud_off_outlined,
                  size: 48,
                  color: theme.colorScheme.outline,
                ),
                const SizedBox(height: 16),
                Text(
                  texts.unavailableTitle,
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  texts.unavailableMessage,
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: Text(texts.back),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
