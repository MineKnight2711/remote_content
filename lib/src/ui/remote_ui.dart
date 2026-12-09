import 'package:flutter/widgets.dart';

import '../content/content_repository.dart';
import '../remote_content_base.dart';
import 'remote_ui_engine.dart';
import 'remote_values.dart';
import 'stac_engine.dart';

/// Điểm vào của lớp render UI từ xa.
abstract final class RemoteUi {
  static final Map<String, RemoteUiEngine> _engines = {};

  static const defaultEngine = 'stac';

  /// Đăng ký engine và gắn bộ kiểm JSON vào [repository]. Gọi bởi
  /// `RemoteContent.init`; thành phần native và action lấy từ
  /// `RemoteContent.host` tại thời điểm gọi.
  static Future<void> init(ContentRepository repository) async {
    final engines = <RemoteUiEngine>[StacEngine()];
    for (final engine in engines) {
      await engine.init();
      _engines[engine.name] = engine;
    }
    repository.uiValidator = (entry, json) =>
        _engines[entry.engine ?? defaultEngine]?.validate(json) ?? false;
  }

  /// Render [document]. Trả về `null` (để dùng fallback) nếu engine không có
  /// hoặc render lỗi; khi lỗi, mục đó bị tắt tới hết phiên.
  static Widget? render(
    BuildContext context,
    RemoteUiDocument document, {
    Map<String, Object?> data = const {},
  }) {
    final engine = _engines[document.entry.engine ?? defaultEngine];
    if (engine == null) {
      return null;
    }
    try {
      final json =
          applyTemplate(document.json, {
                ...?RemoteContent.host.globalData?.call(),
                ...data,
              }, translate: translatorFor(context))
              as Map<String, dynamic>;
      final widget = engine.build(context, json);
      if (widget == null) {
        _reportLater(document.entry.key, 'engine trả về null');
      }
      return widget;
    } catch (error) {
      _reportLater(document.entry.key, error);
      return null;
    }
  }

  /// Bộ dịch cho `{{t.<khoá>}}` theo ngôn ngữ của [context]: bản dịch của app
  /// (`RemoteHost.translate`), rồi chuỗi từ xa của ngôn ngữ đó. Gọi trong
  /// build nên widget vẽ lại khi đổi ngôn ngữ.
  static String? Function(String key) translatorFor(BuildContext context) {
    final language = Localizations.maybeLocaleOf(context)?.languageCode;
    final own = RemoteContent.host.translate;
    final remote = language == null
        ? null
        : RemoteContent.repository?.strings(language);
    return (key) {
      final text = own?.call(key);
      if (text != null && text != key) {
        return text;
      }
      return remote?[key];
    };
  }

  static void _reportLater(String key, Object error) {
    // Không đổi state Rx trong lúc build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      RemoteContent.repository?.reportRenderFailure(key, error);
    });
  }
}
