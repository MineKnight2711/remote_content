/// Nơi lưu môi trường nội dung do QA chọn (công tắc ẩn staging/prod).
///
/// Mặc định package lưu trong thư mục cache (xem `ContentStore`). App đã có
/// chỗ lưu riêng (SharedPreferences…) thì truyền adapter vào
/// `RemoteContent.init(envOverrideStore: ...)`.
abstract interface class EnvOverrideStore {
  /// Tên môi trường đã chọn (`staging`/`prod`), `null` nếu dùng mặc định.
  Future<String?> read();

  /// `null` để xóa (quay về môi trường mặc định của bản build).
  Future<void> write(String? value);
}

/// Lưu trong bộ nhớ, dùng cho test.
class MemoryEnvOverrideStore implements EnvOverrideStore {
  MemoryEnvOverrideStore([this.value]);

  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String? value) async => this.value = value;
}
