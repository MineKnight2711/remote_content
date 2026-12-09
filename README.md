# remote_content

Đổi chuỗi, widget nhỏ (slot) và nguyên màn hình của app Flutter + GetX mà
không cần phát hành lại lên store. Nội dung nằm trên Cloudflare R2, phục vụ
qua một Worker dùng chung cho nhiều app, render bằng [Stac](https://pub.dev/packages/stac),
manifest ký Ed25519. Mọi lỗi đều quay về UI/chuỗi có sẵn trong app.

Đang dùng ở VNetrip Shop (`vnetrip_shop`). Tích hợp app mới: xem
[Tự động](#tự-động) hoặc làm tay theo các bước dưới.

## Tự động

Ba lệnh, chạy từ thư mục package (hoặc bất kỳ đâu với `--root`). Mặc định chỉ
xem trước; `--write` mới ghi. Nên chạy trên nhánh sạch để dễ xem `git diff`.

```bash
dart run remote_content doctor     --root ../my_app
dart run remote_content init       --root ../my_app --app my_app --write
dart run remote_content wrap-routes --root ../my_app --write
```

- `doctor` (chỉ đọc): kiểm GetX, Dart SDK, phụ thuộc, khởi tạo, route
  `/remote/<id>`, công tắc QA, chuỗi, `.env` (không in giá trị), content.json,
  key ký; đếm route bọc được và số lời gọi `Get.to`/`Navigator.push` trực tiếp
  (chỉ đổi được bằng `RemoteSlot`).
- `init`: thêm `remote_content` vào pubspec (nâng SDK lên ^3.12 nếu cần), tạo
  `lib/remote/remote_host.dart` (danh sách route của app để sẵn dưới dạng
  comment), gọi `initRemoteContent()` trước `runApp`, gắn `RemoteAssetLoader`
  nếu dùng easy_localization, tạo `content/<app>/` mẫu và thêm khóa `CONTENT_*`
  vào `.env`. Sau khi ghi sẽ chạy `flutter pub get` (`--no-pub` để bỏ); nếu
  không giải được phụ thuộc thì in lý do của pub.
- `wrap-routes`: bọc `page: () => X()` của mọi `GetPage` bằng
  `RemoteScreenView(id, fallback: X())` và thêm `RemoteRoutes.page()` vào danh
  sách route gốc. Id lấy từ đường dẫn đầy đủ (tính cả `children`):
  `/shop-mall/:id` → `shop-mall`, `/root/place` → `root.place`. Route khai báo
  trùng dùng chung id. Bỏ qua màn hệ thống (splash, login, auth, otp, root,
  dashboard…, `unknownRoute`; `--include id` để vẫn bọc, `--skip id` để bỏ
  thêm) và báo các `page: () { … }` cần làm tay. Chạy lại không đổi gì thêm.
  Bọc không đổi hành vi: màn chỉ đổi khi manifest có `screens.<id>`.
  Màn có chức năng native được bọc kèm `requiredTypes:
  RemoteScreenView.keepNative` (xem [Màn có chức năng
  native](#màn-có-chức-năng-native)); màn đã bọc mà chưa khoá thì được thêm
  khoá. Nhận diện theo class của màn và các class nó dùng (controller, widget
  cùng module): camera/quét mã, ô nhập, `Get.back(result:)`, controller/
  `Obx`/`FutureBuilder`, `Get.arguments`, hoặc nơi mở `await Get.toNamed(...)`.
  Báo thừa thì chỉ an toàn hơn; màn cố ý cho thay hẳn thì `--replaceable id`.

Còn làm tay: điền `allowedRoutes`/`isLoggedIn`/`globalData`/action/thành phần
trong `remote_host.dart` và `policy` trong content.json, bọc dòng số phiên bản
bằng `ContentEnvTapSwitch`, đặt `RemoteSlot` ở chỗ muốn đổi, `keygen`.

Đã chạy thử trên bản sao VNetrip và FizaHUB:

| | VNetrip | FizaHUB |
|---|---|---|
| Route bọc được / bỏ qua / làm tay | 90 / 6 / 3 | 52 / 3 / 0 |
| Trong số đã bọc: khoá giữ native / thay hẳn được | 85 / 5 | 51 / 1 |
| Chuỗi | easy_localization | không có l10n (chỉ slot/màn hình) |
| Cần sửa tay phụ thuộc | `cached_network_image` ^3 → ^4 (Stac cần) | không |
| `flutter analyze` | 0 lỗi | 0 lỗi; thêm mục info `prefer_initializing_formals` do Dart 3.12 |

## Tích hợp

### 1. Phụ thuộc

```yaml
# pubspec.yaml (Dart SDK ^3.12)
dependencies:
  remote_content:
    git:
      url: https://github.com/MineKnight2711/remote_content.git
      ref: v0.1.0
```

Repo private: máy build (Fastlane/CI) cần quyền đọc repo (SSH key hoặc
token). Khi sửa package song song với app, dùng `path: ../remote_content`
trong `pubspec_overrides.yaml` (không commit file này).

### 2. Phần riêng của app: `RemoteHost`

```dart
RemoteHost buildRemoteHost() => RemoteHost(
  allowedRoutes: {Routes.orders, Routes.profile},   // navigate + fallback_route
  allowedUrlHosts: {'example.com'},                 // openUrl (https)
  actions: {'selectTab': _selectTab},               // action riêng
  components: {'appLoginButton': _loginButton},     // thành phần native
  isLoggedIn: () => Get.find<AuthService>().isLoggedIn,
  loginRoute: Routes.login,
  // Lưu route màn từ xa để mở lại sau khi đăng nhập (tuỳ chọn).
  onLoginRequired: (route) => pendingRoute = route,
  globalData: () => {'user.name': Get.find<AuthService>().user?.name},
  showToast: (m, {title, type = RemoteToastType.info}) => AppToast.show(m),
  texts: () => RemoteTexts(unavailableTitle: ...), // nếu có l10n riêng
  translate: (key) => tr(key),                      // {{t.<khoá>}} (easy_localization)
);
```

Các hàm được gọi lúc cần nên có thể tham chiếu service đăng ký sau.

### 3. Khởi tạo (trước `runApp`, sau khi nạp `.env`)

```dart
await RemoteContent.init(
  config: ContentConfig.fromValues(
    dotenv.maybeGet,                 // hoặc (_) => null để chỉ dùng --dart-define
    appVersion: packageInfo.version,
    defaultAppId: 'my_app',
  ),
  host: buildRemoteHost(),
  // envOverrideStore: adapter nếu muốn lưu lựa chọn staging/prod chỗ khác
);
```

`.env`:

```
CONTENT_BASE_URL=https://app-content.<tài-khoản>.workers.dev/
CONTENT_ENV=prod
CONTENT_APP_ID=my_app
CONTENT_PUBLIC_KEYS=<in ra bởi: dart run remote_content keygen>
```

### 4. Gắn vào app

```dart
GetMaterialApp(
  getPages: [...AppPages.routes, RemoteRoutes.page()],   // /remote/<id>
  builder: (context, child) => ContentEnvBanner(child: child!),
)

// Widget có thể đổi từ xa
RemoteSlot(id: 'home.banner', fallback: const HomeBanner(), data: {'count': 3})

// Thay cả màn native
GetPage(name: Routes.orders,
    page: () => const RemoteScreenView(id: 'orders', fallback: OrdersView()))

// Công tắc QA: chạm 10 lần để đổi staging/prod
ContentEnvTapSwitch(child: Text('Phiên bản $version${contentEnvSuffix()}'))
```

Deep link `https://<domain>/r/<id>?...`: `RemoteDeepLink.screenId(uri)`,
`RemoteDeepLink.requiresAuth(id)`, `RemoteRoutes.open(id, parameters: ...)`.

### 5. Chuỗi

- **gen-l10n (ARB)**: `dart run remote_content gen-l10n` sinh
  `Remote<OutputClass>` cạnh file gen-l10n (đọc `l10n.yaml`), rồi thay
  `AppLocalizations.delegate` bằng:

  ```dart
  RemoteOverlayLocalizationsDelegate<AppLocalizations>(
    base: AppLocalizations.delegate,
    overlay: RemoteAppLocalizations.new,
    revision: remoteStringsRevision,   // đọc trong Obx để nạp lại khi đổi
  )
  ```

- **easy_localization / JSON**: `remoteStrings('vi')` trả `{khóa.lồng: chuỗi}`
  để trộn vào bản dịch; khai báo `"json": "assets/langs/{locale}.json"` trong
  `content.json` để CLI kiểm khóa.

### 6. Chữ trong layout theo ngôn ngữ: `{{t.<khoá>}}`

Layout dùng khoá thay cho chữ cố định, một file cho mọi ngôn ngữ:

```json
{"type": "text", "data": "{{t.setting_profile_screen.menu_profile}}"}
```

- Tra theo ngôn ngữ đang hiển thị: `RemoteHost.translate` của app (đã gồm chuỗi
  từ xa nếu app trộn vào bản dịch), rồi `strings/<locale>.json` từ xa. Không
  có thì hiện khoá. Đổi ngôn ngữ thì slot/màn vẽ lại.
- Chữ mới chỉ dùng cho layout: đặt khoá `remote.*` trong mọi
  `strings/<locale>.json` (không cần có trong chuỗi gốc của app).
- `build` cảnh báo khoá thiếu bản dịch ở ngôn ngữ nào (`"locales": ["vi",
  "en"]` trong content.json, mặc định các ngôn ngữ của `strings`).
- Dùng được định dạng: `{{t.menu.title|upper}}`. Chưa hỗ trợ tham số
  (`{}`/`{tên}`) trong chuỗi dịch.

## Màn có chức năng native

Layout JSON thay hẳn một màn native thì mất luôn chức năng của màn đó: camera,
form gửi API, trả kết quả cho nơi mở (`await Get.toNamed('/scanner')` nhận
`null`). Đã xảy ra trên prod với màn `scanner` của VNetrip Shop. Cách giữ:

1. **Khoá giữ native.** `RemoteScreenView(id: 'scanner', requiredTypes:
   RemoteScreenView.keepNative, fallback: ScannerView())` (slot:
   `requiredTypes: remoteKeepNative`). Layout từ xa chỉ được dùng khi có
   `{"type": "appFallback"}`, tức là nhúng chính màn native rồi thêm banner,
   tiêu đề, hướng dẫn quanh nó:

   ```json
   { "type": "column", "crossAxisAlignment": "stretch", "children": [
     { "type": "expanded", "child": { "type": "appFallback" } },
     { "type": "safeArea", "top": false, "child": { "type": "container",
       "padding": { "left": 16, "right": 16, "top": 12, "bottom": 12 },
       "color": "#FF0B5CAD",
       "child": { "type": "text", "data": "Mẹo: giữ mã vạch trong khung",
                  "style": { "color": "#FFFFFFFF" } } } }
   ] }
   ```

   Màn native nhúng vào giữ nguyên state (kể cả khi nội dung đổi lúc đang
   mở) và AppBar riêng; package không thêm AppBar thứ hai. `appFallback` dùng
   tối đa một lần mỗi layout. CLI đọc `requiredTypes` trong mã app và **từ
   chối build/publish** layout thiếu các type đó, nên không thể lỡ tay đưa một
   màn mất chức năng lên. `requiredTypes` cũng dùng được cho thành phần riêng
   (`{'appScannerCamera'}`) khi muốn cho layout tự sắp xếp các phần native.

2. **Trả kết quả.** Action `back`: `{"actionType": "back", "result": "A1"}`
   hoặc lấy từ ô nhập `{"actionType": "back", "resultFromForm": "code",
   "validate": true}`. Nơi mở nhận đúng giá trị đó (`await Get.toNamed(...)`,
   hoặc `RemoteRoutes.open<String>('pick')` cho màn `/remote/<id>`). Kiểu phải
   khớp thứ nơi mở chờ (thường là chuỗi).

3. **Form không gọi mạng từ JSON.** Dùng `form` + `textFormField` (có `id`,
   `validatorRules`) của Stac; `validateForm` được phép, còn `networkRequest`
   vẫn bị chặn. Nút gửi gọi một action riêng của app, app đọc giá trị bằng
   `RemoteForm.values(context)` rồi tự kiểm và gọi API native:

   ```dart
   actions: {
     'registerSubmit': (context, args) async {
       final values = RemoteForm.values(context); // {'name': ..., 'email': ...}
       await Get.find<AuthService>().register(values);
     },
   },
   ```

   ```json
   { "type": "filledButton", "child": { "type": "text", "data": "Gửi" },
     "onPressed": { "actionType": "registerSubmit", "validate": true } }
   ```

   `"validate": true` (dùng được với mọi action) chạy validator của form
   trước; form lỗi thì action không chạy.

## Tính năng mới gọi API (không ra bản app)

Layout từ xa đọc và ghi dữ liệu qua API của chính app bằng các khối có sẵn.
App tự gọi bằng client của mình (`RemoteHost.api`), nên token, base URL và
xử lý lỗi nằm trong mã app; JSON chỉ nêu tên endpoint và tham số.

```dart
RemoteHost(
  api: RemoteApi(
    call: (request) => myApi.call(request.endpoint, request.params), // trả phần data
    reads: {'orders', 'customers'},          // appData dùng được sẵn
    writes: {},                              // apiSubmit dùng được sẵn
    denied: {'login', 'changePassword'},     // không bao giờ cho gọi
    reservedParams: {'token'},               // JSON không ghi đè được
    trustSignedContent: true,                // nhận thêm policy.api của manifest đã ký
  ),
)
```

```json
{ "type": "appData", "endpoint": "orders", "params": {"shop": "{{param.shop}}"},
  "as": "res", "refresh": true,
  "error": { "type": "text", "data": "{{error.message}}" },
  "child": { "type": "appRepeat", "items": "{{res.orders}}", "as": "order",
    "layout": "list", "padding": 16, "spacing": 8,
    "empty": { "type": "text", "data": "Chưa có đơn" },
    "template": { "type": "listTile",
      "title": { "type": "text", "data": "{{order.name}}" },
      "trailing": { "type": "text", "data": "{{order.total|money}}" } } } }
```

| Khối | Việc |
|---|---|
| `appData` | gọi endpoint đọc, render `child` với `{{data.*}}` (đổi tên bằng `as`); `loading`, `error` (`{{error.message}}`), `"refresh": true` kéo để tải lại |
| `appRepeat` | lặp `template` theo `items` (`{{item.*}}`, `{{index}}`); `layout` `column`/`list`/`wrap`, `spacing`, `padding`, `limit`, `empty` |
| `appIf` | `child` khi `value` có giá trị (hoặc bằng `equals`), ngược lại `else`; `"not": true` đảo |
| action `apiSubmit` | gửi `params` (+ ô nhập form nếu `"form": true`), `"validate": true`, `"reload": true` hoặc `["orders"]` tải lại `appData`, rồi `onSuccess` (`{{response.*}}`) hoặc `onError` (mặc định hiện thông báo); có vòng chờ, bấm lại không gửi thêm |

- Biến: `{{a.b.0.c}}`, `{{list.length}}`; định dạng `{{x|money}}`
  (`1.250.000đ`), `number`, `date`, `datetime` (ISO hoặc Unix), `upper`,
  `lower`, `trim`, `json`; app thêm bằng `RemoteHost.formatters` (khai trong
  `policy.formatters`).
- Endpoint gọi được = `reads`/`writes` trong mã ∪ `policy.api` của manifest
  (chỉ khi `trustSignedContent` và app bắt buộc chữ ký) − `denied`. Endpoint
  mới của backend dùng được ngay bằng cách khai `policy.api` rồi publish.
- Giá trị từ API chỉ chèn vào chuỗi, không tạo được action hay biến mới
  (`{{` trong dữ liệu bị tách). Logic phức tạp (tính toán, nhiều bước, quyền
  thiết bị) vẫn cần thành phần native và bản app mới.

## Nội dung: `content/<app>/content.json`

```json
{
  "arb": "lib/l10n/app_vi.arb",
  "policy": {
    "actions": ["selectTab"],
    "routes": ["/orders", "/profile"],
    "components": ["appLoginButton"],
    "api": { "read": ["orders"], "write": [] }
  },
  "strings": { "vi": { "file": "strings/vi.json", "min_app": "1.2.0" } },
  "slots":   { "home.banner": { "file": "slots/home.banner.json", "envs": ["staging"] } },
  "screens": { "promo": { "file": "screens/promo.json", "auth": false, "fallback_route": "/orders" } },
  "kill": []
}
```

`policy` phải khớp `RemoteHost` của app; CLI từ chối JSON dùng route, action
hay thành phần `app…` không có trong đó (`appFallback`, `appData`,
`appRepeat`, `appIf` có sẵn, không cần khai), endpoint không có trong
`policy.api`, định dạng lạ, và layout thiếu `requiredTypes` mà mã app khai
báo; biến `{{data.*}}`/`{{item.*}}` dùng ngoài khối gán chúng thì cảnh báo.
`policy.api` được ghi vào manifest (đã ký). Mục `envs` giới hạn môi trường; khóa
kill: `strings/vi`, `slots/<id>`, `screens/<id>`, `slots/*`, `*`, hoặc
`{"id": "...", "app_lt": "1.3.0"}`.

## CLI

Chạy ở gốc app: `dart run remote_content <lệnh>` (`help` để xem đủ).

| Lệnh | Việc |
|---|---|
| `doctor` / `init` / `wrap-routes [--replaceable id,..]` | tích hợp app mới, khoá màn có chức năng (xem [Tự động](#tự-động)) |
| `build <env>` | đóng gói, kiểm, ký vào `build/content/<app>/<env>` |
| `publish <env> [--dry-run]` | đóng gói rồi đẩy lên R2 (file trước, manifest sau) |
| `promote` | manifest staging → prod (bỏ mục chỉ bật ở staging) |
| `rollback <env> <version>` | dùng lại manifest cũ |
| `kill <env> <id> [app_lt]` | tắt khẩn cấp |
| `status <env>` | manifest đang chạy |
| `keygen` / `verify <file>` | tạo key ký / kiểm chữ ký với `.env` |
| `gen-l10n [--check]` | sinh lớp ghi đè cho gen-l10n |
| `bundle [env]` | chép bản đang chạy (mặc định prod) vào `assets/remote_content/` để đóng kèm bản build |
| `export [env] --out DIR` | dựng bản sao tĩnh `v1/<app>/...` của bản đang chạy |

Version manifest mới luôn lớn hơn bản đang chạy. Biến môi trường: `WRANGLER`
(mặc định `npx wrangler`), `CONTENT_R2_BUCKET` (`app-content`),
`CONTENT_SIGNING_KEY_FILE` (mặc định `~/.config/app-content/<app>.ed25519.key`),
`CONTENT_REQUIRE_SIGNING=1`, `CONTENT_YES=1`, `CONTENT_MIRROR_DIR` (thư mục
bản sao tĩnh mà `publish` ghi thêm vào).

## Khi server nội dung lỗi

Chỉ manifest tải được (HTTP 200), đúng chữ ký và mới hơn mới thay được nội
dung. Server sập, mất mạng, 404, 5xx, hết thời gian chờ đều giữ nguyên bản
đang có trên máy (cache không hết hạn). Hai lớp nữa cho máy chưa có cache và
cho lúc cần sửa khi server chính hỏng:

1. **Snapshot đóng kèm.** Trước mỗi lần build phát hành:

   ```bash
   dart run remote_content bundle prod
   ```

   rồi khai báo một lần trong `pubspec.yaml`:

   ```yaml
   flutter:
     assets:
       - assets/remote_content/
   ```

   Máy cài mới (hoặc xoá dữ liệu) nạp snapshot ngay lúc mở app, không cần
   mạng. Snapshot cũng được kiểm chữ ký; máy đã có bản mới hơn thì bỏ qua.
   Nên commit `assets/remote_content/` để bản build nào cũng có.

2. **Bản sao dự phòng.** Host thêm một bản tĩnh ở nơi khác (Firebase Hosting,
   GitHub Pages, S3, server riêng):

   ```bash
   dart run remote_content export --out build/mirror   # prod + staging
   ```

   deploy thư mục đó, rồi khai báo trong `.env`:

   ```
   CONTENT_BASE_URL=https://content.example.com,https://mirror.example.net
   ```

   Đặt `CONTENT_MIRROR_DIR=build/mirror` thì mỗi lần `publish`/`kill`/
   `rollback` ghi luôn vào đó, chỉ cần deploy lại. Bản sao phải là https và
   giữ nguyên bytes manifest (chữ ký). Kill cũng phải tới được bản sao: khi
   server chính hỏng, app chỉ thấy luật kill nếu nó có ở bản sao.

Lưu ý: để trống `CONTENT_BASE_URL` là tắt hẳn nội dung từ xa, kể cả
snapshot; app chạy bằng UI có sẵn. Muốn bỏ server mà vẫn giữ giao diện đã làm
thì chuyển giao diện đó vào code native.

## An toàn

- Chỉ render JSON trong bộ nhớ, không tải UI qua URL. Widget/action Stac có
  gọi mạng (`networkWidget`, `dynamicView`, `networkRequest`, `showDialog`…)
  bị thay bằng bản rỗng.
- Action chỉ gồm danh sách trắng: `navigate` (route cho phép hoặc
  `/remote/<id>`), `back`, `openRemote`, `openUrl` (https, host cho phép),
  `call`, `toast`, `copy`, `apiSubmit` (endpoint cho phép), `none`,
  `multiAction`, `delay`, `validateForm` và action riêng của app.
- File nội dung kiểm sha256, giới hạn 512 KB; manifest kiểm chữ ký khi có
  `CONTENT_PUBLIC_KEYS`; render lỗi thì tắt mục đó tới hết phiên.

## Worker

`worker/` là Cloudflare Worker dùng chung cho mọi app: đọc R2 bucket
`app-content` (`apps/<app>/manifests/<env>/current.json`,
`apps/<app>/objects/<sha256>.json`) và trả về qua
`/v1/<app>/<env>/manifest.json`, `/v1/<app>/o/<sha256>.json`.

```bash
cd worker
npx wrangler r2 bucket create app-content   # lần đầu
npx wrangler deploy
```

## Phát triển

```bash
flutter test && flutter analyze
```

Ghi chú: `inkWell` của Stac luôn gắn `onDoubleTap`, nên `onTap` chạy sau
khoảng 300 ms (chờ double-tap).
