import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Worker giả: phục vụ manifest và file nội dung theo sha256.
class FakeWorker {
  FakeWorker({this.appId = 'demo'});

  final String appId;
  final objects = <String, List<int>>{};
  Map<String, dynamic>? manifest;
  String etag = '"v1"';
  int manifestRequests = 0;
  int objectRequests = 0;
  bool fail = false;

  String add(Object json) {
    final bytes = utf8.encode(jsonEncode(json));
    final sha = sha256.convert(bytes).toString();
    objects[sha] = bytes;
    return sha;
  }

  http.Client client() => MockClient((request) async {
    if (fail) {
      return http.Response('down', 500);
    }
    final path = request.url.path;
    if (RegExp('^/v1/$appId/(staging|prod)/manifest.json\$').hasMatch(path)) {
      manifestRequests++;
      final current = manifest;
      if (current == null) {
        return http.Response('not found', 404);
      }
      if (request.headers['If-None-Match'] == etag) {
        return http.Response('', 304);
      }
      return http.Response.bytes(
        utf8.encode(jsonEncode(current)),
        200,
        headers: {'etag': etag},
      );
    }
    final match = RegExp(
      '^/v1/$appId/o/([a-f0-9]{64})\\.json\$',
    ).firstMatch(path);
    if (match != null) {
      objectRequests++;
      final bytes = objects[match.group(1)];
      return bytes == null
          ? http.Response('not found', 404)
          : http.Response.bytes(bytes, 200);
    }
    return http.Response('not found', 404);
  });
}

Map<String, dynamic> readFixture(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

Map<String, dynamic> manifestJson({
  required int version,
  String env = 'staging',
  Map<String, dynamic> strings = const {},
  Map<String, dynamic> slots = const {},
  Map<String, dynamic> screens = const {},
  List<Object> kill = const [],
}) => {
  'schema': 1,
  'version': version,
  'env': env,
  'strings': strings,
  'slots': slots,
  'screens': screens,
  'kill': kill,
};

/// Public key Ed25519 của [seed] (32 byte), để dựng repo bắt buộc chữ ký.
Future<List<int>> publicKeyOf(List<int> seed) async =>
    (await (await Ed25519().newKeyPairFromSeed(seed)).extractPublicKey()).bytes;
