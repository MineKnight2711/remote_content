import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../content/content_config.dart';
import '../remote_content_base.dart';
import 'remote_actions.dart';
import 'remote_host.dart';

/// Công tắc ẩn cho QA: chạm [taps] lần liên tiếp (mỗi lần cách nhau không
/// quá [window]) vào [child] để đổi qua lại nội dung staging/prod trên bản
/// release. Thường bọc dòng số phiên bản:
///
/// ```dart
/// ContentEnvTapSwitch(child: Text('Phiên bản 1.2.3${contentEnvSuffix()}'))
/// ```
class ContentEnvTapSwitch extends StatefulWidget {
  const ContentEnvTapSwitch({
    super.key,
    required this.child,
    this.taps = 10,
    this.window = const Duration(seconds: 2),
    this.onSwitched,
  });

  final Widget child;
  final int taps;
  final Duration window;

  /// Gọi sau khi đã đổi môi trường (vd. để `update()` controller).
  final VoidCallback? onSwitched;

  @override
  State<ContentEnvTapSwitch> createState() => _ContentEnvTapSwitchState();
}

class _ContentEnvTapSwitchState extends State<ContentEnvTapSwitch> {
  int _count = 0;
  DateTime? _lastTapAt;

  Future<void> _onTap() async {
    final now = DateTime.now();
    final last = _lastTapAt;
    if (last == null || now.difference(last) > widget.window) {
      _count = 0;
    }
    _lastTapAt = now;
    if (++_count < widget.taps) {
      return;
    }
    _count = 0;
    if (await toggleContentEnv()) {
      widget.onSwitched?.call();
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: _onTap,
    child: widget.child,
  );
}

/// Hỏi xác nhận rồi đổi staging ↔ prod. Trả về `true` nếu đã đổi.
Future<bool> toggleContentEnv() async {
  final texts = RemoteContent.host.texts();
  final repository = RemoteContent.repository;
  if (repository == null || !repository.config.enabled) {
    RemoteActions.showToast(
      texts.envSwitchUnavailable,
      type: RemoteToastType.warning,
    );
    return false;
  }
  final next = repository.env.value == ContentEnv.staging
      ? ContentEnv.prod
      : ContentEnv.staging;
  final label = next.name.toUpperCase();
  final confirmed = await Get.dialog<bool>(
    AlertDialog(
      title: Text(texts.envSwitchTitle),
      content: Text(texts.envSwitchConfirm(label)),
      actions: [
        TextButton(
          onPressed: () => Get.back<bool>(result: false),
          child: Text(texts.cancel),
        ),
        FilledButton(
          onPressed: () => Get.back<bool>(result: true),
          child: Text(texts.confirm),
        ),
      ],
    ),
  );
  if (confirmed != true) {
    return false;
  }
  await repository.switchEnv(next);
  RemoteActions.showToast(texts.envSwitched(label));
  return true;
}

/// `' · STAGING v123'` khi đang dùng môi trường khác mặc định, ngược lại
/// chuỗi rỗng. Ghép sau dòng số phiên bản để QA biết đang xem nội dung nào.
String contentEnvSuffix() {
  final repository = RemoteContent.repository;
  if (repository == null || !repository.isEnvOverridden) {
    return '';
  }
  final version = repository.activeManifest?.version;
  return ' · ${repository.env.value.name.toUpperCase()}'
      '${version == null ? '' : ' v$version'}';
}
