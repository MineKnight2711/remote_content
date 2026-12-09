import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:stac/stac.dart' as stac;

import '../blocks.dart';
import '../remote_content_base.dart';
import 'props.dart';
import 'remote_actions.dart';
import 'remote_data.dart';
import 'remote_host.dart';
import 'remote_native.dart';
import 'remote_ui_engine.dart';

/// Engine render dùng Stac (https://pub.dev/packages/stac).
///
/// - Chỉ render JSON đã có trong bộ nhớ (`Stac.fromJson`), không dùng Stac
///   Cloud hay tải UI qua mạng.
/// - Các action/widget có sẵn của Stac có thể gọi mạng hoặc điều hướng tự do
///   bị ghi đè bằng parser cùng tên: action thì bỏ qua, widget thì rỗng.
/// - Action đi qua [RemoteActions] (danh sách trắng).
/// - Thành phần native (`app…`) lấy từ [components], mặc định
///   `RemoteContent.host.components`; có sẵn `appFallback` (bản native của
///   màn/slot đang render).
/// - Khối dữ liệu có sẵn: `appData`, `appRepeat`, `appIf` và action
///   `apiSubmit` (gọi API qua `RemoteHost.api`).
/// - Action có `"validate": true` chỉ chạy khi `form` chứa nó hợp lệ.
class StacEngine implements RemoteUiEngine {
  StacEngine({this._components, this._actions});

  static const blockedWidgets = <String>{'dynamicView', 'networkWidget'};

  final Map<String, RemoteComponentBuilder>? _components;
  final Map<String, RemoteActionHandler>? _actions;
  Set<String> _allowedActions = const {};
  bool _initialized = false;

  static final Map<String, RemoteComponentBuilder> _blocks = {
    RemoteBlocks.data: (context, model) => RemoteDataBlock(model: model),
    RemoteBlocks.repeat: buildRemoteRepeat,
    RemoteBlocks.when: buildRemoteIf,
  };

  @override
  String get name => 'stac';

  @override
  Future<void> init() async {
    if (_initialized) {
      return;
    }
    final components = _components ?? RemoteContent.host.components;
    final actions = _actions ?? RemoteActions.handlers;
    for (final type in components.keys) {
      assert(
        isRemoteComponentType(type),
        'Thành phần native "$type" phải bắt đầu bằng "$remoteComponentPrefix"',
      );
    }
    _allowedActions = {...actions.keys, ...RemoteActions.safeBuiltIns};
    await stac.Stac.initialize(
      parsers: [
        for (final type in blockedWidgets) _BlockedWidgetParser(type),
        if (!components.containsKey(remoteFallbackType))
          const _FallbackParser(),
        for (final entry in _blocks.entries)
          if (!components.containsKey(entry.key))
            _ComponentParser(entry.key, entry.value),
        for (final entry in components.entries)
          _ComponentParser(entry.key, entry.value),
      ],
      actionParsers: [
        for (final entry in actions.entries)
          _AppActionParser(entry.key, entry.value),
        for (final type in RemoteActions.blockedBuiltIns)
          _BlockedActionParser(type),
      ],
      override: true,
      showErrorWidgets: false,
      logStackTraces: kDebugMode,
    );
    _initialized = true;
  }

  @override
  bool validate(Map<String, dynamic> json) {
    final type = json['type'];
    if (type is! String ||
        blockedWidgets.contains(type) ||
        stac.StacRegistry.instance.getParser(type) == null ||
        countType(json, remoteFallbackType) > 1) {
      return false;
    }
    return _validateNode(json);
  }

  bool _validateNode(Object? node) {
    if (node is Map) {
      final type = node['type'];
      if (type is String && blockedWidgets.contains(type)) {
        return false;
      }
      // Thành phần native mà bản app này không có thì không render được.
      // (`appBar` là widget có sẵn của Stac nên đã có parser.)
      if (type is String &&
          isRemoteComponentType(type) &&
          stac.StacRegistry.instance.getParser(type) == null) {
        return false;
      }
      final actionType = node['actionType'];
      if (actionType != null &&
          (actionType is! String || !_allowedActions.contains(actionType))) {
        return false;
      }
      return node.values.every(_validateNode);
    }
    if (node is List) {
      return node.every(_validateNode);
    }
    return true;
  }

  @override
  Widget? build(BuildContext context, Map<String, dynamic> json) =>
      stac.Stac.fromJson(json, context);
}

class _AppActionParser extends stac.StacActionParser<Map<String, dynamic>> {
  const _AppActionParser(this.actionType, this.handler);

  @override
  final String actionType;

  final RemoteActionHandler handler;

  @override
  Map<String, dynamic> getModel(Map<String, dynamic> json) => json;

  @override
  FutureOr<dynamic> onCall(BuildContext context, Map<String, dynamic> model) {
    if (model['validate'] == true && !RemoteForm.validate(context)) {
      return null;
    }
    return handler(context, model);
  }
}

class _FallbackParser extends stac.StacParser<Map<String, dynamic>> {
  const _FallbackParser();

  @override
  String get type => remoteFallbackType;

  @override
  Map<String, dynamic> getModel(Map<String, dynamic> json) => json;

  @override
  Widget parse(BuildContext context, Map<String, dynamic> model) =>
      const RemoteFallbackSlot();
}

class _BlockedActionParser extends stac.StacActionParser<Map<String, dynamic>> {
  const _BlockedActionParser(this.actionType);

  @override
  final String actionType;

  @override
  Map<String, dynamic> getModel(Map<String, dynamic> json) => json;

  @override
  FutureOr<dynamic> onCall(BuildContext context, Map<String, dynamic> model) {
    developer.log('Action bị chặn: $actionType', name: 'RemoteUi');
    return null;
  }
}

class _ComponentParser extends stac.StacParser<Map<String, dynamic>> {
  const _ComponentParser(this.type, this.builder);

  @override
  final String type;

  final RemoteComponentBuilder builder;

  @override
  Map<String, dynamic> getModel(Map<String, dynamic> json) => json;

  @override
  Widget parse(BuildContext context, Map<String, dynamic> model) =>
      builder(context, model);
}

class _BlockedWidgetParser extends stac.StacParser<Map<String, dynamic>> {
  const _BlockedWidgetParser(this.type);

  @override
  final String type;

  @override
  Map<String, dynamic> getModel(Map<String, dynamic> json) => json;

  @override
  Widget parse(BuildContext context, Map<String, dynamic> model) =>
      const SizedBox.shrink();
}
