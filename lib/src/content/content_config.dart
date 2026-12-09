import 'manifest_signature.dart';

/// Môi trường nội dung từ xa. Tách biệt với môi trường API của app.
enum ContentEnv {
  staging,
  prod;

  static ContentEnv? tryParse(String? raw) {
    final value = raw?.trim().toLowerCase();
    for (final env in ContentEnv.values) {
      if (env.name == value) {
        return env;
      }
    }
    if (value == 'production') {
      return ContentEnv.prod;
    }
    return null;
  }
}

/// Cấu hình cho hệ thống nội dung từ xa (R2 + Worker).
///
/// Các khóa (đọc từ `.env` qua [ContentConfig.fromValues] hoặc
/// `--dart-define`):
/// - `CONTENT_BASE_URL`: gốc của Worker (https). Để trống thì tắt hoàn toàn
///   nội dung từ xa (app chạy bằng UI/chuỗi có sẵn).
/// - `CONTENT_ENV`: `staging` hoặc `prod` (mặc định `prod`).
/// - `CONTENT_APP_ID`: mã app trên Worker. Một Worker phục vụ nhiều app.
/// - `CONTENT_PUBLIC_KEYS`: public key Ed25519 (base64, cách nhau bởi dấu
///   phẩy). Khi có, app chỉ nhận manifest có chữ ký hợp lệ.
class ContentConfig {
  const ContentConfig({
    required this.baseUrl,
    required this.appId,
    required this.defaultEnv,
    required this.appVersion,
    this.publicKeys = const [],
  });

  /// Đọc cấu hình bằng [read] (vd. `dotenv.maybeGet`). Khóa nào [read] trả
  /// `null` (hoặc ném lỗi) thì lấy từ `--dart-define`.
  factory ContentConfig.fromValues(
    String? Function(String key) read, {
    required String appVersion,
    required String defaultAppId,
  }) {
    String value(String key) {
      String? raw;
      try {
        raw = read(key);
      } catch (_) {
        raw = null;
      }
      raw ??= dartDefine(key);
      return raw.trim().replaceAll('"', '').replaceAll("'", '');
    }

    final rawUrl = value('CONTENT_BASE_URL');
    Uri? baseUrl;
    if (rawUrl.isNotEmpty) {
      final normalized = rawUrl.endsWith('/') ? rawUrl : '$rawUrl/';
      final parsed = Uri.tryParse(normalized);
      if (parsed != null &&
          parsed.scheme == 'https' &&
          parsed.host.isNotEmpty) {
        baseUrl = parsed;
      }
    }

    final rawAppId = value('CONTENT_APP_ID');
    return ContentConfig(
      baseUrl: baseUrl,
      appId: appIdPattern.hasMatch(rawAppId) ? rawAppId : defaultAppId,
      defaultEnv: ContentEnv.tryParse(value('CONTENT_ENV')) ?? ContentEnv.prod,
      appVersion: appVersion,
      publicKeys: parsePublicKeys(value('CONTENT_PUBLIC_KEYS')),
    );
  }

  /// Chỉ đọc từ `--dart-define`.
  factory ContentConfig.fromDartDefines({
    required String appVersion,
    required String defaultAppId,
  }) => ContentConfig.fromValues(
    (_) => null,
    appVersion: appVersion,
    defaultAppId: defaultAppId,
  );

  static const keys = [
    'CONTENT_BASE_URL',
    'CONTENT_ENV',
    'CONTENT_APP_ID',
    'CONTENT_PUBLIC_KEYS',
  ];

  /// Phiên bản manifest mà package này hiểu được.
  static const supportedManifestSchema = 1;

  /// Phiên bản schema UI (JSON của slot/screen) render được.
  static const supportedUiSchema = 1;

  /// Engine render UI có sẵn.
  static const supportedEngines = {'stac'};

  /// Giới hạn kích thước một file nội dung, tránh tải file bất thường.
  static const maxObjectBytes = 512 * 1024;

  /// Khoảng cách tối thiểu giữa hai lần kiểm tra manifest khi app quay lại.
  static const refreshInterval = Duration(minutes: 5);

  static const requestTimeout = Duration(seconds: 10);

  static final appIdPattern = RegExp(r'^[a-z0-9_-]{1,64}$');

  final Uri? baseUrl;
  final String appId;
  final ContentEnv defaultEnv;
  final String appVersion;
  final List<List<int>> publicKeys;

  bool get enabled => baseUrl != null;

  bool get requiresSignature => publicKeys.isNotEmpty;

  Uri manifestUri(ContentEnv env) =>
      baseUrl!.resolve('v1/$appId/${env.name}/manifest.json');

  Uri objectUri(String sha256) => baseUrl!.resolve('v1/$appId/o/$sha256.json');

  /// Giá trị `--dart-define` của một khóa trong [keys].
  static String dartDefine(String key) => switch (key) {
    'CONTENT_BASE_URL' => const String.fromEnvironment('CONTENT_BASE_URL'),
    'CONTENT_ENV' => const String.fromEnvironment('CONTENT_ENV'),
    'CONTENT_APP_ID' => const String.fromEnvironment('CONTENT_APP_ID'),
    'CONTENT_PUBLIC_KEYS' => const String.fromEnvironment(
      'CONTENT_PUBLIC_KEYS',
    ),
    _ => '',
  };
}
