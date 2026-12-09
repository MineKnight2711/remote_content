/// So sánh phiên bản dạng `major.minor.patch` (bỏ qua phần `+build`).
///
/// Trả về số âm nếu [a] < [b], 0 nếu bằng, số dương nếu [a] > [b].
/// Phần không phải số được coi là 0.
int compareAppVersions(String a, String b) {
  final left = _parts(a);
  final right = _parts(b);
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    if (l != r) {
      return l.compareTo(r);
    }
  }
  return 0;
}

List<int> _parts(String version) {
  final core = version.trim().split('+').first.split('-').first;
  if (core.isEmpty) {
    return const [0];
  }
  return core.split('.').map((part) => int.tryParse(part) ?? 0).toList();
}
