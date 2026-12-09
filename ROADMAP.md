# Lộ trình

Những giới hạn hiện tại của package và hướng bổ sung. Mục đánh dấu ★ là
việc nhỏ, làm được ngay trong package; còn lại cần thiết kế thêm.

## Hiển thị

- ★ **Lề dưới (SafeArea) cho nội dung trong vùng cuộn.** `wrapRemote` của
  `RemoteSlot` không tự chừa thanh điều hướng Android (edge-to-edge); layout
  phải tự bọc `safeArea`. Thêm tuỳ chọn `safeBottom` hoặc tự áp dụng khi bọc
  `SingleChildScrollView`.
- ★ **`inkWell` của Stac trễ ~300 ms mỗi lần chạm** (luôn gán `onDoubleTap`).
  Đăng ký parser `inkWell` riêng chỉ gán callback có trong JSON.
- **Tham số trong chuỗi dịch.** `{{t.<khoá>}}` (0.2.0) chưa điền `{}`/`{tên}`;
  thêm cú pháp kiểu `{{t.greeting name=user.name}}`.
- **Màu và kiểu chữ theo theme app.** Hiện dùng mã hex; thêm token
  (`{{theme.primary}}`, kiểu chữ có tên) để layout đổi theo theme.
- **Ảnh/icon riêng.** Chỉ có Material icon và ảnh mạng; thêm thành phần SVG
  (asset của app hoặc URL) và cho phép đưa ảnh lên R2 cùng nội dung (theo
  sha256, cache lâu).
- **Sheet và dialog từ xa.** Thêm action `openSheet`/`openDialog` mở nội dung
  `screens/<id>` dạng bottom sheet hoặc dialog.

## Phân phối

- **Snapshot cho mọi môi trường.** `bundle` mặc định chỉ prod; bản build
  staging/QA cần `bundle staging` riêng.
- **Tự deploy bản sao.** `CONTENT_MIRROR_DIR` chỉ ghi file; deploy lên host
  dự phòng vẫn làm tay (có thể thêm lệnh `mirror deploy` cho Firebase/S3).
- **Nhắm đối tượng và phát dần.** Hiện chỉ lọc theo môi trường và
  `min_app`/`max_app`. Thêm điều kiện theo nền tảng, ngôn ngữ, trạng thái đăng
  nhập, % người dùng (băm theo id máy) và thời gian `from`/`until` cho chiến
  dịch.
- **Chuỗi áp dụng ngay.** Chuỗi từ xa hiện có hiệu lực từ lần mở app sau; có
  thể nạp lại bản dịch khi manifest mới về (cần app rebuild cây widget).
- **Thống kê.** Action `track` + hook `RemoteHost.onEvent` để biết layout từ
  xa được xem/bấm bao nhiêu, và báo lỗi render (đang chỉ âm thầm dùng
  fallback).

## Công cụ

- **Xem trước.** Lệnh `preview <file>` render layout ra PNG (font Roboto +
  Material Icons) để duyệt trước khi publish; sau đó có thể làm trang admin
  sửa JSON + xem trước.
- **Admin/CMS.** Hiện sửa JSON bằng tay và publish bằng CLI; cần trang quản lý
  có phân quyền, duyệt bản, lịch sử và rollback một chạm (CLI đã có
  `rollback`).
- **Kiểm thử trên CI.** Mẫu GitHub Actions chạy `build` + `verify` cho mọi PR
  sửa `content/`.

## Phạm vi thay thế màn hình

- Màn có chức năng native (form, camera, thanh toán, kết quả trả về) chỉ
  trang trí được quanh `appFallback`. Muốn thay hẳn, app phải đưa từng phần
  native thành thành phần `app*` (vd. nút chụp ảnh, ô nhập có kiểm tra) — việc
  của từng app, package chỉ cung cấp cơ chế.
- Màn mở bằng `Get.to(() => Widget())` không có route: phải bọc
  `RemoteScreenView` tại chỗ gọi; `doctor` đếm số chỗ đã bọc.
