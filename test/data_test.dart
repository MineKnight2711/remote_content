import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:remote_content/remote_content.dart';

import 'helpers.dart';

final _seed = List<int>.generate(32, (i) => i + 1);

final _calls = <RemoteApiRequest>[];
final _toasts = <String>[];
var _orders = <Map<String, Object?>>[];

Future<Object?> _fakeCall(RemoteApiRequest request) async {
  _calls.add(request);
  switch (request.endpoint) {
    case '12':
      return {
        'orders': _orders,
        'total': _orders.fold<int>(0, (sum, o) => sum + (o['total']! as int)),
      };
    case '17':
      _orders = [
        ..._orders,
        {'id': 'D3', 'name': request.params['name'], 'total': 500000},
      ];
      return {'id': 'D3'};
    case 'fail':
      throw const RemoteApiException('Máy chủ bận');
  }
  throw StateError('endpoint lạ ${request.endpoint}');
}

RemoteHost _host({bool trust = false}) => RemoteHost(
  api: RemoteApi(
    call: _fakeCall,
    reads: const {'12', 'fail', '1'},
    writes: const {'17', 'fail'},
    denied: const {'1'},
    reservedParams: const {'idkey'},
    trustSignedContent: trust,
  ),
  showToast: (message, {title, type = RemoteToastType.info}) =>
      _toasts.add(message),
  globalData: () => {'user.name': 'An'},
);

/// Render [json] như `RemoteUi.render`: điền biến chung rồi đưa cho Stac.
Widget _app(Map<String, dynamic> json) => GetMaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Builder(
        builder: (context) => renderRemoteJson(
          context,
          applyTemplate(json, {'user.name': 'An', 'param.shop': 'S1'}),
        ),
      ),
    ),
  ),
);

Map<String, dynamic> _text(String data) => {'type': 'text', 'data': data};

final _ordersLayout = <String, dynamic>{
  'type': 'appData',
  'endpoint': '12',
  'params': {'shop': '{{param.shop}}', 'idkey': 'giả mạo'},
  'child': {
    'type': 'column',
    'children': [
      _text('{{user.name}}: {{data.orders.length}} đơn, {{data.total|money}}'),
      {
        'type': 'appRepeat',
        'items': '{{data.orders}}',
        'as': 'order',
        'template': _text('{{index}}. {{order.name}} {{order.total|money}}'),
        'empty': _text('Chưa có đơn'),
      },
      {
        'type': 'appIf',
        'value': '{{data.orders.length}}',
        'equals': '0',
        'child': _text('Trống'),
        'else': _text('Có đơn'),
      },
    ],
  },
};

void main() {
  test('applyTemplate: {{t.khoá}} dùng translate, thiếu thì hiện khoá', () {
    final json = applyTemplate(
      {
        'a': '{{t.menu.profile}}',
        'b': '{{t.khong.co}} {{name}}',
        'c': '{{t.x}}',
      },
      {'name': 'An'},
      translate: (key) => key == 'menu.profile'
          ? 'Hồ sơ'
          : key == 'x'
          ? '{{name}}'
          : null,
    );
    expect(json, {'a': 'Hồ sơ', 'b': 'khong.co An', 'c': '{ {name}}'});
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    RemoteContent.host = _host();
    await StacEngine().init();
  });

  setUp(() {
    RemoteContent.host = _host();
    _calls.clear();
    _toasts.clear();
    _orders = [
      {'id': 'D1', 'name': 'Bình', 'total': 1250000},
      {'id': 'D2', 'name': 'Chi', 'total': 2000000},
    ];
  });

  group('applyTemplate', () {
    test('đường dẫn lồng, .length, chỉ số và định dạng', () {
      final data = <String, Object?>{
        'user.name': 'An',
        'data': {
          'orders': [
            {'total': 1250000, 'at': '2025-03-04 09:05:00'},
          ],
          'note': 'xin chào',
        },
      };
      String fill(String text) => applyTemplate(text, data)! as String;
      expect(fill('{{user.name}}'), 'An');
      expect(fill('{{data.orders.length}}'), '1');
      expect(fill('{{data.orders.0.total|money}}'), '1.250.000đ');
      expect(fill('{{data.orders.0.total|number}}'), '1.250.000');
      expect(fill('{{data.orders.0.at|date}}'), '04/03/2025');
      expect(fill('{{data.orders.0.at|datetime}}'), '04/03/2025 09:05');
      expect(fill('{{data.note|upper}}'), 'XIN CHÀO');
      expect(fill('{{data.note.length}}'), '8');
      expect(fill('{{data.none.x}}|{{khong_co}}'), '|');
      expect(fill('{{data.orders.0}}'), contains('"total":1250000'));
      expect(fill('{{data.note|khong_co}}'), 'xin chào');
    });

    test('nhánh của khối giữ biến của khối; giá trị không tạo biến mới', () {
      final json =
          applyTemplate(_ordersLayout, {
                'user.name': '{{param.shop}}',
                'param.shop': 'S1',
              })!
              as Map;
      final child = json['child'] as Map;
      final children = child['children'] as List;
      expect(json['params'], {'shop': 'S1', 'idkey': 'giả mạo'});
      expect(
        (children[0] as Map)['data'],
        '{ {param.shop}}: {{data.orders.length}} đơn, {{data.total|money}}',
      );
      expect(
        ((children[1] as Map)['template'] as Map)['data'],
        '{{index}}. {{order.name}} {{order.total|money}}',
      );
    });
  });

  group('ContentManifest.api', () {
    test('đọc, ghi lại; sai định dạng thì lỗi', () {
      final manifest = ContentManifest.fromJson({
        ...manifestJson(version: 1),
        'api': {
          'read': ['12'],
          'write': ['17'],
        },
      });
      expect(manifest.api.read, {'12'});
      expect(manifest.api.write, {'17'});
      expect(manifest.toJson()['api'], {
        'read': ['12'],
        'write': ['17'],
      });
      expect(
        ContentManifest.fromJson(manifestJson(version: 1)).api.isEmpty,
        true,
      );
      expect(
        () => ContentManifest.fromJson({
          ...manifestJson(version: 1),
          'api': {'read': 'x'},
        }),
        throwsA(isA<ContentManifestException>()),
      );
    });
  });

  group('RemoteApiGate', () {
    late Directory tempDir;
    late FakeWorker worker;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('remote_data_test');
      worker = FakeWorker();
    });

    tearDown(() async {
      Get.reset();
      await tempDir.delete(recursive: true);
    });

    Future<void> install({required bool signed}) async {
      final keys = signed ? [await publicKeyOf(_seed)] : <List<int>>[];
      final manifest = {
        ...manifestJson(version: 1),
        'api': {
          'read': ['55', '1'],
          'write': ['56'],
        },
      };
      worker.manifest = signed ? await signManifest(manifest, _seed) : manifest;
      final repo = ContentRepository(
        config: ContentConfig(
          baseUrl: Uri.parse('https://content.test/'),
          appId: 'demo',
          defaultEnv: ContentEnv.staging,
          appVersion: '1.0.0',
          publicKeys: keys,
        ),
        store: ContentStore(tempDir),
        envOverrideStore: MemoryEnvOverrideStore(),
        httpClient: worker.client(),
      );
      await repo.refresh(force: true);
      Get.put<ContentRepository>(repo);
    }

    test('danh sách trong mã; denied luôn thắng', () {
      expect(RemoteApiGate.canRead('12'), isTrue);
      expect(RemoteApiGate.canWrite('12'), isFalse);
      expect(RemoteApiGate.canWrite('17'), isTrue);
      expect(RemoteApiGate.canRead('1'), isFalse);
      RemoteContent.host = const RemoteHost();
      expect(RemoteApiGate.canRead('12'), isFalse);
    });

    test('manifest đã ký thêm endpoint khi app tin nội dung ký', () async {
      await install(signed: true);
      expect(RemoteApiGate.canRead('55'), isFalse);
      RemoteContent.host = _host(trust: true);
      expect(RemoteApiGate.canRead('55'), isTrue);
      expect(RemoteApiGate.canWrite('56'), isTrue);
      expect(RemoteApiGate.canWrite('55'), isFalse);
      expect(RemoteApiGate.canRead('1'), isFalse);
    });

    test('app không bắt buộc chữ ký thì bỏ qua api của manifest', () async {
      await install(signed: false);
      RemoteContent.host = _host(trust: true);
      expect(RemoteApiGate.canRead('55'), isFalse);
    });
  });

  group('Khối dữ liệu', () {
    testWidgets('appData + appRepeat + appIf: tải, lặp, định dạng', (
      tester,
    ) async {
      await tester.pumpWidget(_app(_ordersLayout));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pumpAndSettle();

      expect(find.text('An: 2 đơn, 3.250.000đ'), findsOneWidget);
      expect(find.text('0. Bình 1.250.000đ'), findsOneWidget);
      expect(find.text('1. Chi 2.000.000đ'), findsOneWidget);
      expect(find.text('Có đơn'), findsOneWidget);
      expect(_calls.single.params, {'shop': 'S1'});
      expect(_calls.single.write, isFalse);

      _orders = [];
      RemoteApiGate.reload({'12'});
      await tester.pumpAndSettle();
      expect(find.text('Chưa có đơn'), findsOneWidget);
      expect(find.text('Trống'), findsOneWidget);
    });

    testWidgets('lỗi: nhánh error với {{error.message}} hoặc mặc định', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app({
          'type': 'column',
          'children': [
            {
              'type': 'appData',
              'endpoint': 'fail',
              'child': _text('không tới'),
              'error': _text('Lỗi: {{error.message}}'),
            },
            {'type': 'appData', 'endpoint': '99', 'child': _text('không tới')},
            {'type': 'appData', 'endpoint': '99', 'child': _text('không tới')},
            {'type': 'appData', 'endpoint': '1', 'child': _text('không tới')},
          ],
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('Lỗi: Máy chủ bận'), findsOneWidget);
      expect(
        find.text('Không tải được dữ liệu. Vui lòng thử lại.'),
        findsNWidgets(3),
      );
      expect(find.text('Thử lại'), findsNWidgets(3));
      expect(find.text('không tới'), findsNothing);
      expect(_calls.map((c) => c.endpoint), ['fail']);
    });

    testWidgets('apiSubmit: kiểm form, gửi, tải lại danh sách, onSuccess', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app({
          'type': 'column',
          'children': [
            _ordersLayout,
            {
              'type': 'form',
              'child': {
                'type': 'column',
                'children': [
                  {
                    'type': 'textFormField',
                    'id': 'name',
                    'validatorRules': [
                      {
                        'rule': 'isLength',
                        'options': {'min': 1},
                        'message': 'Nhập tên',
                      },
                    ],
                  },
                  {
                    'type': 'filledButton',
                    'child': _text('Tạo'),
                    'onPressed': {
                      'actionType': 'apiSubmit',
                      'endpoint': '17',
                      'form': true,
                      'validate': true,
                      'params': {'shop': '{{param.shop}}', 'idkey': 'giả mạo'},
                      'reload': ['12'],
                      'onSuccess': {
                        'actionType': 'toast',
                        'message': 'Đã tạo {{response.id}} cho {{user.name}}',
                      },
                    },
                  },
                ],
              },
            },
          ],
        }),
      );
      await tester.pumpAndSettle();
      _calls.clear();

      await tester.tap(find.text('Tạo'));
      await tester.pumpAndSettle();
      expect(find.text('Nhập tên'), findsOneWidget);
      expect(_calls, isEmpty);

      await tester.enterText(find.byType(TextFormField), 'Dũng');
      await tester.tap(find.text('Tạo'));
      await tester.pumpAndSettle();

      expect(_calls.first.endpoint, '17');
      expect(_calls.first.write, isTrue);
      expect(_calls.first.params, {'name': 'Dũng', 'shop': 'S1'});
      expect(_calls.last.endpoint, '12');
      expect(_toasts, ['Đã tạo D3 cho An']);
      expect(find.text('2. Dũng 500.000đ'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('apiSubmit: lỗi thì onError/thông báo; endpoint lạ bị chặn', (
      tester,
    ) async {
      Map<String, dynamic> button(String label, Map<String, dynamic> action) =>
          {'type': 'filledButton', 'child': _text(label), 'onPressed': action};
      await tester.pumpWidget(
        _app({
          'type': 'column',
          'children': [
            button('A', {
              'actionType': 'apiSubmit',
              'endpoint': 'fail',
              'onError': {
                'actionType': 'toast',
                'message': 'Không lưu được: {{error.message}}',
              },
            }),
            button('B', {
              'actionType': 'apiSubmit',
              'endpoint': 'fail',
              'busy': false,
            }),
            button('C', {'actionType': 'apiSubmit', 'endpoint': '12'}),
          ],
        }),
      );
      await tester.tap(find.text('A'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('B'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('C'));
      await tester.pumpAndSettle();
      expect(_toasts, ['Không lưu được: Máy chủ bận', 'Máy chủ bận']);
      expect(_calls.map((c) => c.endpoint), ['fail', 'fail']);
    });
  });
}
