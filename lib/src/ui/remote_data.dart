import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:stac/stac.dart' as stac;

import '../blocks.dart';
import '../remote_content_base.dart';
import 'remote_api.dart';
import 'remote_values.dart';

/// Khối `appData`: gọi endpoint đọc qua [RemoteApiGate] rồi render `child`
/// với dữ liệu trả về (`{{data.*}}`, đổi tên bằng `as`).
///
/// - Đang tải: `loading` (mặc định vòng chờ). Lỗi: `error` với
///   `{{error.message}}` (mặc định câu lỗi + nút thử lại).
/// - `"refresh": true`: kéo xuống để tải lại (khi `child` cuộn được).
/// - Tải lại khi `apiSubmit` có `reload` trúng endpoint này, khi `params`
///   đổi, hoặc khi app gọi `RemoteApiGate.reload()`.
class RemoteDataBlock extends StatefulWidget {
  const RemoteDataBlock({super.key, required this.model});

  final Map<String, dynamic> model;

  @override
  State<RemoteDataBlock> createState() => _RemoteDataBlockState();
}

class _RemoteDataBlockState extends State<RemoteDataBlock> {
  StreamSubscription<Set<String>?>? _reloads;
  String _requestKey = '';
  int _generation = 0;
  bool _loading = true;
  bool _hasData = false;
  Object? _data;
  String? _error;

  Object? _childFrom;
  Map<String, dynamic>? _childModel;
  Object? _childJson;

  String get _endpoint {
    final endpoint = widget.model['endpoint'];
    return endpoint is String ? endpoint : '';
  }

  Map<String, String> get _params =>
      RemoteApiGate.paramsOf(widget.model['params']);

  String get _key {
    final params = _params.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return '$_endpoint ${jsonEncode(Map.fromEntries(params))}';
  }

  @override
  void initState() {
    super.initState();
    _reloads = RemoteApiGate.reloads.listen((endpoints) {
      if (endpoints == null || endpoints.contains(_endpoint)) {
        unawaited(_load());
      }
    });
    unawaited(_load());
  }

  @override
  void didUpdateWidget(RemoteDataBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_key != _requestKey) {
      _hasData = false;
      _data = null;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    unawaited(_reloads?.cancel());
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    _requestKey = _key;
    if (mounted && _error != null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    } else {
      _loading = true;
    }
    try {
      final data = await RemoteApiGate.read(_endpoint, _params);
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _data = data;
        _hasData = true;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _loading = false;
        _error = RemoteApiGate.messageOf(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    if (_hasData) {
      if (!identical(_childFrom, _data) || !identical(_childModel, model)) {
        _childFrom = _data;
        _childModel = model;
        _childJson = applyTemplate(model['child'], {
          RemoteBlocks.nameOf(model): _data,
        });
      }
      final child = renderRemoteJson(context, _childJson);
      return model['refresh'] == true
          ? RefreshIndicator(onRefresh: _load, child: child)
          : child;
    }
    final error = _error;
    if (error != null && !_loading) {
      final errorJson = model['error'];
      if (errorJson is Map) {
        return renderRemoteJson(
          context,
          applyTemplate(errorJson, {
            'error': {'message': error},
          }),
        );
      }
      return _DefaultError(message: error, onRetry: _load);
    }
    final loading = model['loading'];
    if (loading is Map) {
      return renderRemoteJson(context, loading);
    }
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: CircularProgressIndicator.adaptive(),
      ),
    );
  }
}

class _DefaultError extends StatelessWidget {
  const _DefaultError({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final texts = RemoteContent.host.texts();
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            TextButton(onPressed: onRetry, child: Text(texts.retry)),
          ],
        ),
      ),
    );
  }
}

/// Khối `appRepeat`: lặp `template` theo `items` (danh sách, thường là
/// `"{{data.orders}}"`). Mỗi phần tử là `{{item.*}}` (đổi tên bằng `as`), vị
/// trí (từ 0) là `{{index}}`.
///
/// `layout`: `column` (mặc định, nằm trong khối cuộn khác), `list` (danh sách
/// tự cuộn, dựng dần khi cuộn; thêm `"shrinkWrap": true` nếu nằm trong khối
/// cuộn khác), `wrap`. Thêm `spacing`, `padding` (số), `limit` (lấy tối đa N
/// phần tử), `empty` (hiện khi danh sách rỗng).
Widget buildRemoteRepeat(BuildContext context, Map<String, dynamic> model) {
  final template = model['template'];
  var items = _itemsOf(model['items']);
  if (template is! Map || items == null) {
    return const SizedBox.shrink();
  }
  final limit = model['limit'];
  if (limit is int && limit >= 0 && items.length > limit) {
    items = items.sublist(0, limit);
  }
  if (items.isEmpty) {
    return renderRemoteJson(context, model['empty']);
  }
  final list = items;
  final name = RemoteBlocks.nameOf(model);
  Widget item(BuildContext context, int index) => renderRemoteJson(
    context,
    applyTemplate(template, {name: list[index], 'index': index}),
  );
  final spacing = model['spacing'] is num
      ? (model['spacing'] as num).toDouble()
      : 0.0;
  final padding = model['padding'] is num
      ? EdgeInsets.all((model['padding'] as num).toDouble())
      : EdgeInsets.zero;
  switch (model['layout']) {
    case 'list':
      final shrinkWrap = model['shrinkWrap'] == true;
      return ListView.separated(
        padding: padding,
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        itemCount: list.length,
        itemBuilder: item,
        separatorBuilder: (_, _) => SizedBox(height: spacing),
      );
    case 'wrap':
      return Padding(
        padding: padding,
        child: Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [for (var i = 0; i < list.length; i++) item(context, i)],
        ),
      );
    default:
      return Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < list.length; i++) ...[
              if (i > 0 && spacing > 0) SizedBox(height: spacing),
              item(context, i),
            ],
          ],
        ),
      );
  }
}

List<Object?>? _itemsOf(Object? value) {
  if (value is List) {
    return value;
  }
  if (value is String && value.trim().startsWith('[')) {
    try {
      final decoded = jsonDecode(value);
      return decoded is List ? decoded : null;
    } on FormatException {
      return null;
    }
  }
  return null;
}

/// Khối `appIf`: hiện `child` khi `value` "có" (khác rỗng, `false`, `0`,
/// `null`, `[]`, `{}`), hoặc khi `value` bằng `equals` (chuỗi hoặc danh sách
/// chuỗi); ngược lại hiện `else`. `"not": true` đảo điều kiện.
Widget buildRemoteIf(BuildContext context, Map<String, dynamic> model) {
  final value = RemoteFormatters.textOf(model['value']).trim();
  final equals = model['equals'];
  var ok = switch (equals) {
    null => !const {
      '',
      'false',
      '0',
      'null',
      '[]',
      '{}',
    }.contains(value.toLowerCase()),
    List() => equals.map(RemoteFormatters.textOf).contains(value),
    _ => RemoteFormatters.textOf(equals) == value,
  };
  if (model['not'] == true) {
    ok = !ok;
  }
  return renderRemoteJson(context, ok ? model['child'] : model['else']);
}

/// Render một nhánh JSON đã điền biến; không phải widget hợp lệ thì rỗng.
Widget renderRemoteJson(BuildContext context, Object? json) {
  if (json is! Map<String, dynamic>) {
    return const SizedBox.shrink();
  }
  return stac.Stac.fromJson(json, context) ?? const SizedBox.shrink();
}
