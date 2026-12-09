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
/// - `CONTENT_BASE_URL`: gốc của Worker (https). Nhiều địa chỉ cách nhau bởi
///   dấu phẩy: địa chỉ đầu là chính, các địa chỉ sau là bản sao dự phòng (cùng
///   cấu trúc `/v1/...`, xem `export`), thử lần lượt khi địa chỉ trước lỗi.
///   Để trống thì tắt hoàn toàn nội dung từ xa (app chạy bằng UI/chuỗi có
///   sẵn).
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
    this.mirrorUrls = const [],
    this.bundleDir = defaultBundleDir,
  });

  /// Thư mục asset chứa snapshot nội dung đóng kèm bản build (lệnh `bundle`).
  static const defaultBundleDir = 'assets/remote_content/';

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

    final urls = parseBaseUrls(value('CONTENT_BASE_URL'));

    final rawAppId = value('CONTENT_APP_ID');
    return ContentConfig(
      baseUrl: urls.firstOrNull,
      mirrorUrls: urls.skip(1).toList(),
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

  /// Bản sao dự phòng của [baseUrl], thử theo thứ tự khi địa chỉ trước lỗi.
  final List<Uri> mirrorUrls;

  /// Thư mục asset của snapshot đóng kèm (`null`: không dùng).
  final String? bundleDir;

  final String appId;
  final ContentEnv defaultEnv;
  final String appVersion;
  final List<List<int>> publicKeys;

  bool get enabled => baseUrl != null;

  bool get requiresSignature => publicKeys.isNotEmpty;

  /// [baseUrl] rồi tới [mirrorUrls].
  List<Uri> get baseUrls => [?baseUrl, ...mirrorUrls];

  Uri manifestUri(ContentEnv env, [Uri? base]) =>
      (base ?? baseUrl!).resolve('v1/$appId/${env.name}/manifest.json');

  Uri objectUri(String sha256, [Uri? base]) =>
      (base ?? baseUrl!).resolve('v1/$appId/o/$sha256.json');

  /// Asset manifest của snapshot cho [env].
  String bundledManifestAsset(ContentEnv env) =>
      '${bundleDir ?? defaultBundleDir}manifest.${env.name}.json';

  /// Asset của một file nội dung trong snapshot.
  String bundledObjectAsset(String sha256) =>
      '${bundleDir ?? defaultBundleDir}$sha256.json';

  /// Các địa chỉ https hợp lệ trong [raw] (cách nhau bởi dấu phẩy), bỏ trùng.
  static List<Uri> parseBaseUrls(String raw) {
    final urls = <Uri>[];
    for (final part in raw.split(',')) {
      final text = part.trim();
      if (text.isEmpty) {
        continue;
      }
      final parsed = Uri.tryParse(text.endsWith('/') ? text : '$text/');
      if (parsed != null &&
          parsed.scheme == 'https' &&
          parsed.host.isNotEmpty &&
          !urls.contains(parsed)) {
        urls.add(parsed);
      }
    }
    return urls;
  }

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
