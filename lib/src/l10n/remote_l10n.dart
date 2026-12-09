import 'package:flutter/widgets.dart';

import '../remote_content_base.dart';

/// Bản ghi đè chuỗi từ xa cho [languageCode], `null` nếu không có/bị tắt.
Map<String, String>? remoteStrings(String languageCode) =>
    RemoteContent.repository?.strings(languageCode);

/// Tăng mỗi khi bộ chuỗi từ xa đổi. Đọc trong `Obx` để build lại.
int get remoteStringsRevision =>
    RemoteContent.repository?.stringsRevision.value ?? 0;

/// Bọc delegate gen-l10n (vd. `AppLocalizations.delegate`) để gắn bản ghi đè
/// từ xa. [overlay] thường là constructor của lớp sinh bởi
/// `dart run remote_content gen-l10n`:
///
/// ```dart
/// RemoteOverlayLocalizationsDelegate<AppLocalizations>(
///   base: AppLocalizations.delegate,
///   overlay: RemoteAppLocalizations.new,
///   revision: remoteStringsRevision,
/// )
/// ```
///
/// Tạo lại với [revision] mới để `Localizations` nạp lại chuỗi.
class RemoteOverlayLocalizationsDelegate<T> extends LocalizationsDelegate<T> {
  const RemoteOverlayLocalizationsDelegate({
    required this.base,
    required this.overlay,
    this.revision = 0,
  });

  final LocalizationsDelegate<T> base;
  final T Function(T base, Map<String, String> overrides) overlay;
  final int revision;

  @override
  bool isSupported(Locale locale) => base.isSupported(locale);

  @override
  Future<T> load(Locale locale) => base.load(locale).then((value) {
    final overrides = remoteStrings(locale.languageCode);
    return overrides == null || overrides.isEmpty
        ? value
        : overlay(value, overrides);
  });

  @override
  bool shouldReload(RemoteOverlayLocalizationsDelegate<T> old) =>
      old.revision != revision;
}

/// Trộn bản ghi đè dạng phẳng (`{"home.title": "..."}`) vào bản dịch lồng
/// nhau (easy_localization). Chỉ thay khóa đã có và là chuỗi; trả bản sao.
Map<String, dynamic> mergeRemoteTranslations(
  Map<String, dynamic> translations,
  Map<String, String> overrides,
) {
  Map<String, dynamic> copy(Map<dynamic, dynamic> source) => {
    for (final entry in source.entries)
      '${entry.key}': entry.value is Map
          ? copy(entry.value as Map<dynamic, dynamic>)
          : entry.value,
  };

  final result = copy(translations);
  for (final MapEntry(:key, :value) in overrides.entries) {
    final parts = key.split('.');
    Map<String, dynamic>? node = result;
    for (final part in parts.take(parts.length - 1)) {
      final next = node?[part];
      node = next is Map<String, dynamic> ? next : null;
    }
    if (node != null && node[parts.last] is String) {
      node[parts.last] = value;
    }
  }
  return result;
}
