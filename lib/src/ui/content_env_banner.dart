import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../remote_content_base.dart';

/// Hiện dải "STAGING" khi app đang dùng môi trường nội dung khác
/// môi trường mặc định của bản build (bật bằng [ContentEnvTapSwitch]).
/// Đặt trong `builder` của `GetMaterialApp`.
class ContentEnvBanner extends StatelessWidget {
  const ContentEnvBanner({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final repository = RemoteContent.repository;
    if (repository == null) {
      return child;
    }
    return Obx(() {
      if (!repository.isEnvOverridden) {
        return child;
      }
      return Banner(
        message: repository.env.value.name.toUpperCase(),
        location: BannerLocation.topEnd,
        color: Colors.deepOrange,
        child: child,
      );
    });
  }
}
