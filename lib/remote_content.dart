/// Nội dung từ xa cho app Flutter + GetX: chuỗi, widget (slot) và màn hình
/// qua Cloudflare R2 + Worker, render bằng Stac, manifest ký Ed25519.
///
/// Xem README.md của package để tích hợp.
library;

export 'src/content/app_version.dart';
export 'src/content/content_config.dart';
export 'src/content/content_manifest.dart';
export 'src/content/content_repository.dart';
export 'src/content/content_store.dart';
export 'src/content/env_override_store.dart';
export 'src/content/manifest_signature.dart';
export 'src/l10n/remote_l10n.dart';
export 'src/l10n/remote_template.dart';
export 'src/blocks.dart';
export 'src/remote_content_base.dart';
export 'src/ui/content_env_banner.dart';
export 'src/ui/content_env_switch.dart';
export 'src/ui/props.dart';
export 'src/ui/remote_actions.dart';
export 'src/ui/remote_api.dart';
export 'src/ui/remote_data.dart';
export 'src/ui/remote_host.dart';
export 'src/ui/remote_native.dart';
export 'src/ui/remote_screen_middleware.dart';
export 'src/ui/remote_screen_view.dart';
export 'src/ui/remote_slot.dart';
export 'src/ui/remote_ui.dart';
export 'src/ui/remote_ui_engine.dart';
export 'src/ui/remote_values.dart';
export 'src/ui/stac_engine.dart';
