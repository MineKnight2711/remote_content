# Changelog

## 0.2.1

- CLI đọc được file JSON có BOM UTF-8 (chuỗi gốc, nội dung).

## 0.2.0

- Biến `{{t.<khoá>}}` trong layout: chữ theo ngôn ngữ đang hiển thị, qua
  `RemoteHost.translate` rồi chuỗi từ xa; vẽ lại khi đổi ngôn ngữ.
- Khoá `remote.*` trong `strings/<locale>.json` cho chữ chỉ dùng ở layout từ
  xa (không cần có trong chuỗi gốc).
- `build` cảnh báo `{{t.*}}` thiếu bản dịch theo `locales`; cấm `"as": "t"`.

## 0.1.0

Bản đầu, dùng trong VNetrip Shop và VNetrip 4.0.

- Chuỗi từ xa (easy_localization, gen-l10n, GetX), slot `RemoteSlot`, màn
  hình `RemoteScreenView` và route `/remote/<id>`, render bằng Stac 1.6.
- Manifest ký Ed25519, kill switch, môi trường staging/prod, công tắc QA và
  dải STAGING, lọc theo `min_app`/`max_app`.
- Khối dữ liệu `appData`, `appRepeat`, `appIf`, action `apiSubmit`; gọi API
  qua `RemoteApi` với danh sách cho phép trong app hoặc `policy.api` của
  manifest đã ký.
- Action có sẵn: `navigate`, `back`, `openRemote`, `openUrl`, `call`, `toast`,
  `copy`; action và thành phần riêng của app qua `RemoteHost`.
- Link `/r/<id>` (`RemoteDeepLink`), `onLoginRequired` để mở lại màn sau khi
  đăng nhập.
- CLI: `build`, `publish`, `promote`, `rollback`, `kill`, `keygen`, `verify`,
  `gen-l10n`, `doctor`, `init`, `wrap-routes`.
- Worker Cloudflare (`worker/`) phục vụ manifest và object từ R2.
