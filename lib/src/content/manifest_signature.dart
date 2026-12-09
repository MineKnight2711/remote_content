// Ký và kiểm chữ ký Ed25519 cho manifest nội dung từ xa.
//
// Dart thuần (không import Flutter) để dùng chung cho app và CLI
// `remote_content`.
//
// Chữ ký nằm trong chính manifest:
//   "signature": {"alg": "ed25519", "kid": "<16 hex>", "sig": "<base64>"}
// và ký trên JSON chuẩn hóa của manifest khi đã bỏ trường "signature":
// khóa object sắp xếp tăng dần (theo code unit UTF-16), không khoảng trắng.
// Cách chuẩn hóa này trùng với `JSON.stringify` có sắp khóa bên JavaScript.
import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

const _signatureField = 'signature';

String canonicalJson(Object? value) => jsonEncode(_canonicalize(value));

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final sorted = SplayTreeMap<String, Object?>();
    for (final entry in value.entries) {
      sorted[entry.key as String] = _canonicalize(entry.value);
    }
    return sorted;
  }
  if (value is List) {
    return [for (final item in value) _canonicalize(item)];
  }
  return value;
}

List<int> _signedBytes(Map<String, dynamic> manifest) {
  final copy = Map<String, dynamic>.of(manifest)..remove(_signatureField);
  return utf8.encode(canonicalJson(copy));
}

/// Mã khóa: 16 ký tự hex đầu của sha256(public key).
String manifestKeyId(List<int> publicKey) =>
    crypto.sha256.convert(publicKey).toString().substring(0, 16);

/// Giải mã danh sách public key base64 (cách nhau bởi dấu phẩy). Bỏ qua
/// giá trị không phải khóa Ed25519 32 byte.
List<List<int>> parsePublicKeys(String raw) {
  final keys = <List<int>>[];
  for (final part in raw.split(',')) {
    final value = part.trim();
    if (value.isEmpty) {
      continue;
    }
    try {
      final bytes = base64.decode(value);
      if (bytes.length == 32) {
        keys.add(bytes);
      }
    } on FormatException {
      continue;
    }
  }
  return keys;
}

/// Trả về bản sao của [manifest] có chữ ký mới (chữ ký cũ nếu có bị thay).
/// [seed] là private key Ed25519 32 byte.
Future<Map<String, dynamic>> signManifest(
  Map<String, dynamic> manifest,
  List<int> seed,
) async {
  final algorithm = Ed25519();
  final keyPair = await algorithm.newKeyPairFromSeed(seed);
  final publicKey = await keyPair.extractPublicKey();
  final signature = await algorithm.sign(
    _signedBytes(manifest),
    keyPair: keyPair,
  );
  return Map<String, dynamic>.of(manifest)
    ..[_signatureField] = {
      'alg': 'ed25519',
      'kid': manifestKeyId(publicKey.bytes),
      'sig': base64.encode(signature.bytes),
    };
}

/// `true` nếu [manifest] có chữ ký hợp lệ của một trong [publicKeys].
Future<bool> verifyManifestSignature(
  Map<String, dynamic> manifest,
  List<List<int>> publicKeys,
) async {
  final field = manifest[_signatureField];
  if (field is! Map || field['alg'] != 'ed25519' || field['sig'] is! String) {
    return false;
  }
  final List<int> signatureBytes;
  try {
    signatureBytes = base64.decode(field['sig'] as String);
  } on FormatException {
    return false;
  }
  if (signatureBytes.length != 64) {
    return false;
  }

  final kid = field['kid'];
  final candidates = kid is String
      ? publicKeys.where((key) => manifestKeyId(key) == kid)
      : publicKeys;
  final message = _signedBytes(manifest);
  final algorithm = Ed25519();
  for (final key in candidates) {
    final ok = await algorithm.verify(
      message,
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
      ),
    );
    if (ok) {
      return true;
    }
  }
  return false;
}
