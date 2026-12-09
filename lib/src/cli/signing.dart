import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import '../content/manifest_signature.dart';
import 'project.dart';

/// Private key (seed Ed25519 32 byte, base64) để ký manifest:
/// `$CONTENT_SIGNING_KEY_FILE`, hoặc `~/.config/app-content/<app>.ed25519.key`.
File signingKeyFile(String app) {
  final override = Platform.environment['CONTENT_SIGNING_KEY_FILE'];
  if (override != null && override.isNotEmpty) {
    return File(override);
  }
  final home =
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      '.';
  return File('$home/.config/app-content/$app.ed25519.key');
}

/// Ký [manifest] nếu có key. Không có key: cảnh báo và trả bản không ký,
/// trừ khi `CONTENT_REQUIRE_SIGNING=1` (khi đó dừng).
Future<Map<String, dynamic>> signIfConfigured(
  Map<String, dynamic> manifest,
  String app, {
  void Function(String message)? log,
}) async {
  void write(String message) =>
      log == null ? stderr.writeln(message) : log(message);
  final keyFile = signingKeyFile(app);
  if (!keyFile.existsSync()) {
    if (Platform.environment['CONTENT_REQUIRE_SIGNING'] == '1') {
      throw CliException(
        'Thiếu key ký ${keyFile.path} (CONTENT_REQUIRE_SIGNING=1)',
        78,
      );
    }
    write(
      'CẢNH BÁO: không thấy ${keyFile.path}, manifest KHÔNG được ký. '
      'App có CONTENT_PUBLIC_KEYS sẽ bỏ qua manifest này.',
    );
    return Map<String, dynamic>.of(manifest)..remove('signature');
  }
  final seed = readSeed(keyFile);
  final signed = await signManifest(manifest, seed);
  write('Đã ký manifest bằng key ${(signed['signature'] as Map)['kid']}');
  return signed;
}

List<int> readSeed(File keyFile) {
  final List<int> seed;
  try {
    seed = base64.decode(keyFile.readAsStringSync().trim());
  } on FormatException {
    throw CliException('${keyFile.path} không phải base64', 78);
  }
  if (seed.length != 32) {
    throw CliException('${keyFile.path} phải là seed Ed25519 32 byte', 78);
  }
  return seed;
}

/// Public key (base64) của key ký đang có, hoặc `null`.
Future<String?> signingPublicKey(String app) async {
  final keyFile = signingKeyFile(app);
  if (!keyFile.existsSync()) {
    return null;
  }
  final keyPair = await Ed25519().newKeyPairFromSeed(readSeed(keyFile));
  return base64.encode((await keyPair.extractPublicKey()).bytes);
}

/// Tạo cặp khóa mới; private key ghi vào [signingKeyFile] (quyền 600).
Future<({File file, String publicKey, String kid})> generateSigningKey(
  String app, {
  String? out,
}) async {
  final file = out != null ? File(out) : signingKeyFile(app);
  if (file.existsSync()) {
    throw CliException(
      '${file.path} đã tồn tại, không ghi đè. Xóa file hoặc dùng --out khác.',
      73,
    );
  }
  final random = Random.secure();
  final seed = List<int>.generate(32, (_) => random.nextInt(256));
  final keyPair = await Ed25519().newKeyPairFromSeed(seed);
  final publicKey = (await keyPair.extractPublicKey()).bytes;

  file.parent.createSync(recursive: true);
  file.writeAsStringSync('${base64.encode(seed)}\n');
  if (!Platform.isWindows) {
    await Process.run('chmod', ['600', file.path]);
  }
  return (
    file: file,
    publicKey: base64.encode(publicKey),
    kid: manifestKeyId(publicKey),
  );
}
