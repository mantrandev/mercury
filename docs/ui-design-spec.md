# Mercury: thiết kế UI/UX

Bản sắc Mint + Rail: mỗi dòng flow tự trả lời "vì sao", Pipeline Inspector kể lại đường đi. Nền tảng macOS 14+, SwiftUI. Bản gốc: `~/.agent/artifacts/proxy-woman-ui-design.html`. Các mục từ "Premium pass" trở xuống thay cho chỗ tương ứng ở trên.

## Kết luận

- **Bản sắc: "Mint + Rail".** Accent là màu xanh Mint của Mercury `#0E6B47` (chữ trên nền tối: `#6EE0A8`). Motif là một đường ray dọc nối các bước handler. Ray xuất hiện ở Pipeline Inspector, ở cột "Đường đi" của bảng, và ở màn hướng dẫn lần đầu. Proxyman không dùng hai thứ này.
- **Mỗi dòng flow tự trả lời "vì sao".** Bảng có thêm cột "Đường đi" rộng 40pt, gồm 2 icon: TLS (giải mã, tunnel, lỗi) và Rule (sửa, chặn, dừng). Dòng CONNECT chưa giải mã ghi lý do ngay ở cột Path.
- **Pipeline Inspector là cột phải, mở mặc định từ 1180pt trở lên.** Bước quyết định có node hình thoi. Bước hành động có node hình tròn. Nhánh không đi hiện mờ, rail nét đứt. Inspector tách phần **Kết nối** (dùng chung cho nhiều flow) và phần **Flow**.
- **Một nguồn lọc.** Sidebar, chip và ô tìm đều ghi token vào một ô `.searchable` trên toolbar. Không có ô lọc thứ hai.
- **Bảng dày nhưng dễ quét.** Mặc định dòng cao 22pt, 9 cột, có zebra, không kẻ đường dọc. Badge method/status có độ rộng cố định để cột thẳng hàng.
- **Màu không bao giờ đứng một mình.** Mọi trạng thái có chữ hoặc SF Symbol. Tất cả cặp chữ/nền chính đạt AA theo tính toán (4,6–17:1). Đây là ước tính từ mã hex.

## Nguyên tắc thiết kế

- **Hệ thống lo khung, Mercury lo dữ liệu.** Dùng toolbar, sidebar, inspector, menu chuẩn của macOS. Bản sắc chỉ nằm ở màu accent, badge, rail và cách kể pipeline.
- **"Cái gì" ở bảng, "vì sao" ở inspector, "chứa gì" ở pane dưới.** Ba vùng, ba câu hỏi.
- **Nghĩa đi kèm hình và chữ.** Màu chỉ tăng tốc độ quét.
- **Đứng yên khi traffic lớn.** Không tự nhảy dòng, không tự cuộn nếu người dùng chưa bật. Flow mới chỉ báo bằng một pill.
- **Mọi lời giải thích đều có một nút sửa.** "Chưa giải mã vì ngoài SSL list" luôn đi kèm "Bật giải mã cho domain này".
- **Mật độ có nhịp.** Cột số căn phải, dùng chữ số monospaced. Chữ quan trọng (host, status) đậm hơn. Chữ phụ (query, port) nhạt hơn.
 Đây là spec dạng chữ và wireframe ASCII, chưa có mockup thật. Mọi kích thước và độ tương phản cần kiểm lại trên màn hình.

## 1. Ngôn ngữ thị giác

### 1.1 Token màu ngữ nghĩa

Token nằm trong asset catalog. Mỗi token có 4 biến thể: Light, Dark, Light tương phản cao, Dark tương phản cao. Bảng dưới chỉ ghi Light và Dark.

| Token | Vai trò | Light | Dark | Ghi chú |
| --- | --- | --- | --- | --- |
| `bg.window` | Nền cửa sổ, thanh chip, status bar | `#F4F6F8` | `#14181D` |  |
| `bg.sidebar` | Sidebar | material `.sidebar` | material `.sidebar` | Khi bật Reduce Transparency: `#E9EDF1` / `#1C232D` |
| `bg.surface` | Bảng flow, pane, inspector | `#FFFFFF` | `#191E25` |  |
| `bg.surfaceAlt` | Dòng zebra | `#F8FAFB` | `#1D232B` |  |
| `bg.selection` | Dòng chọn, cửa sổ đang focus | `#0E6B47` | `#0E6B47` | Cùng một giá trị cho cả hai chế độ |
| `bg.selectionInactive` | Dòng chọn, cửa sổ không focus | `#D9DFE6` | `#2F3843` |  |
| `border.subtle` | Đường chia vùng, viền chip chưa chọn | `#E1E6EB` | `#28313D` | Chỉ để trang trí |
| `border.strong` | Viền khi bật Increase Contrast, viền badge CONNECT | `#B4BDC8` | `#445060` |  |
| `text.primary` | Chữ chính | `#171C22` | `#E9EDF2` |  |
| `text.secondary` | Header cột, nhãn, số đếm | `#55606D` | `#9DA8B5` |  |
| `text.tertiary` | Query, port, placeholder, bước bị bỏ qua | `#626D7A` | `#8792A0` | Không dùng trên `bg.sidebar` |
| `text.onAccent` | Chữ trên nền accent | `#FFFFFF` | `#FFFFFF` |  |
| `accent.text` | Link, icon "đã giải mã", node đang chọn | `#0E6B47` | `#6EE0A8` |  |
| `accent.fill` | Nút chính, chip đã chọn | `#0E6B47` | `#0E6B47` | Dark không dùng `#6EE0A8` làm nền, vì chữ trắng không đủ tương phản |
| `accent.tint` | Nền badge "Mở", nền bước đang chọn | `#E2EDE9` | `#28413D` |  |
| `success` / `success.tint` | Proxy đang chạy, 2xx | `#15703D` / `#E3EEE8` | `#45C982` / `#213D36` |  |
| `warning` / `warning.tint` | 4xx, bị rule sửa, breakpoint, cảnh báo | `#9A5B00` / `#F3EBE0` | `#F0A83E` / `#40372A` |  |
| `error` / `error.tint` | 5xx, lỗi TLS, chặn, proxy lỗi | `#C8243A` / `#F8E5E7` | `#FF6B78` / `#422C34` |  |
| `info` / `info.tint` | Banner thông tin, GET | `#1F64C2` / `#E4ECF8` | `#5EA8FF` / `#25374C` |  |

Quy tắc cho tint: nền badge và banner là màu chữ phủ 12% (Light) hoặc 18% (Dark) lên `bg.surface`. Giá trị hex ở trên là kết quả đã trộn.

Accent và cài đặt hệ thống: nếu người dùng chọn accent "Nhiều màu" trong System Settings, app dùng Mint. Nếu họ chọn một màu khác, dòng chọn dùng `selectedContentBackgroundColor`, nút chính và `accent.fill` dùng `controlAccentColor`. `accent.text` và `accent.tint` luôn là Mint.

### 1.2 Màu method

Badge method luôn hiện chữ của method. Màu chỉ giúp quét nhanh.

| Method | Chữ (Light / Dark) | Nền badge (Light / Dark) | Kiểu |
| --- | --- | --- | --- |
| GET | `#1F64C2` / `#5EA8FF` | `#E4ECF8` / `#29364A` | Nền tint |
| POST | `#15703D` / `#45C982` | `#E3EEE8` / `#243C33` | Nền tint |
| PUT | `#A8520A` / `#FF9F4A` | `#F5EAE2` / `#463429` | Nền tint |
| PATCH | `#096C6C` / `#3FCFCB` | `#E1EDED` / `#233D40` | Nền tint |
| DELETE | `#C8243A` / `#FF6B78` | `#F8E5E7` / `#462B31` | Nền tint |
| HEAD, OPTIONS, khác | `#5C5C68` / `#A4A4B0` | `#EBEBED` / `#35353C` | Nền tint |
| CONNECT | `#5C5C68` / `#A4A4B0` | trong suốt | **Viền 1pt `border.strong`, không nền.** CONNECT là đường hầm, không phải request thật, nên trông "rỗng". |

### 1.3 Màu nhóm status

| Nhóm | Chữ trong badge | Icon (SF Symbol) | Màu chữ (Light / Dark) | Nền |
| --- | --- | --- | --- | --- |
| 1xx | `101` | `arrow.left.arrow.right` | `#5C5C68` / `#A4A4B0` | `#EBEBED` / `#35353C` |
| 2xx | `200` | không có | `#15703D` / `#45C982` | `success.tint` |
| 3xx | `304` | `arrow.turn.up.right` | `#0B6F8C` / `#4DC4E8` | `#E2EEF1` / `#263B46` |
| 4xx | `404` | `exclamationmark.triangle.fill` | `warning` | `warning.tint` |
| 5xx | `503` | `xmark.octagon.fill` | `error` | `error.tint` |
| Đang chờ response | `Chờ` | `ProgressView` mini (Reduce Motion: `ellipsis`) | `text.secondary` | không nền |
| Tunnel đang mở | `Mở` | `circle.fill` 6pt, nhịp 1,6 s (Reduce Motion: tĩnh) | `accent.text` | `accent.tint` |
| Tunnel đã đóng | `Tunnel` | `lock.fill` | `#5C5C68` / `#A4A4B0` | `#EBEBED` / `#35353C` |
| Lỗi, không có response | `TLS`, `DNS`, `Timeout`, `Reset`, `Refused` | `bolt.slash.fill` | `error` | `error.tint` |
| Bị rule chặn | `Chặn` | `nosign` | `error` | `error.tint` |
| Đang dừng ở breakpoint | `Dừng` | `pause.circle.fill` | `warning` | `warning.tint` |

2xx không có icon. Đây là trạng thái phổ biến nhất. Bỏ icon giúp các dòng bất thường nổi lên.

### 1.4 Typography

UI dùng SF Pro (font hệ thống). Dữ liệu dùng SF Mono. Số trong bảng dùng SF Pro với `.monospacedDigit()`, vì hẹp hơn SF Mono mà vẫn thẳng cột.

| Vai trò | Font | Cỡ (pt) | Độ đậm | Dòng (pt) | Dùng ở |
| --- | --- | --- | --- | --- | --- |
| Tiêu đề trạng thái rỗng | SF Pro | 15 | Semibold | 20 | `ContentUnavailableView`, onboarding |
| UI chuẩn | SF Pro | 13 | Regular | 16 | Menu, nút, popover, ô tìm |
| Header section sidebar | SF Pro | 11 | Semibold | 14 | "PHIÊN", "ỨNG DỤNG". Kiểu mặc định của sidebar macOS |
| Mục sidebar | SF Pro | 13 | Regular | 16 | Theo cài đặt cỡ icon sidebar của hệ thống |
| Header cột bảng | SF Pro | 11 | Medium | 14 | `text.secondary` |
| Ô bảng: Host | SF Pro | 12 | Medium | 15 |  |
| Ô bảng: Path | SF Mono | 12 | Regular | 15 | Query dùng `text.tertiary` |
| Ô bảng: số (#, Time, Size) | SF Pro, monospacedDigit | 12 | Regular | 15 | Căn phải |
| Badge method/status | SF Mono | 10 | Semibold | 12 | Chữ in hoa cho method |
| URL bar | SF Mono | 13 | Regular | 16 | Badge to: SF Mono 11 Semibold |
| Header key | SF Mono | 12 | Medium | 16 | `text.secondary` |
| Header value | SF Mono | 12 | Regular | 16 | Xuống dòng, tối đa 3 dòng rồi "Hiện thêm" |
| Body (text, JSON) | SF Mono | 12 | Regular | 17 |  |
| Inspector: tên bước | SF Pro | 12 | Semibold | 15 |  |
| Inspector: tên handler | SF Mono | 10 | Regular | 13 | `text.tertiary` |
| Inspector: lý do | SF Pro | 11 | Regular | 15 | `text.secondary`, tối đa 2 dòng |
| Inspector: câu tóm tắt | SF Pro | 13 | Regular | 18 |  |
| Capsule | SF Pro 12 Medium; địa chỉ SF Mono 11 |  |  | 16 |  |
| Status bar | SF Pro, monospacedDigit | 11 | Regular | 14 |  |

### 1.5 Spacing, bo góc, viền, mật độ bảng

**Spacing** theo thang 4pt:

| Token | pt | Dùng ở |
| --- | --- | --- |
| `space.1` | 4 | Khoảng giữa icon và chữ trong badge, chip |
| `space.2` | 8 | Padding ngang của ô bảng, khoảng giữa các chip |
| `space.3` | 12 | Padding ngang của thanh chip, URL bar, status bar |
| `space.4` | 16 | Padding của pane, inspector |
| `space.6` | 24 | Khoảng giữa các khối trong trạng thái rỗng |
| `space.8` | 32 | Lề của thẻ onboarding |

**Bo góc:**

| Token | pt | Dùng ở |
| --- | --- | --- |
| `radius.badge` | 4 | Badge method/status, chip quyết định trong inspector |
| `radius.control` | 6 | Chip lọc, nút nhỏ, khối code |
| `radius.card` | 10 | Banner, thẻ onboarding, popover tùy biến |
| `radius.palette` | 14 | Command palette |
| `radius.full` | cao / 2 | Capsule trạng thái, pill số đếm, pill "flow mới" |

**Viền:** 1pt cho đường chia vùng (dùng `Divider()` của hệ thống). 1pt cho viền chip chưa chọn và badge CONNECT. Rail trong inspector dày 2pt. Thanh đánh dấu bên trái (dòng ghim, header bị sửa) dày 2pt.

**Mật độ bảng:**

| Mật độ | Cao dòng | Cỡ chữ ô | Dùng khi |
| --- | --- | --- | --- |
| Gọn | 20pt | 11 | Màn nhỏ, nhiều flow |
| **Mặc định** | **22pt** | **12** |  |
| Thoáng | 26pt | 13 | Trình chiếu, người mới |

Bảng có zebra (`bg.surfaceAlt`). Không kẻ đường dọc. Không kẻ đường ngang giữa các dòng. Header cao 24pt. Padding ngang mỗi ô 8pt. Icon trong ô 12pt.

### 1.6 Độ tương phản (WCAG AA)

**Đây là ước tính.** Tôi tính theo công thức độ chói tương đối của WCAG 2.x từ mã hex. Chưa tính vibrancy, khử răng cưa, hay độ mỏng của chữ 10–11pt. Ngưỡng AA cho chữ thường là 4,5:1.

| Cặp | Light | Dark | AA |
| --- | --- | --- | --- |
| `text.primary` / `bg.surface` | 17,0 | 14,3 | Đạt |
| `text.secondary` / `bg.surface` | 6,6 | 6,8 | Đạt |
| `text.secondary` / `bg.window` | 6,1 | 7,2 | Đạt |
| `text.tertiary` / `bg.surface` | 5,3 | 4,9 | Đạt |
| `text.tertiary` / `bg.window` | 4,8 | 5,2 | Đạt |
| `text.tertiary` / `bg.surfaceAlt` (zebra) | 5,0 | 4,7 | Đạt, sát ngưỡng |
| `accent.text` / `bg.surface` | 6,7 | 6,7 | Đạt |
| `text.onAccent` / `bg.selection` | 6,7 | 6,7 | Đạt |
| `text.primary` / `bg.selectionInactive` | 12,4 | 10,5 | Đạt |
| `text.secondary` / `bg.selectionInactive` | 4,8 | 5,0 | Đạt |
| `success` / `bg.surface` | 6,1 | 7,9 | Đạt |
| `warning` / `bg.surface` | 5,4 | 8,3 | Đạt |
| `error` / `bg.surface` | 5,6 | 6,1 | Đạt |
| `info` / `bg.surface` | 5,7 | 6,8 | Đạt |
| Badge method (chữ / nền tint), thấp nhất | 4,6 (PUT, DELETE) | 4,6 (DELETE) | Đạt, sát ngưỡng |
| Badge status (chữ / nền tint), thấp nhất | 4,6 (4xx, 5xx) | 4,6 (5xx) | Đạt, sát ngưỡng |
| Badge "Mở" | 5,5 | 4,9 | Đạt |
| Badge trên dòng đang chọn (chữ trắng / trắng 16% trên Mint) | 4,7 | 4,7 | Đạt, sát ngưỡng |
| `text.tertiary` / `bg.sidebar` (fallback) | 4,5 | 4,6 | Sát ngưỡng. **Không dùng tertiary ở sidebar.** |
| `border.strong` / `bg.surface` (thành phần không phải chữ, cần 3:1) | 2,0 | 1,9 | **Không đạt.** Vì vậy viền không bao giờ là tín hiệu duy nhất. |

Trên dòng đang chọn, badge đổi sang kiểu "đảo": chữ trắng, nền trắng 16%, viền trắng 1pt. Nếu không đổi, chữ màu trên nền Mint không đọc được.

## 2. Bố cục màn hình chính

### 2.1 Kích thước vùng (cửa sổ 1440×900)

| Vùng | Mặc định | Min / Max | Ghi chú |
| --- | --- | --- | --- |
| Toolbar (gộp với thanh tiêu đề) | cao 52 |  | Kiểu `.unified` |
| Sidebar | rộng 220 | 180 / 300 | Vibrancy. Chạy hết chiều cao cửa sổ |
| Cột nội dung | rộng 920 | min 640 | Phần còn lại |
| Thanh chip | cao 32 |  |  |
| Bảng flow (gồm header) | 55% chiều cao còn lại, khoảng 420 | min 160 | Khoảng 18 dòng ở 22pt |
| Thanh chia bảng/chi tiết | 1 (vùng bấm 6) |  | Bấm đúp để ẩn/hiện pane dưới |
| URL bar | cao 36 |  |  |
| Thanh tab Request/Response | cao 28 |  |  |
| Pane Request / Response | chia 50/50 | min 240 mỗi bên | Dưới 960pt chuyển thành một pane có segmented Request/Response |
| Inspector Pipeline | rộng 300 | 260 / 420 | Mở mặc định khi cửa sổ ≥ 1180pt |
| Status bar | cao 24 |  | Chỉ nằm dưới cột nội dung |
| Cửa sổ |  | min 900×600 |  |

Khi đóng inspector, cột Path nhận thêm 300pt.

### 2.2 Wireframe

Tỉ lệ: 1 ký tự ngang ≈ 12pt, 1 dòng ≈ 20pt. Ký hiệu cột "ĐI" (Đường đi): `U` = đã giải mã, `L` = tunnel, `X` = lỗi TLS, `~` = bị rule sửa. Dòng 2340 đang được chọn.

```
+--------------------------------------------------------------------------------------------------------------------------+
| o o o [=]  [Ghi||] [Xoá] [Soạn]   ( (o) Đang ghi | 127.0.0.1:9090 | HTTPS 12 domain v )  [2 rule] [!1] [Q Lọc____] [>|]  |  52pt toolbar
+------------------+-----------------------------------------------------------------------------+-------------------------+
| PHIÊN            | [Tất cả|HTTP|HTTPS|WS] [JSON][Form] [2xx][3xx][4xx][5xx][Lỗi] [~Bị sửa] v   | PIPELINE  Endpoint      |  32pt chip bar
| > Tất cả    2.341|-----------------------------------------------------------------------------|-------------------------|
|   Đã ghim       4|    # ĐI Method  Status Host           Path              Client  Time Size   | Giải mã HTTPS, 1 rule   |  24pt header
|   Đã lưu       12|-----------------------------------------------------------------------------| đổi host, server trả    |
|                  | 2338 U  GET     200    api.acme.dev   /v1/users?page=2  Safari 182ms 12KB   | 201 sau 240 ms.         |  22pt / dòng
| CẦN CHÚ Ý        | 2339 L  CONNECT Tunnel maps.apple.com [ngoài SSL list]  Maps      mở 88KB   |-------------------------|
|   ! Lỗi        17| 2340 U~ POST    201    api.acme.dev   /v1/orders        curl   240ms  1KB   | o Nhận kết nối    0,1ms |
|   L Tunnel    203| 2341 X  CONNECT TLS x  pay.bank.com   [client từ chối CA] App     31ms    - | | :52144 từ curl        |
|   ~ Bị sửa     38| 2342 U  GET     304    cdn.acme.dev   /img/logo.png     Safari  12ms   0B   | o Giao thức?   CONNECT  |
|                  | 2343 U  DELETE  404 !  api.acme.dev   /v1/cart/9        curl    88ms 120B   | o Đọc SNI               |
| ỨNG DỤNG         | 2344 U  GET     503 x  api.acme.dev   /v1/health        Slack   1.2s  64B   | | api.acme.dev          |
|  [ic]Safari 1.204| ...                      (khoảng 18 dòng ở 22pt)                            | o SSL proxying?     Có  |
|  [ic]Slack    611|                                                                             | | khớp *.acme.dev       |
|  [ic]curl      92|                                                                             | o TLS leaf giả    4ms   |
|  [ic]Xcode     44|                                                                             | : (Tunnel thô: bỏ qua)  |
|                  |                                                                             | o Interceptor   1/3 ~   |
| DOMAIN           |                                                                             | |  BlockList  không     |
|  acme.dev     880|                                                                             | |  MapRemote  ĐÃ ĐỔI    |
|  apple.com    412|                                                                             | |  Breakpoint không     |
|  ...             |                                                                             | o Gửi tới server        |
|                  |                                                                             | | DNS 3 TCP 12 TLS 40   |
|                  |=============================================================================| | Chờ 120  Tải 61       |  kéo chia (vùng bấm 6pt)
|                  | [POST] [201 Created]  https://api.acme.dev/v1/orders  [~MapRemote] [Vì sao?]| o Ghi Flow #2340        |  36pt URL bar
|                  |--------------------------------------+--------------------------------------|-------------------------|
|                  | REQUEST Headers Query Body Cookie Raw| RESPONSE Headers Body Cookie Raw     | Tổng 240 ms  [log]      |  28pt tab
|                  |--------------------------------------+--------------------------------------|                         |
|                  | ~ Host          staging.acme.dev     | Content-Type    application/json     |                         |
|                  |   Content-Type  application/json     | Content-Length  842                  |                         |
|                  |   Authorization Bearer eyJh.. [JWT]  | Set-Cookie      sid=..; HttpOnly     |                         |
|                  |   User-Agent    curl/8.7.1           | Date            Sat, 01 Nov 2026     |                         |
|                  |                                      |                                      |                         |
|                  |                                      |                                      |                         |
|                  |                                      |                                      |                         |
|                  |                                      |                                      |                         |
|                  |                                      |                                      |                         |
|                  |                                      |                                      |                         |
|                  |-----------------------------------------------------------------------------|                         |
|                  | Lọc: 2 [x]  1 / 2.341 flow  [ ] Tự chọn    412 MB  ^45 KB/s  v1,6 MB/s      |                         |  24pt status bar
+------------------+-----------------------------------------------------------------------------+-------------------------+
 <- 220pt ->        <----------------------- 920pt (min 640) ----------------------->             <--- 300pt --->
```

### 2.3 Nội dung từng vùng

**Toolbar**, trái sang phải:

- Nút ẩn sidebar (hệ thống).
- `Ghi/Tạm dừng` (`record.circle` / `pause.fill`, F40). `Xoá phiên` (`trash`). `Soạn` (`square.and.pencil`, F32).
- Giữa (`.principal`): capsule trạng thái proxy (F49).
- Phải: chip `N rule` (F27–F31), nút cảnh báo (F58), ô lọc `.searchable` có token (F17), nút ẩn inspector (`sidebar.right`).

**Sidebar**, 4 section:

- `PHIÊN`: Tất cả, Đã ghim (F24), Đã lưu (F67).
- `CẦN CHÚ Ý`: Lỗi, Tunnel (chưa giải mã), Bị rule sửa, Đang dừng (chỉ hiện khi > 0). Section này là của riêng Mercury. Nó đưa các flow "cần hỏi vì sao" lên đầu.
- `ỨNG DỤNG` (F10, F66): icon app, tên, số đếm.
- `DOMAIN` (F19): nhóm theo domain gốc, mở ra thấy host con.

Chọn một mục sidebar sẽ thêm token phạm vi (vd `app:Safari`) vào đầu ô lọc. Người dùng luôn thấy phạm vi đang áp dụng.

**Thanh chip:** 4 nhóm, cách nhau bằng `Divider` dọc. Trong một nhóm là OR, giữa các nhóm là AND.

- Giao thức: segmented `Tất cả | HTTP | HTTPS | WS`.
- Loại nội dung: JSON, Form, Ảnh, Khác.
- Status: 2xx, 3xx, 4xx, 5xx, Lỗi.
- Pipeline: Bị sửa, Tunnel, Đã giải mã.
- Thiếu chỗ thì nhóm sau gộp vào menu `Thêm bộ lọc ▾`. Không cuộn ngang.

**URL bar:** badge method và status cỡ to, URL tô màu theo phần (scheme `text.tertiary`, host `text.primary` đậm, path `text.primary`, query `text.secondary`), tag rule nếu bị sửa, nút `Vì sao?`. Nhãn của nút đổi theo flow: "Vì sao tunnel?", "Vì sao lỗi?", "Rule nào sửa?", mặc định "Đường đi".

**Pane Request/Response:** tab đối xứng: Headers, Query (chỉ Request), Body, Cookie, Raw, Summary. Body có segmented Text / JSON / Hex / Ảnh (F15, F18).

**Status bar**, trái sang phải: tóm tắt lọc + nút xóa lọc; `đang chọn / hiện / tổng`; checkbox Tự chọn flow mới (F51); RAM (F41, F50); băng thông ↑↓; trạng thái system proxy (F05).

## 3. Component

### 3.1 Badge method (`MethodBadge`)

Anatomy: `[ chữ method ]`. Không icon.

| Thuộc tính | Giá trị |
| --- | --- |
| Kích thước | Cao 16pt. Rộng cố định 56pt trong bảng (vừa "CONNECT"), tự co ngoài bảng |
| Padding | Ngang 5pt |
| Font | SF Mono 10 Semibold, in hoa |
| Bo góc | 4pt |
| Bản to (URL bar) | Cao 20pt, SF Mono 11 Semibold, padding 7pt |

| Trạng thái | Hiển thị |
| --- | --- |
| Mặc định | Chữ màu method, nền tint (mục 1.2). CONNECT: viền 1pt, không nền |
| Hover | Không đổi. Badge không bấm được |
| Chọn (dòng đang chọn) | Kiểu đảo: chữ trắng, nền trắng 16%, viền trắng 1pt |
| Tắt (flow đã bị dọn body, F41) | Độ mờ 60%, giữ chữ |
| Lỗi (method lạ, không chuẩn) | Màu slate, thêm `questionmark.circle` 9pt sau chữ. Tooltip "Method không chuẩn" |

### 3.2 Badge status (`StatusBadge`)

Anatomy: `[ icon? ][ mã hoặc nhãn ]`. Bản to thêm reason phrase: `[ 404 Not Found ]`.

| Thuộc tính | Giá trị |
| --- | --- |
| Kích thước | Cao 16pt. Rộng tối thiểu 44pt, tối đa 64pt trong bảng |
| Icon | 9pt, cách chữ 3pt |
| Font | SF Mono 10 Semibold |
| Bo góc | 4pt |

| Trạng thái | Hiển thị |
| --- | --- |
| Mặc định | Theo bảng 1.3 |
| Hover | Sau 0,6 s hiện tooltip: reason phrase + một câu giải thích (vd "304: server báo bản cache còn dùng được") |
| Chọn | Kiểu đảo như badge method |
| Tắt | Độ mờ 60% |
| Lỗi | Nhãn lỗi ngắn (`TLS`, `DNS`, `Timeout`...) + `bolt.slash.fill`. Tooltip ghi lỗi đầy đủ |

### 3.3 Dòng flow (`FlowTable` row)

**Cột mặc định** (cột nội dung 920pt, inspector mở):

| Cột | Rộng ideal | Min / Max | Căn | Nội dung |
| --- | --- | --- | --- | --- |
| # | 44 | 36 / 64 | Phải | Số thứ tự, `text.tertiary`. Có `pin.fill` 9pt nếu đã ghim |
| Đường đi | 40 | cố định | Giữa | 2 ô icon 12pt: TLS và Rule (bảng dưới) |
| Method | 64 | 64 / 72 | Trái | `MethodBadge` |
| Status | 72 | 64 / 120 | Trái | `StatusBadge` |
| Host | 168 | 100 / 320 | Trái | SF Pro 12 Medium. Cắt phần đầu (giữ domain gốc). Port khác 443/80 hiện bằng `text.tertiary` |
| Path | phần còn lại (≈ 280) | min 160 | Trái | SF Mono 12. Query màu `text.tertiary`. Cắt phần cuối |
| Client | 104 | 72 / 200 | Trái | Icon app 14pt + tên |
| Time | 64 | 56 / 96 | Phải | `182ms`, `1.2s`. Trên 1 s: màu `warning` + `tortoise.fill` 9pt |
| Size | 64 | 56 / 96 | Phải | Kích thước response |

Cột ẩn sẵn (bật trong menu chuột phải ở header, F52): Bắt đầu lúc, Giao thức (h1/h2/WS), Request size, Content-Type, Rule, Comment (F62), IP đích, Phiên bản TLS.

**Cột "Đường đi"**:

| Ô | Icon | Màu | Nghĩa | Tooltip |
| --- | --- | --- | --- | --- |
| TLS | `minus` | `text.tertiary` | HTTP thường, không có TLS | "HTTP, không mã hóa" |
| TLS | `lock.open.fill` | `accent.text` | Đã giải mã | "Đã giải mã bằng leaf giả" |
| TLS | `lock.fill` | `text.secondary` | Tunnel, chưa giải mã | Lý do (bảng dưới) |
| TLS | `lock.trianglebadge.exclamationmark` | `error` | Bắt tay TLS lỗi | Tên alert |
| Rule | trống |  | Không rule nào khớp |  |
| Rule | `pencil` | `warning` | Bị rule sửa | Tên rule |
| Rule | `nosign` | `error` | Bị chặn | Tên rule |
| Rule | `pause.fill` | `warning` | Đang dừng ở breakpoint | Tên breakpoint |

Bấm vào icon trong cột này sẽ mở inspector và cuộn tới bước tương ứng.

**Dòng CONNECT chưa giải mã:**

```
 2339  L   [CONNECT]  [o Mở]   maps.apple.com   [lock] ngoài SSL list  >    Maps   mở   88KB
                                                 ^ chữ nghiêng, text.secondary; bấm mở popover
```

- Method: CONNECT viền rỗng. Status: `Mở` khi tunnel còn sống, `Tunnel` khi đã đóng.
- Path không có (tunnel không thấy path). Thay vào đó là lý do, chữ nghiêng, `text.secondary`, có chevron.
- Bấm lý do mở popover: một câu giải thích + nút sửa.
- Time khi tunnel mở: chữ `mở`, đếm khi hover.

| Mã lý do | Chữ ở dòng | Giải thích trong popover | Nút sửa |
| --- | --- | --- | --- |
| `notInSSLList` | ngoài SSL list | Domain không khớp mục nào trong SSL list | Bật giải mã cho domain này |
| `sslProxyingOff` | SSL proxying tắt | Công tắc chung đang tắt | Bật SSL proxying |
| `noRootCA` | chưa có CA | Chưa tạo Root CA nên không ký được leaf | Tạo Root CA… |
| `notTLS` | không phải TLS | Dữ liệu sau CONNECT không phải ClientHello (vd SSH, MQTT) | không có |
| `noSNI` | không có SNI | Client không gửi tên host. Không biết ký leaf cho host nào | không có |
| `excludedByAllowList` | ngoài allow list | Allow list (F33) đang bật và domain không có trong đó | Mở allow list |

Engine phải gửi mã lý do này trong trace. UI không tự đoán lý do.

**Trạng thái của dòng:**

| Trạng thái | Hiển thị |
| --- | --- |
| Mặc định | Nền `bg.surface` hoặc `bg.surfaceAlt` (zebra) |
| Hover | Không đổi nền, giống bảng macOS. Tooltip ở cột Đường đi, Status, lý do tunnel |
| Chọn | Nền `bg.selection`, chữ trắng, badge kiểu đảo. Cửa sổ không focus: `bg.selectionInactive` |
| Mới | Nền `accent.tint` mờ dần trong 600 ms. Reduce Motion: không hiệu ứng |
| Ghim / gắn cờ (F24) | Thanh màu 2pt ở mép trái + `pin.fill` ở cột #. Tooltip ghi tên cờ |
| Tắt (body đã bị dọn khỏi RAM, F41) | Chữ `text.secondary`, badge mờ 60%. Tooltip "Body đã bị dọn. Metadata còn giữ" |
| Lỗi | Badge status lỗi + icon TLS lỗi nếu có. Không tô đỏ cả dòng, để danh sách không bị ồn |

### 3.4 Chip lọc (`FilterChip`)

Anatomy: `[ ✓? ][ nhãn ][ · số? ]`.

| Thuộc tính | Giá trị |
| --- | --- |
| Kích thước | Cao 22pt, padding ngang 8pt, khoảng cách giữa chip 4pt |
| Font | SF Pro 12 Regular. Số đếm SF Pro 11 monospacedDigit |
| Bo góc | 6pt |

| Trạng thái | Hiển thị |
| --- | --- |
| Mặc định | Nền trong suốt, viền 1pt `border.subtle`, chữ `text.primary` |
| Hover | Nền `text.primary` 6%. Con trỏ mũi tên (không dùng bàn tay, theo macOS) |
| Chọn | Nền `accent.fill`, chữ trắng, có `checkmark` 9pt ở đầu. Dấu tick đảm bảo không chỉ dựa vào màu |
| Tắt | Độ mờ 40%. Tooltip ghi lý do (vd "WebSocket có từ M7") |
| Lỗi | Token gõ tay không hợp lệ (vd `status:9xx`): token trong ô lọc có viền `error` + `exclamationmark.circle`. Tooltip ghi cú pháp đúng |

Chip ghi token vào ô lọc. Xóa token trong ô lọc thì chip tự bỏ chọn.

### 3.5 Capsule trạng thái proxy (`ProxyStatusCapsule`)

Anatomy: `( [icon trạng thái] [nhãn] | [địa chỉ] | [lock] [N domain] [chevron] )`.

| Thuộc tính | Giá trị |
| --- | --- |
| Kích thước | Cao 26pt, rộng 220–360pt, bo tròn hết |
| Nền | `text.primary` 6%. Hover: 10% |
| Font | Nhãn SF Pro 12 Medium. Địa chỉ SF Mono 11 |
| Bấm | Mở popover chi tiết |

Capsule chỉ nói về engine. Cảnh báo (CA chưa tin, system proxy bị đổi, cổng lỗi) nằm ở nút cảnh báo riêng.

```
stateDiagram-v2
  [*] --> DangKhoiDong
  DangKhoiDong --> DangGhi: nghe cổng xong
  DangKhoiDong --> Loi: cổng bận
  DangGhi --> TamDung: ⌘.
  TamDung --> DangGhi: ⌘.
  DangGhi --> Tat: Dừng proxy
  TamDung --> Tat: Dừng proxy
  Tat --> DangKhoiDong: Bật proxy
  Loi --> DangKhoiDong: Đổi cổng / thử lại
```

| Trạng thái | Icon | Nhãn | Màu icon |
| --- | --- | --- | --- |
| Đang khởi động | `ProgressView` mini | Đang khởi động… | `text.secondary` |
| Đang ghi (mặc định) | `circle.fill` 7pt | Đang ghi | `success` |
| Tạm dừng ghi | `pause.fill` | Tạm dừng ghi | `text.secondary` |
| Tắt | `stop.fill` | Proxy tắt | `text.secondary` |
| Lỗi | `exclamationmark.octagon.fill` | Cổng 9090 đang bận | `error`, nền `error.tint` |
| Hover |  | Chevron đậm lên |  |
| Chọn (popover mở) |  | Nền `text.primary` 14% |  |

Popover chi tiết:

```
Proxy
  Trạng thái     Đang chạy, đang ghi
  Địa chỉ        127.0.0.1:9090              [Copy]
  Mạng LAN       Tắt                          (F11)
  System proxy   Bật (HTTP, HTTPS)           [Tắt]
  Root CA        Đã tin, hết hạn 2027-11-01
  SSL proxying   12 domain                   [Sửa danh sách]
[Tạm dừng ghi ⌘.]   [Dừng proxy]
```

**Chip rule** (cạnh capsule): `[ wand.and.stars 2 rule ]`, cao 22pt. Có rule bật: chữ `warning`, nền `warning.tint`. Không có: chữ "Rule" `text.secondary`. Bấm mở popover: danh sách rule, công tắc từng cái, số flow đã khớp, nút "Tắt tất cả".

### 3.6 Mục sidebar (`SidebarRow`)

Anatomy: `[ icon 16 ][ tên ][ khoảng trống ][ pill lỗi? ][ số đếm ]`.

| Thuộc tính | Giá trị |
| --- | --- |
| Cao | Theo cài đặt hệ thống: 24 / 28 / 32pt (nhỏ / vừa / lớn). Mặc định 28 |
| Icon | App: icon thật lấy từ `NSWorkspace`, 16pt. Domain: `globe`. Mục cố định: SF Symbol |
| Số đếm | `.badge(Int)` của `List`. Từ 10.000 rút gọn thành `10k`, `12,3k`. VoiceOver đọc số đầy đủ |
| Pill lỗi | `exclamationmark.triangle.fill` 9pt + số, chữ `error`. Chỉ hiện khi app hoặc domain có flow lỗi |

| Trạng thái | Hiển thị |
| --- | --- |
| Mặc định | Chữ `text.primary`, số `text.secondary` |
| Hover | Không đổi (theo sidebar macOS) |
| Chọn | Highlight hệ thống của sidebar (màu accent khi focus, xám khi không focus) |
| Tắt (không có flow trong phiên) | Chữ `text.secondary`, số `0`. Vẫn chọn được |
| Lỗi | Pill lỗi như trên. Tooltip "3 flow lỗi. Bấm để chỉ xem lỗi" |
| Kéo flow vào (Đã ghim, Đã lưu) | Viền `accent.text` 2pt quanh mục, bo 6pt |

### 3.7 Bảng key/value của header (`HeaderGrid`)

Anatomy mỗi dòng: `[ dấu sửa? ][ key ][ value ][ nút copy khi hover ]`.

| Thuộc tính | Giá trị |
| --- | --- |
| Cột key | Rộng theo key dài nhất, min 120pt, max 40% pane. SF Mono 12 Medium, `text.secondary` |
| Cột value | Phần còn lại. SF Mono 12, `text.primary`. Tự xuống dòng, tối đa 3 dòng rồi "Hiện thêm" |
| Cao dòng | Tối thiểu 22pt |
| Đường kẻ | Kẻ ngang 1pt `border.subtle`. Không zebra |
| Dấu sửa | Cột 12pt ở đầu dòng |

| Trạng thái | Hiển thị |
| --- | --- |
| Mặc định | Như trên |
| Hover | Nền `text.primary` 4%. Hiện nút `doc.on.doc` ở cuối dòng |
| Chọn (nhiều dòng) | Nền `bg.selection`, chữ trắng. ⌘C copy dạng `Key: Value` |
| Tắt | Pseudo-header HTTP/2 (`:authority`, `:path`): chữ `text.tertiary`, tag `h2` |
| Lỗi | Header sai định dạng (ký tự cấm, trùng `Content-Length`): `exclamationmark.circle` `error` + tooltip lý do |
| Bị rule sửa | Thanh 2pt `warning` bên trái + `pencil` 9pt. Tooltip "Map Remote đổi từ api.acme.dev". Bấm `pencil` mở bước rule trong inspector |
| Chế độ Diff | Thêm: `plus` + chữ `success`. Xóa: `minus` + gạch ngang + chữ `error`. Đổi: `pencil`, giá trị cũ gạch ngang ở dòng trên |

Value đặc biệt: JWT có tag `[JWT]` bấm để giải mã (F71). Cookie mở rộng được thành từng cặp.

### 3.8 Pipeline Inspector (`PipelineInspector`)

Inspector có 3 tab: **Pipeline** (mặc định), **Endpoint** (F60: IP, DNS, chuỗi cert thật), **Log** (F47: log của handler, lọc theo kết nối).

**Anatomy tab Pipeline:**

```
+---------------------------------------+
| Giải mã HTTPS. 1 rule đổi host.       |  Câu tóm tắt, sinh từ trace
| Server trả 201 sau 240 ms.            |
|---------------------------------------|
| KẾT NỐI c-8812 · dùng chung 14 flow   |  Phần kết nối
|  o  Nhận kết nối               0,1 ms |
|  |  127.0.0.1:52144 · curl            |
|  <> Giao thức?            [CONNECT]   |  Hình thoi = quyết định
|  |  3 byte đầu là "CON"               |
|  o  Xử lý CONNECT                     |
|  o  Đọc SNI                           |
|  |  api.acme.dev · ALPN h2, http/1.1  |
|  <> Bật SSL proxying?          [Có]   |
|  |  Khớp mục *.acme.dev               |
|  o  TLS bằng leaf giả           4 ms  |
|  :  Tunnel thô              Bỏ qua    |  Nhánh không đi: rail đứt, chữ nhạt
|---------------------------------------|
| FLOW #2340                            |  Phần flow
|  <> Chuỗi interceptor     [Đã sửa]    |
|  |   BlockList         không khớp     |
|  |   MapRemote  [~]    api.* -> staging   [Xem diff] [Mở rule]
|  |   Breakpoint        không khớp     |
|  o  Gửi tới server            236 ms  |
|  |  [DNS 3|TCP 12|TLS 40|Chờ 120|61]  |  Thanh waterfall nhỏ (F20)
|  o  Ghi Flow                          |
|---------------------------------------|
| Tổng 240 ms (bằng Duration)  [Log]    |
+---------------------------------------+
```

Phần **Kết nối** thuộc về kết nối TCP. Nhiều flow dùng chung một kết nối (keep-alive, HTTP/2). Nếu flow dùng lại kết nối cũ, phần này hiện mờ với dòng "Dùng lại kết nối c-8812, không bắt tay lại". Thời gian của phần này không cộng vào tổng của flow.

**Anatomy một bước (`PipelineStepRow`):**

| Phần | Kích thước | Ghi chú |
| --- | --- | --- |
| Cột rail | Rộng 24pt. Node 10pt ở giữa. Rail 2pt |  |
| Node | Tròn = hành động. Thoi = quyết định | Hình khác nhau, không chỉ màu khác |
| Tên bước | SF Pro 12 Semibold | Từ ngữ thường: "Đọc SNI" |
| Tên handler | SF Mono 10, `text.tertiary` | Tên type trong ProxyEngine, vd `SNIReader`. Tên tạm, sửa theo code |
| Chip quyết định | Cao 18pt, bo 4pt, SF Pro 11 Medium | Luôn có chữ: CONNECT, Có, Không, Đã sửa, Chặn, Lỗi |
| Lý do | SF Pro 11, `text.secondary`, tối đa 2 dòng |  |
| Thời gian | SF Pro 11 monospacedDigit, căn phải |  |
| Cao | Thu gọn 40–56pt. Mở rộng: thêm khối chi tiết |  |

**Các bước** (theo chuỗi handler của engine):

| # | Bước | Loại | Quyết định / dữ liệu | Thuộc | Bấm vào thì |
| --- | --- | --- | --- | --- | --- |
| 1 | Nhận kết nối | Hành động | Cổng client, app gửi (F10) | Kết nối | Mở App Details (F68) |
| 2 | Giao thức? | Quyết định | HTTP / CONNECT / SOCKS, lý do từ byte đầu | Kết nối | Hiện byte đầu dạng hex |
| 3 | Xử lý CONNECT | Hành động | host:port đích, trả `200 Connection Established` | Kết nối |  |
| 4 | Đọc SNI | Hành động | SNI, ALPN client đề nghị, phiên bản TLS | Kết nối | Hiện ClientHello |
| 5 | Bật SSL proxying? | Quyết định | Có/Không + mục SSL list khớp, hoặc mã lý do (mục 3.3) | Kết nối | Mở SSL list, nút "Bật giải mã" |
| 6a | TLS bằng leaf giả | Hành động | Leaf CN, cache hit/miss, TLS version, ALPN chọn | Kết nối | Mở chuỗi cert giả |
| 6b | Tunnel thô | Hành động | Byte ↑↓, thời gian, đang mở hay đã đóng | Kết nối |  |
| 7 | Chuỗi interceptor | Quyết định (có bước con) | Mỗi rule: không khớp / khớp → sửa, chặn, dừng, trả file | Flow | Mở rule; "Xem diff" mở Diff ở pane dưới |
| 8 | Gửi tới server | Hành động | DNS, TCP, TLS server, chờ, tải; IP thật | Flow | Mở tab Endpoint (F60) |
| 9 | Ghi Flow | Hành động | Flow ID, nơi lưu (RAM / đĩa), body có bị cắt không | Flow | Mở tab Raw |

**Trạng thái của bước:**

| Trạng thái | Node | Rail | Chữ | Chip |
| --- | --- | --- | --- | --- |
| Đã chạy | Đặc, `text.secondary` | Liền | `text.primary` | Trung tính |
| Nhánh được chọn (sau quyết định) | Đặc, `accent.text` | Liền, `accent.text` | `text.primary` | `accent.tint` |
| Nhánh không đi | Rỗng | Đứt | `text.tertiary`, nhãn "Bỏ qua" | Không có |
| Sửa flow | `pencil` 12pt, `warning` | Liền | `text.primary` | "Đã sửa", `warning.tint` |
| Chặn / dừng | `nosign` / `pause.fill` | Liền tới đây, sau đó đứt | `text.primary` | "Chặn" / "Dừng" |
| Lỗi | `xmark.octagon.fill`, `error` | Đứt sau bước này | Lý do lỗi màu `error` | "Lỗi", `error.tint` |
| Bước sau lỗi | Rỗng | Đứt | `text.tertiary`, nhãn "Không chạy" | Không có |
| Đang chạy | `ProgressView` mini (Reduce Motion: `ellipsis`) | Liền | `text.primary` | "Đang chạy" |
| Hover |  |  | Hiện chevron `chevron.right` |  |
| Chọn | Nền dòng `accent.tint` |  |  |  |
| Tắt (engine chưa ghi trace cho bước này) | Rỗng | Đứt | Nghiêng, `text.tertiary`: "Chưa có trace" | Không có |

**Bấm vào một bước:**

- Bước đó mở rộng tại chỗ. Mỗi lần chỉ một bước mở. ⌥-bấm mở tất cả.
- Khối chi tiết gồm: lưới key/value (lý do, rule khớp, thời gian, byte), hàng nút hành động, 5 dòng log cuối của handler (SF Mono 10).
- "Xem tất cả log" chuyển sang tab Log, đã lọc theo kết nối và handler.
- Pane dưới đồng bộ theo: chọn MapRemote thì tab Headers của Request mở và dòng `Host` được đánh dấu. Chọn "Gửi tới server" thì tab Summary mở phần timing.
- Chiều ngược lại cũng chạy: bấm `pencil` ở một header thì inspector nhảy tới bước rule tương ứng.

## 4. Các trạng thái màn hình

### 4.1 Lần đầu mở, chưa có Root CA

- Capsule: `(o) Đang ghi | 127.0.0.1:9090 | chỉ HTTP`.
- Nút cảnh báo: `exclamationmark.triangle` + `1`. Popover: "Chưa có Root CA. HTTPS sẽ đi tunnel, không xem được nội dung. [Tạo Root CA…]".
- Vùng bảng: thẻ hướng dẫn rộng 520pt, căn giữa, bo 10pt, có rail nối 3 bước (motif của app):

```
  Bắt đầu với Mercury

  (v)  1. Proxy đang nghe 127.0.0.1:9090                     [Đổi cổng]
   |
  ( )  2. Tạo và tin Root CA để xem HTTPS                    [Tạo Root CA…]
   |      Cần mật khẩu admin. Bỏ qua thì HTTPS vẫn chạy nhưng đi tunnel.
   |
  ( )  3. Gửi request đầu tiên
          curl -x http://127.0.0.1:9090 http://example.com    [Copy]
          hoặc [Bật system proxy]
```

- Bước xong: `checkmark.circle.fill` `success` + chữ "Xong". Bước chưa làm: `circle` rỗng. Không chỉ dựa vào màu.
- Inspector: sơ đồ pipeline tĩnh. Mỗi bước có một câu giải thích. Trên cùng: "Chọn một flow để xem nó đi qua những bước nào."
- Nếu HTTPS tới trước khi có CA: dòng hiện là tunnel, lý do `chưa có CA`.

### 4.2 Proxy đang tạm dừng ghi

- Capsule: `|| Tạm dừng ghi`, xám. Nút toolbar đổi thành `Tiếp tục`.
- Banner `info.tint` cao 32pt trên bảng: "Tạm dừng ghi. Traffic vẫn đi qua proxy nhưng không được lưu. Đã bỏ qua 37 flow. [Tiếp tục ghi ⌘.]".
- Flow cũ giữ nguyên, vẫn xem được. Tunnel đã mở trước đó vẫn đếm byte.
- Status bar: "Tạm dừng · bỏ qua 37".
- **Khác với "Proxy tắt".** Khi tắt, capsule là `Proxy tắt`. Nếu system proxy vẫn trỏ về app, banner chuyển sang `error.tint`: "Proxy đã tắt nhưng system proxy vẫn trỏ về đây. Các app sẽ mất mạng. [Tắt system proxy] [Bật lại proxy]".

### 4.3 Chưa có flow

| Trường hợp | Biểu tượng | Tiêu đề | Mô tả | Hành động |
| --- | --- | --- | --- | --- |
| Phiên rỗng | `antenna.radiowaves.left.and.right` | Chưa có flow | Proxy đang nghe 127.0.0.1:9090. Gửi request qua proxy để thấy nó ở đây. | Copy lệnh curl · Bật system proxy |
| Bộ lọc loại hết | `line.3.horizontal.decrease.circle` | Không flow nào khớp | `status:5xx host:api` · 2.341 flow đang bị ẩn | Xóa lọc (Esc) |
| Mục sidebar rỗng | icon app | Safari chưa gửi request nào | Trong phiên này | Xem tất cả flow |

Dùng `ContentUnavailableView`. Pane dưới và inspector hiện placeholder "Chưa chọn flow".

### 4.4 Flow lỗi TLS

- Dòng: `[CONNECT]` `[bolt.slash TLS]`, icon TLS `lock.trianglebadge.exclamationmark`. Cột Path: "client từ chối CA".
- Pane dưới, ngay dưới URL bar: banner `error.tint`:

> **Bắt tay TLS với client thất bại.** Client gửi alert `unknown_ca` (48). Nó không tin chứng chỉ do Mercury ký. > [Hướng dẫn tin CA] [Tắt giải mã pay.bank.com] [Xem đường đi]

- Request pane: thông tin ClientHello (SNI, ALPN, phiên bản TLS). Response pane: "Không có response".
- Inspector tự mở bước lỗi, đánh dấu `error`. Các bước sau ghi "Không chạy".

| Lỗi | Bước lỗi | Câu giải thích | Nút sửa |
| --- | --- | --- | --- |
| Client gửi `unknown_ca` (48) | TLS bằng leaf giả | Client không tin Root CA | Hướng dẫn tin CA; với Simulator: Cài CA (F12) |
| Client gửi `bad_certificate` (42) hoặc `certificate_unknown` (46) | TLS bằng leaf giả | Client từ chối leaf. Thường do app pin chứng chỉ, hoặc CA chưa tin | Tắt giải mã domain này |
| Client đóng ngay sau ServerHello, không alert | TLS bằng leaf giả | Có thể do pinning. Chưa chắc | Tắt giải mã domain này |
| Chứng chỉ server thật lỗi (hết hạn, sai host) | Gửi tới server | Server thật có chứng chỉ không hợp lệ | Xem chuỗi cert (F60) |
| `handshake_failure` (40), `protocol_version` (70) | TLS bằng leaf giả hoặc Gửi tới server | Hai bên không có chung phiên bản hoặc cipher | Xem ClientHello |

### 4.5 Có rule đang bật làm thay đổi flow

- Toolbar: chip `[wand.and.stars 2 rule]` màu `warning`.
- Dòng bị sửa: icon `pencil` ở cột Đường đi. Tooltip: "Map Remote: api.* → staging".
- URL bar: tag `[~ Map Remote]`. Bấm mở rule.
- Pane dưới: segmented `Gốc | Đã sửa | Diff`. Mặc định "Đã sửa" (cái client thật sự nhận). Dòng header bị đổi có thanh `warning` 2pt và `pencil`.
- Inspector: bước "Chuỗi interceptor" mở sẵn, chip "Đã sửa".
- Sidebar: "Bị sửa (38)" trong section CẦN CHÚ Ý.
- **Bị chặn:** status `Chặn`. Banner "Rule Block list 'ads' đã chặn request này. [Mở rule] [Tắt rule]".
- **Đang dừng ở breakpoint:** status `Dừng`, thanh `warning` 2pt ở mép trái dòng. Banner "Đang dừng ở breakpoint 'checkout'. [Sửa] [Tiếp tục ⌘↩] [Hủy]". Toolbar hiện thêm "1 đang dừng".
- **Map Local trả file:** bước "Gửi tới server" ghi "Bỏ qua: Map Local trả file `orders.json`".

### 4.6 10.000 flow

- **Không nhảy dòng.** Nếu người dùng đã cuộn khỏi cuối bảng, flow mới chỉ được thêm vào. Pill `↓ 128 flow mới` hiện ở giữa đáy bảng. Bấm hoặc ⌘J để tới cuối.
- **Sắp xếp khác cột #**: flow mới không chen vào giữa. Pill đổi thành "128 flow mới. [Cập nhật thứ tự]".
- **Gộp cập nhật** 4–10 lần/giây. Số đếm sidebar cập nhật tối đa 2 lần/giây.
- **Giữ lựa chọn** theo ID flow, không theo vị trí dòng.
- **Lọc**: debounce 150 ms. Nếu lọc lâu hơn 100 ms, ô lọc hiện `ProgressView` mini.
- **Bộ nhớ (F41)**: đạt 80% giới hạn thì RAM ở status bar đổi màu `warning` + icon `memorychip`. Khi bắt đầu xóa flow cũ: banner "Đã xóa 2.314 flow cũ để giữ giới hạn 1 GB. Flow đã ghim và đã lưu không bị xóa. [Đổi giới hạn]".
- Status bar: `1 / 10.000 / 10.000 · đã dọn 2.314`.
- Ngân sách hiệu năng (cần đo ở spike M4): cuộn 60 fps; mỗi lô cập nhật ≤ 8 ms trên main thread; chọn dòng tới khi pane dưới hiện xong < 100 ms. Dòng có chiều cao cố định.

## 5. Tương tác

### 5.1 Phím tắt chính

| Phím | Hành động | Ghi chú |
| --- | --- | --- |
| ⌘K | Command palette |  |
| ⌘F | Focus ô lọc |  |
| Esc | Xóa lọc (khi đang ở ô lọc), đóng palette |  |
| ⌘. | Tạm dừng / tiếp tục ghi | Trùng nghĩa "Hủy" của macOS. Xem mục chưa chắc chắn |
| ↑ ↓ | Duyệt flow |  |
| ⌘↑ ⌘↓ | Flow đầu / cuối |  |
| ⌘J | Tới flow mới nhất |  |
| Space | Quick Look body |  |
| Return | Mở flow trong cửa sổ riêng |  |
| ⌘I | Xem đường đi: mở inspector, focus bước quyết định của flow | Giống "Get Info" của Finder |
| ⌥⌘I | Ẩn/hiện inspector |  |
| ⌃⌘S | Ẩn/hiện sidebar | Chuẩn macOS |
| ⌘C | Copy URL |  |
| ⌘⇧C | Copy as cURL (F21) |  |
| ⌘R | Gửi lại (F32) |  |
| ⌘N | Soạn request mới |  |
| ⌘D | Ghim flow |  |
| ⌘⌫ | Xóa flow đang chọn |  |
| ⌘⇧⌫ | Xóa phiên | Có hỏi xác nhận nếu > 100 flow |
| ⌘⇧D | So sánh 2 flow đã chọn (F25) |  |
| ⌘O / ⌘S | Mở / lưu phiên (F42) |  |
| ⌘⇧E | Xuất HAR (F43) |  |
| ⌘+ ⌘− ⌘0 | Cỡ chữ trong app | Mục 6 |
| Trong inspector: ↑ ↓ / → / ← / Return | Đổi bước / mở / đóng / chạy hành động chính |  |

### 5.2 Command palette

- Panel nổi rộng 560pt, cao tối đa 420pt. Cách mép trên cửa sổ 96pt. Nền `.regularMaterial`, bo 14pt.
- Ô nhập cao 36pt. Mỗi kết quả cao 32pt: icon, tên, mô tả phụ, phím tắt bên phải.
- Nhóm kết quả: Lệnh, Flow, Rule, Cài đặt.
- Cú pháp nhanh: `#2340` nhảy tới flow; `host:`, `status:`, `app:` áp dụng token lọc; không tiền tố thì tìm tất cả.
- Ví dụ lệnh: "Tạm dừng ghi", "Bật giải mã cho host đang chọn", "Tắt tất cả rule", "Xuất HAR", "Xem đường đi", "Tạo Map Local từ flow này".

### 5.3 Kéo thả

| Kéo | Thả vào | Kết quả |
| --- | --- | --- |
| Dòng flow (một hoặc nhiều) | Finder | File `.har` |
| Dòng flow | Terminal, trình soạn thảo | Chuỗi cURL |
| Dòng flow | Mục "Đã ghim" / "Đã lưu" ở sidebar | Ghim / lưu |
| File `.har` hoặc phiên | Cửa sổ | Lớp phủ "Thả để mở phiên". Mở trong tab cửa sổ mới, không trộn với phiên đang chạy |
| File JSON hoặc ảnh | Một dòng flow | Hỏi "Tạo Map Local trả file này cho URL này?" (F28) |
| Host trong bảng, dòng header | Ô lọc | Thêm token `host:` hoặc `header:` |
| Header cột | Vị trí khác | Đổi thứ tự cột (F52) |

### 5.4 Menu chuột phải trên dòng flow

```
Xem đường đi                          ⌘I
-------------------------------------------
Copy URL                              ⌘C
Copy as cURL                          ⌘⇧C
Copy dạng                              >  Raw, HAR, CSV, Markdown, Danh sách URL (F63)
-------------------------------------------
Gửi lại                               ⌘R
Sửa rồi gửi lại…
-------------------------------------------
Ghim                                  ⌘D
Gắn cờ                                 >  Đỏ, Cam, Xanh lá, Xanh dương, Tím (kèm tên)
Thêm ghi chú…                                (F62)
-------------------------------------------
Chỉ xem host này
Ẩn host này
Bật giải mã cho maps.apple.com              (chỉ hiện ở dòng tunnel)
Tắt giải mã cho api.acme.dev                (chỉ hiện ở dòng đã giải mã)
-------------------------------------------
Tạo rule từ flow này                   >  Map Local, Map Remote, Block, Breakpoint
So sánh với…                          ⌘⇧D
Xuất HAR…
-------------------------------------------
Xóa                                   ⌘⌫
```

Nhiều dòng được chọn: ẩn các lệnh chỉ cho một flow (Gửi lại, Sửa rồi gửi lại). Tiêu đề nhóm đổi thành "3 flow".

### 5.5 Từ flow sang Pipeline Inspector

```
flowchart LR
  R[Dòng flow] -->|chọn dòng, inspector đang mở| I[Inspector theo dòng chọn]
  R -->|bấm icon cột Đường đi| S[Mở inspector + cuộn tới bước tương ứng]
  R -->|⌘I hoặc menu Xem đường đi| D[Mở inspector + focus bước quyết định]
  U[Nút Vì sao? ở URL bar / banner] --> D
  H[Bấm dấu sửa ở header] --> K[Mở bước rule trong Chuỗi interceptor]
  S --> X[Bước mở rộng: lý do, log, nút sửa]
  D --> X
  K --> X
  X -->|bấm hành động| P[Pane dưới nhảy tới tab liên quan]
```

"Bước quyết định" được chọn theo thứ tự: bước lỗi, rồi bước rule đã sửa/chặn, rồi "Bật SSL proxying?" nếu là tunnel, cuối cùng là "Gửi tới server".

## 6. Khả năng tiếp cận

### 6.1 VoiceOver

**Nhãn cho dòng flow** (đặt bằng `.accessibilityLabel` trên dòng, không ghép tự động từ ô):

```
{method}, {status đầy đủ}, {host}{path}. {thời gian}, {kích thước}. Từ {app}. {tóm tắt đường đi}.
```

Ví dụ:

- "POST, 201 Created, api.acme.dev/v1/orders. 240 mili giây, 1 KB. Từ curl. Đã giải mã, bị Map Remote sửa."
- "CONNECT, tunnel đang mở, maps.apple.com. Chưa giải mã vì domain ngoài SSL list. 88 KB. Từ Maps."
- "CONNECT, lỗi TLS, pay.bank.com. Client từ chối chứng chỉ, alert unknown CA. Từ App."

Thêm:

- Custom actions trên dòng: Xem đường đi, Copy cURL, Gửi lại, Ghim, Bật giải mã (dòng tunnel).
- Rotor: "Lỗi", "Bị sửa", "Tunnel", "Đã ghim".
- Bước inspector: "Bước 5 trên 9. Bật SSL proxying. Quyết định: Không. Lý do: domain ngoài SSL list. Có nút Bật giải mã."
- Không đọc từng flow mới. Chỉ thông báo khi: tạm dừng / tiếp tục ghi, proxy lỗi, có flow dừng ở breakpoint.
- Số đếm rút gọn (`10k`) vẫn đọc số đầy đủ.

### 6.2 Cỡ chữ

- Ước tính: macOS 14 không cho app bên thứ ba một cài đặt Dynamic Type hệ thống như iOS. Cần kiểm lại.
- Vì vậy app có cỡ chữ riêng: ⌘+ / ⌘− / ⌘0, 3 mức: Nhỏ (−1pt), Vừa, Lớn (+2pt). Lưu trong `@AppStorage`.
- Mọi token chữ tính theo hệ số này. Chiều cao dòng bảng = chiều cao dòng chữ + 7pt, làm tròn lên số chẵn.
- Sidebar tự theo cài đặt "Cỡ icon sidebar" của hệ thống (`List` kiểu sidebar làm sẵn).

### 6.3 Không chỉ dùng màu

| Tín hiệu | Màu | Thêm |
| --- | --- | --- |
| Method | Màu theo method | Chữ method |
| Status | Màu theo nhóm | Mã số, icon cho 3xx/4xx/5xx/lỗi, nhãn chữ cho trạng thái đặc biệt |
| Giải mã / tunnel / lỗi TLS | Tím / xám / đỏ | 3 icon khóa khác nhau |
| Rule sửa / chặn / dừng | Cam / đỏ / cam | `pencil` / `nosign` / `pause.fill` |
| Bước inspector | Màu node | Hình node (tròn / thoi / rỗng), rail liền / đứt, chip có chữ |
| Chip đã chọn | Nền tím | Dấu tick |
| Cờ trên flow | Màu cờ | Tên cờ trong tooltip và VoiceOver, icon `pin.fill` |
| Proxy chạy / dừng / lỗi | Xanh / xám / đỏ | Icon và nhãn khác nhau |

Khi bật "Differentiate Without Color": badge thêm viền 1pt, rail đứt rõ hơn (gạch 4pt, cách 3pt).

### 6.4 Chuyển động và độ trong suốt

| Cài đặt | Thay đổi |
| --- | --- |
| Reduce Motion | Bỏ chấm nhịp của "Mở". Bỏ hiệu ứng dòng mới. Cuộn tới flow mới không animation. Bước inspector mở rộng không trượt, chỉ hiện ngay. Spinner thay bằng `ellipsis` tĩnh |
| Reduce Transparency | Sidebar và palette dùng nền đặc (`bg.sidebar` fallback) |
| Increase Contrast | Dùng biến thể tương phản cao trong asset catalog. Divider dùng `border.strong`. `text.tertiary` đổi thành `text.secondary` |

### 6.5 Bàn phím

- Thứ tự Tab: ô lọc → thanh chip → bảng → pane Request → pane Response → inspector.
- Mọi thao tác chuột đều có đường bàn phím (menu, phím tắt, hoặc palette).
- Focus ring dùng của hệ thống.

## 7. Ánh xạ sang SwiftUI

### 7.1 Component → view

| Component | View SwiftUI | Ghi chú |
| --- | --- | --- |
| Cửa sổ chính | `WindowGroup` → `NavigationSplitView(columnVisibility:)` | Mỗi cửa sổ một `WorkspaceModel` |
| Toolbar | `.toolbar` + `ToolbarItem(placement: .principal)` cho capsule, `.primaryAction` cho chip rule, cảnh báo | `.windowToolbarStyle(.unified)` |
| Ô lọc có token | `.searchable(text:tokens:placement: .toolbar) { token in … }` | Có từ macOS 13 |
| Capsule, chip rule, nút cảnh báo | `Button` + `.buttonStyle(CapsuleButtonStyle())` + `.popover` |  |
| Sidebar | `List(selection:)` + `Section` + `.listStyle(.sidebar)`; số đếm bằng `.badge(_:)` | Pill lỗi là view tùy biến trong row |
| Thanh chip | `HStack` + `ViewThatFits` (gộp vào `Menu` khi thiếu chỗ); chip là `Toggle` + `ChipToggleStyle`; nhóm giao thức là `Picker(.segmented)` |  |
| Bảng flow | `Table(rows, selection:, sortOrder:, columnCustomization:)`, `TableColumn(...).width(min:ideal:max:)`, `.contextMenu(forSelectionType:menu:primaryAction:)`, `.tableStyle(.inset(alternatesRowBackgrounds: true))` | Dự phòng: `NSTableView` qua `NSViewRepresentable` nếu spike 10.000 dòng không đạt |
| Pill "flow mới" | `.overlay(alignment: .bottom)` trên bảng |  |
| Bảng / chi tiết | `VSplitView` | Cần lưu kích thước thì dùng `NSSplitView` có `autosaveName` |
| URL bar | `HStack` + `Text(AttributedString)` + `.popover` cho URL đầy đủ |  |
| Pane Request/Response | `HSplitView` của 2 `MessagePane`; dưới 960pt dùng `Picker(.segmented)` |  |
| Bảng header | `Grid` trong `ScrollView` (cần xuống dòng, ít dòng) | Trên 200 header: `LazyVStack` |
| Tab Summary | `Grid` |  |
| Banner | `InlineBanner` (`HStack` + nền tint + `Button`s) |  |
| Inspector | `.inspector(isPresented:)` + `.inspectorColumnWidth(min: 260, ideal: 300, max: 420)` | Có từ macOS 14 |
| Danh sách bước | `List(selection:)` kiểu `.plain`; mỗi row tự vẽ đoạn rail trên/dưới bằng `Canvas` hoặc `Rectangle` | `List` cho sẵn chọn, bàn phím, VoiceOver |
| Bước con của interceptor | `DisclosureGroup` trong row |  |
| Waterfall timing | `Canvas` hoặc `HStack` của các `Rectangle` có nhãn |  |
| Status bar | `.safeAreaInset(edge: .bottom)` trên cột nội dung |  |
| Trạng thái rỗng | `ContentUnavailableView` | Có từ macOS 14 |
| Thẻ onboarding | `VStack` + rail tùy biến |  |
| Command palette | `.overlay` trong cửa sổ, `TextField` + `List`, nền `.regularMaterial`, mở bằng `.keyboardShortcut("k")` |  |
| Bàn phím trong inspector | `.focusable()` + `.onKeyPress` | Có từ macOS 14 |

### 7.2 Token nằm ở đâu trong package Presentation

```
Packages/Presentation/Sources/Presentation/
├─ DesignSystem/
│  ├─ Tokens/
│  │  ├─ PWColor.swift          tên token → Color("text/primary", bundle: .module)
│  │  ├─ PWFont.swift           vai trò → Font, nhân theo hệ số cỡ chữ của app
│  │  ├─ PWSpace.swift          s1 = 4, s2 = 8, s3 = 12, s4 = 16, s6 = 24, s8 = 32
│  │  ├─ PWRadius.swift         badge 4, control 6, card 10, palette 14
│  │  ├─ PWMetrics.swift        cao dòng theo mật độ, rộng cột mặc định, kích thước vùng
│  │  └─ PWSemantic.swift       enum Domain → (màu, SF Symbol, nhãn, nhãn VoiceOver)
│  ├─ Resources/
│  │  └─ PWColors.xcassets      mỗi token: Light, Dark, Light HC, Dark HC
│  └─ Components/
│     ├─ MethodBadge.swift
│     ├─ StatusBadge.swift
│     ├─ PipelineGlyph.swift    cột Đường đi
│     ├─ FilterChip.swift       ChipToggleStyle
│     ├─ CapsuleButtonStyle.swift
│     ├─ InlineBanner.swift
│     ├─ KeyValueGrid.swift
│     └─ RailView.swift         rail dùng chung: inspector, onboarding
└─ Features/
   ├─ Window/          MainWindow, WorkspaceModel
   ├─ Toolbar/         ProxyStatusCapsule, RulesChip, WarningsButton
   ├─ Sidebar/         SourceSidebar, SidebarRow
   ├─ FlowList/        QuickFilterBar, FlowTable, FlowRowAccessibility, NewFlowsPill
   ├─ FlowDetail/      FlowURLBar, MessagePane, HeaderGrid, BodyView, SummaryGrid
   ├─ PipelineInspector/ PipelineInspector, PipelineSummary, PipelineStepRow, StepDetail
   ├─ StatusBar/       StatusBar
   ├─ CommandPalette/  CommandPalette
   └─ EmptyStates/     OnboardingCard, NoFlowsView
```

Quy tắc:

- `PWSemantic` là nơi duy nhất ánh xạ enum của Domain (`HTTPMethod`, `StatusClass`, `TunnelReason`, `TLSFailure`, `RuleEffect`, `StageStatus`) sang màu, icon và nhãn. View không tự chọn màu. Nhờ vậy không có chỗ nào chỉ có màu mà thiếu nhãn.
- Domain không biết màu. Màu chỉ nằm trong Presentation.
- Asset catalog là resource của package (`.process("Resources")`).
- Inspector cần Domain có kiểu `PipelineStage { kind, scope (kết nối | flow), decision, reasonCode, status, duration, children, logRange }`. Engine phải phát dữ liệu này. Không có nó thì inspector không vẽ được.

## Chưa chắc chắn và cần người dùng chọn

| Mục | Loại | Đề xuất |
| --- | --- | --- |
| Ngôn ngữ UI mặc định: tiếng Việt hay tiếng Anh | Cần chọn | Spec viết tiếng Việt. Dùng String Catalog để có cả hai |
| Accent Mint hay theo accent hệ thống | Cần chọn | Mint khi người dùng chọn "Nhiều màu"; theo hệ thống khi họ chọn màu khác (đúng HIG). Badge kiểu đảo chưa kiểm với accent vàng và graphite |
| Inspector mở mặc định | Cần chọn | Mở từ 1180pt trở lên. Ngược lại người dùng phải tự bật |
| ⌘. cho tạm dừng ghi | Cần chọn | Trùng nghĩa "Hủy" của macOS. Phương án khác: ⌘⇧R |
| Cột Time có thanh waterfall nhỏ hay không | Cần chọn | Spec chọn không, chỉ đổi màu + icon khi > 1 s. Waterfall nằm ở inspector |
| `Table` SwiftUI với 10.000 dòng | Rủi ro cao | Spike đầu M4. Dự phòng `NSTableView` |
| `.accessibilityLabel` cho cả dòng trong `Table` | Chưa kiểm | Có thể phải đặt nhãn trên từng ô hoặc dùng `NSTableView` |
| macOS 14 có Dynamic Type cho app bên thứ ba không | Chưa kiểm | Spec dùng cỡ chữ riêng của app |
| Tỉ lệ tương phản | Ước tính | Tính từ hex. Cần đo lại trên ảnh chụp thật, nhất là sidebar có vibrancy và badge 10pt |
| Tên SF Symbol (`lock.trianglebadge.exclamationmark`, `memorychip`, `tortoise.fill`) | Chưa kiểm | Kiểm trong SF Symbols 5 |
| Tên handler (`SNIReader`, `InterceptorChain`...) | Tạm | Sửa theo tên type trong ProxyEngine |
| Engine phát `reasonCode` và `PipelineStage` | Phụ thuộc | Cần thêm vào contract Domain trước M7 (F23). Nếu chưa có, inspector chỉ hiện được các bước có trace |
| Kích thước và tỉ lệ | Chưa dựng mockup | Kiểm lại khi có prototype SwiftUI |
        Nội dung lấy nguyên từ spec của agent design, chỉ đổi sang dạng trang. Ô màu cạnh mã hex là màu thật của token. Độ tương phản trong spec là ước tính từ mã hex, chưa đo trên màn hình. Chưa có mockup.

---

## Premium pass (2026-11-01)

Nguyên tắc: màu chỉ dành cho trạng thái bất thường và hành động chính. Mint dùng cho dòng chọn, nút chính, rail.

| Mục cũ | Thay bằng |
| --- | --- |
| 1.2 Badge tint cho mọi method | Method là chữ SF Mono 11 Medium `text.secondary`. Chỉ DELETE dùng `error`. URL bar cũng vậy. |
| 1.3 Badge cho mọi nhóm status | 1xx, 2xx, `chờ`, `mở`, `tunnel`, `đã dừng` là chữ `text.secondary`. 3xx, 4xx, 5xx, lỗi, Chặn, Đang dừng, WS giữ badge 16pt. URL bar vẫn dùng badge. |
| 1.1 `bg.surfaceAlt` `#F8F8FA` / `#212127` | `#FAFAFC` / `#202025` |
| 3.3 Cột #, Đường đi, Method, Status, Host, Path, Client, Time, Size | #, Đường đi 40 (header là icon `point.3.connected.trianglepath.dotted`), Method, Status, **URL** (gộp Host + Path, SF Mono 12, cắt giữa; CONNECT là `host:443`, cắt cuối), **Client 128** (icon app 16pt + tên), Ghi chú (ẩn mặc định), Time, Size. Cột URL tự lấp phần còn lại. Bật/tắt cột bằng menu chuột phải trên header. |
| 3.3 Cột Đường đi | Ô trái là TLS: `lock.open` / `lock.fill` `text.tertiary`, lỗi TLS `error`, HTTP để trống. Ô phải là rule: `pencil` (đã sửa), `nosign` (chặn), `pause.fill` (breakpoint), đều `warning`. Tooltip ghi tên rule. |
| 3.3 Lý do "ngoài SSL list" ở cột Path | Chỉ ở tooltip và empty state. Lý do khác vẫn hiện sau `host:443`. Time, Size chưa có dữ liệu là `–`. |
| 3.3 Dòng chọn tràn mép | Vùng chọn `insetBy(6, 1)`, bo 6pt. Badge trên dòng chọn: nền trắng 14%, không viền. |
| 3.4 Chip có viền, chọn là Mint đặc | Chip không viền, chữ `text.secondary`. Chọn: nền `accent.tint`, chữ `accent.text`, có `checkmark`. Giao thức là chip: Tất cả, HTTP, HTTPS, WS. |
| 3.5 Capsule nhiều màu | Chỉ chấm 6pt `success`. Địa chỉ `text.tertiary`. "Bị ghi đè" dùng `warning`. Phiên chỉ đọc ghi "Chỉ đọc · tên file". |
| 3.6 Sidebar | Header viết hoa chữ đầu, 11 Semibold `text.tertiary`. Phiên: Tất cả, Đã ghim. Cần chú ý: Lỗi, Tunnel. Ứng dụng: icon app thật, mở ra thấy domain. Domain: một dòng "Tất cả domain", mặc định thu gọn. |
| 3.7 Header grid có kẻ dòng | Không kẻ dòng, padding dọc 4pt, key `text.tertiary` min 140pt. |
| 2.3 URL bar 36pt | 40pt, padding 16. Nút "Vì sao?" không viền, `accent.text`. Menu chuột phải: Copy cURL, Copy URL, Copy request headers, Copy response body. |
| 2.3 Pane tunnel | Empty state: vòng khoá 52pt, "Response HTTPS đã mã hoá", nút chính "Bật giải mã cho domain này" ⌥↩, link "Bật cho mọi domain của <app>". Bật giải mã chỉ cập nhật pattern, không khởi động lại server. |
| 2.3 Status bar | 11 Regular `text.tertiary`. Trái: "N flow · đã chọn #k" hoặc "đã chọn N". Phải: "Bộ nhớ X / 512 MB". System proxy chỉ hiện khi tắt hoặc bị ghi đè. |
| Lỗi | `proxy_stopped` và `blocked_by_rule` không tính là lỗi. Chặn hiện badge `warning`. |

## Phiên, HAR và copy

- **Ghim, màu, ghi chú.** Menu chuột phải hoặc menu Flow: Ghim (⌘D), Tô màu (Đỏ, Cam, Vàng, Xanh lá, Xanh dương, Tím), Ghi chú… (⌥⌘K). Màu tô 12% lên zebra cộng vạch 2pt ở mép trái. Ghim có `pin.fill` ở cột # và mục "Đã ghim" ở sidebar. Ghi chú hiện ở cột Ghi chú và đầu inspector.
- **Chọn nhiều dòng.** ⌘-click, ⇧-click. Lệnh copy, ghim, tô màu, xuất áp cho cả nhóm.
- **Copy.** Copy cURL (⌘⇧C) chạy lại được: đủ method, header (bỏ hop-by-hop và Content-Length), body bằng `--data-binary $'…'`; body nhị phân ghi ra file tạm và dùng `@file`. ⌘C trên bảng copy URL.
- **File.** Mở phiên… (⌘O), Mở gần đây (8 mục), Lưu phiên… (⌘S), Xuất HAR: Toàn phiên (⌘⇧E), Các dòng đang chọn, Kết quả lọc hiện tại.
- **HAR 1.2.** `content.text` là body đã giải nén (base64 nếu nhị phân). Trường riêng: `_proxyWoman` (reason, failure, failureCode, stages, client, appliedRules, ghim, màu, ghi chú) và `_webSocketMessages` theo cách của Chrome.
- **Phiên chỉ đọc.** Mở HAR ra cửa sổ riêng, không ghi, không có nút ghi/xoá và nút bật giải mã.

## Rules (Công cụ → Rules…, ⌥⌘R)

- Một cửa sổ, nhóm theo Map Local, Map Remote, Chặn, Breakpoint. Mỗi nhóm có toggle cả nhóm và nút thêm. Mỗi dòng: toggle, tên, method + pattern (SF Mono `text.tertiary`), tóm tắt hành động. Kéo thả trong nhóm để đổi ưu tiên. Menu chuột phải: Sửa, Nhân bản, Xoá.
- **Sheet sửa:** tên; wildcard hoặc regex; "khớp cả path con và query"; chip method; ô "Thử URL" báo Khớp / Không khớp / Regex không hợp lệ ngay khi gõ (F31).
  - Map Local: status, header, body nhập tay hoặc chọn file hay thư mục.
  - Map Remote: scheme, host, port, path, query (trống là giữ nguyên), giữ Host.
  - Chặn: trả status hoặc ngắt kết nối.
- **Allow list:** toggle "Chỉ ghi các URL khớp. Phần còn lại vẫn đi qua proxy nhưng không được ghi." và danh sách pattern.
- **Từ flow:** "Map Local từ flow này" (lưu body đã giải nén vào `~/Library/Application Support/Mercury/map-local/`), "Map Remote…", "Breakpoint cho URL này", "Chặn <host>", "Chỉ ghi <host>".
- Lưu ở `~/Library/Application Support/Mercury/rules.json`. Mỗi lần đổi gọi `updateRules`.
- Chip lọc "Đã sửa" trong nhóm Pipeline. Inspector: bước Chuỗi interceptor có chip "Đã sửa" hoặc "Chặn" màu `warning`.

## Breakpoint (F30)

- Rule Breakpoint chọn pha request và/hoặc response.
- Khi có hit: dòng hiện badge "Đang dừng" (`pause.circle.fill`, `warning`) và cửa sổ Breakpoint tự mở (Công cụ → Breakpoint đang dừng…, ⌥⌘B). Nhiều hit thì xếp hàng, đầu cửa sổ ghi "Còn N đang chờ".
- Pha request sửa method, URL, header, body. Pha response sửa status, header, body. Body nhị phân giữ nguyên.
- Nút: "Tiếp tục" (⌘↩, nút chính Mint), "Bỏ qua sửa", "Huỷ request". Đồng hồ đếm ngược 5 phút, dưới 30 giây đổi `warning`. Hết giờ thì đi tiếp không sửa.

## WebSocket (F22)

- Flow WS có badge "WS 101" (`arrow.left.arrow.right`, slate). Cột Size ghi số message. Chip "WS" trong nhóm giao thức.
- Pane Response có tab "Messages" (mặc định với flow WS): ô lọc chữ, segmented Tất cả / ↑ Gửi / ↓ Nhận, số đếm. Mỗi dòng: hướng (↑ `accent.text`, ↓ `success`), loại, giờ `HH:mm:ss.SSS`, kích thước, xem trước. Hiện tối đa 2.000 message mới nhất; model giữ 5.000 mỗi flow.
- Bấm một message: JSON tree nếu là JSON, text nếu là chữ, hex nếu là binary.

## Compose và Gửi lại (F32)

- **Gửi lại** (⌘R, menu Flow và chuột phải): gửi lại request của các dòng đang chọn, không mở cửa sổ. CONNECT không gửi lại được.
- **Soạn từ flow này** và **Soạn request mới** (⌘N) mở cửa sổ Compose:
  - Trái: "Lịch sử phiên" (tối đa 50, mới nhất trên cùng; method, host + path, status hoặc "Lỗi", giờ). Bấm để nạp lại.
  - Phải: method + URL + nút "Gửi" (⌘↩); tab Header (bảng có checkbox bật/tắt, tên, giá trị, nút xoá) và Body (Text / JSON có nút Format / File).
  - Chân: Timeout (giây) và kết quả cuối (status, thời gian, kích thước).
- Request đi bằng `URLSession` trỏ proxy về `127.0.0.1:<cổng app>`, nên đi qua pipeline. Flow mới tự được chọn và cuộn tới.
- HTTPS: delegate của session này tin CA của app bằng anchor riêng. Không đụng Keychain.
- Không theo redirect, không gửi cookie lưu sẵn. Host và Content-Length do hệ thống điền.
- macOS gửi thẳng request tới loopback, không qua proxy. Với `http://localhost` và `http://127.x` thì Compose đổi host thành `localhost.` và báo một dòng `info`. HTTPS tới loopback vẫn đi thẳng.

## So sánh hai flow (F25)

- Chọn đúng 2 dòng, chuột phải "So sánh 2 flow" (⌥⌘D). Dòng số nhỏ hơn ở bên trái.
- Cửa sổ "So sánh": đầu mỗi bên có số, method, status, thời gian, kích thước, URL. Segmented Request / Response, checkbox "Bỏ qua header đổi theo thời gian" (Date, Age, Expires, Last-Modified, X-Request-Id, CF-Ray, traceparent…), tóm tắt "N header khác · M dòng body khác", nút đổi bên.
- Ba phần: Request line hoặc Status line, Header (theo tên, không phân biệt hoa thường), Body (diff theo dòng; JSON được format và sắp key trước).
- Màu: khác ở cả hai bên `warning.tint` + "~"; chỉ có bên trái `error.tint` + "−"; chỉ có bên phải `success.tint` + "+".
- Body tổng trên 256 KB được diff ở nền. Tối đa 20.000 dòng mỗi bên.

## Lọc nâng cao và bộ lọc đã lưu

- Cú pháp mới trong ô tìm (các điều kiện là AND, dùng `"…"` để giữ khoảng trắng):
  - `header:<tên>` hoặc `header:<tên>=<chữ>` (request và response).
  - `body:<chữ>`: tìm trong 16 KB đầu của mỗi body đã giải nén, bỏ qua ảnh, audio, video, font, nhị phân. Chuỗi tính sẵn khi flow vào store.
  - `regex:<pattern>`: khớp URL, không phân biệt hoa thường.
  - `size>10kb`, `size<=1mb` (body response); `duration>500ms`, `duration<2s` (chỉ flow đã xong). Có `> >= < <= =`.
- Điều kiện sai (regex lỗi, `size>abc`) không khớp flow nào và hiện banner `warning` "Không hiểu điều kiện lọc".
- Sidebar có mục "Bộ lọc đã lưu". "Lưu bộ lọc hiện tại…" lưu cả chip và chữ tìm. Chuột phải: Đổi tên, Xoá. Lưu trong UserDefaults.
- Hiệu năng (release, 10.000 flow, p95 mỗi khung hình): đổi chip 12,6 ms; gõ một phím 12,1 ms; áp dụng điều kiện tìm 15,0 ms; áp dụng bộ lọc đã lưu 16,0 ms rồi đồng bộ ô tìm ở khung kế tiếp 7,7 ms.

## HTTP/2

- Cột "HTTP" (ẩn/hiện ở menu header, tên "Giao thức") ghi `h1` hoặc `h2`. Chip `h1` `h2` cạnh nhóm giao thức; cửa sổ hẹp thì nằm trong "Thêm bộ lọc".
- Thanh URL có badge viền `h1`/`h2`. Inspector ghi "Giao thức HTTP/2." trong tóm tắt.
- Flow h2 cùng kết nối: phần Kết nối ghi "Kết nối c-xxxx · HTTP/2 · dùng chung N stream" và "Stream N trên kết nối c-xxxx".
- Raw h2: `:method`, `:path`, `:authority`, `:scheme` theo thứ tự, rồi các header thường. Response: `:status`.
- HAR ghi `httpVersion` thật cho request và response, đọc được cả `h2` của Chrome.

## Mạng (Công cụ → Network Conditions / DNS Spoofing / External Proxy / Reverse Proxy)

- Một cửa sổ "Mạng" có 4 tab. Menu Công cụ mở đúng tab.
- **Network Conditions:** danh sách rule (toggle, tên, phạm vi, tóm tắt tốc độ, badge preset). Sheet: tên, preset (3G, Edge, LTE, 100% Loss hoặc Tuỳ chỉnh), download, upload (0 là không giới hạn), độ trễ, mất gói, áp dụng cho mọi request hoặc URL khớp pattern.
- **DNS Spoofing:** bảng host → IP, có toggle từng dòng.
- **External Proxy:** bật/tắt, HTTP hoặc SOCKS5, host, cổng, tài khoản, mật khẩu, danh sách bỏ qua. Mật khẩu lưu Keychain (generic password, service `dev.mercury.app.external-proxy`), không ghi vào JSON.
- **Reverse Proxy:** bảng cổng nghe → URL đích, tuỳ chọn giữ Host.
- SOCKS5: toggle trong popover của capsule, hiện địa chỉ nghe. Không đặt cổng thì engine nghe ở cổng proxy + 1.
- Badge cạnh capsule (`warning`): tên preset đang throttle ("3G", "3G +1"), "Qua proxy". Bấm badge mở đúng tab.
- Lưu ở `~/Library/Application Support/Mercury/network.json`. Mỗi lần đổi gọi `updateNetworkSettings`. Nạp lại và áp khi khởi động.

## Body viewer (F26)

- Tab Body có menu chọn cách xem: Text, JSON, GraphQL, MessagePack, Protobuf (thô), gRPC, Hex, Ảnh. Mục tự chọn ghi thêm "· tự chọn".
- Tự chọn theo Content-Type: `application/grpc*` → gRPC; `*protobuf*` → Protobuf; `*msgpack*` → MessagePack; JSON có trường `query` là GraphQL, hoặc `application/graphql` → GraphQL.
- GraphQL: tên operation, query đã format (2 khoảng trắng mỗi cấp), Variables dạng JSON. Hỗ trợ batch.
- MessagePack, Protobuf thô (field number, varint, fixed32/64, chuỗi, message lồng, group) và gRPC (frame 5 byte, trailer gRPC-Web, frame nén giải bằng `grpc-encoding`) đều hiện bằng cây giống JSON.
- Body tới 64 KB được giải mã ngay. Lớn hơn thì giải mã ở nền. Cây tối đa 4 MB.

## Thiết bị (Công cụ → Thiết bị…)

- Tab **iOS Simulator**: "Simulator dùng proxy của Mac, nên chỉ cần bật system proxy." Có thẻ trạng thái system proxy và nút bật. Danh sách simulator đang chạy lấy từ `xcrun simctl list devices booted -j`. Mỗi dòng có nút "Cài CA vào Simulator", chạy `xcrun simctl keychain <udid> add-root-cert <ca.pem>`, rồi hiện "Đã cài CA" hoặc "Lỗi".
- Tab **iPhone / iPad** và **Android**:
  - Thẻ "Cho phép thiết bị ngoài": toggle, "Hỏi khi có thiết bị mới", danh sách IP/CIDR được phép.
  - IP LAN của Mac, cổng, mã QR tới `http://mercury.cert/`.
  - Các bước đặt proxy rồi cài CA. Android ghi thêm phần `network_security_config`.
- Thiết bị mới xin kết nối: banner `info` trên bảng "Thiết bị <ip> muốn kết nối" với nút Từ chối / Cho phép. Cho phép thì thêm IP vào danh sách. Lưu ở `~/Library/Application Support/Mercury/remote-access.json`.
- Flow từ thiết bị ngoài: cột Client "Thiết bị <ip>" kèm icon `iphone`. Sidebar Ứng dụng gom theo IP. `remote_not_allowed` hiện badge `warning` "Chưa cho phép", không tính là lỗi.

## Script (F37)

- Cửa sổ Rules có nhóm Script: toggle, tên, pattern, các hàm có trong script. Chuột phải bảng flow có "Script cho URL này".
- Sheet sửa: phần khớp request giống Breakpoint. Editor JavaScript font mono có tô màu từ khoá, chuỗi, comment, số (NSTextView, không dùng thư viện ngoài). Có nút "Dùng mẫu". Mẫu gồm `onRequest(context, request)` và `onResponse(context, request, response)`, kèm ví dụ thêm/xoá header và sửa body JSON.
- "Chạy thử" ở dưới editor: chạy script trên flow đang chọn trong bảng chính (bỏ qua CONNECT) bằng `runScript`. Không có flow thì nút bị tắt, kèm gợi ý. Kết quả: tóm tắt thay đổi, các phần đổi (request line, header, body, status) dạng diff trước/sau chỉ gồm dòng khác, log, lỗi màu `warning`.
- Pane Response có tab "Script log" khi flow có `scriptLogs` hoặc lỗi script. Dòng bắt đầu bằng error/warn tô `warning`. `script_error` hiện badge `warning` "Script lỗi", không tính là lỗi đỏ.

## Thử URL trong sheet rule

- Một ô nhập duy nhất, placeholder `text.tertiary`, URL đang thử nằm trong ô. Ngay dưới là "Khớp" (`success`), "Không khớp" hoặc lỗi regex.
- Rule mới và rule đang sửa tự điền URL của flow đang chọn (bỏ qua dòng CONNECT).

## Copy dưới dạng code

- Menu "Copy dưới dạng…" ở chuột phải bảng, thanh URL và menu Flow: Swift (URLSession), Python (requests), JavaScript (fetch), Kotlin (OkHttp), Go (net/http), HTTPie.
- Giữ method, URL, header (bỏ hop-by-hop, Host, Content-Length), body. Body nhị phân chuyển base64 và báo "Body nhị phân, đã chuyển sang base64 trong code.". Python và JS gộp header trùng tên bằng ", " (Cookie bằng "; ").

## Android Emulator

- Tab Android có phần "Android Emulator" ở trên, hướng dẫn thiết bị thật qua Wi-Fi ở dưới.
- Liệt kê bằng `adb devices`. Mỗi emulator có nút "Đặt proxy cho emulator" (`adb -s <id> shell settings put global http_proxy 10.0.2.2:<port>`) và "Gỡ proxy" (`… http_proxy :0`). Thiết bị thật hoặc chưa authorized thì nút bị tắt.
- Có lệnh `adb push` để chép CA, các bước cài CA, và đoạn `network_security_config` cho Android 7+, kèm nút Copy.
- Không tìm thấy adb thì hiện cách cài: `brew install --cask android-platform-tools` hoặc qua Android Studio SDK Manager.

## Nạp lại cấu hình từ file

- App theo dõi `rules.json` và `network.json` (DispatchSource trên thư mục và file, gộp sự kiện 150 ms). File đổi từ bên ngoài (ví dụ `mercury`) thì nạp lại, gọi `updateRules` / `updateNetworkSettings`, và báo "Đã nạp lại rules từ file" hoặc "Đã nạp lại cấu hình mạng từ file".
- Chống vòng lặp: chỉ nạp khi nội dung khác trạng thái đang có. File do chính app ghi luôn trùng trạng thái nên bị bỏ qua. Mật khẩu proxy ngoài giữ nguyên từ Keychain.
- File hỏng thì báo "rules.json đổi nhưng không đọc được: …", giữ cấu hình cũ.

## Hướng dẫn lần đầu (thay cho 4.1)

- Khi chưa có flow nào và chưa xong 3 bước, vùng bảng hiện thẻ "Bắt đầu với Mercury" có rail 3 bước và bộ đếm "n/3":
  1. Tạo và tin Root CA, nút "Tin Root CA…".
  2. Bật system proxy, nút "Bật system proxy" (bị ghi đè thì "Lấy lại").
  3. Gửi request đầu tiên: nút "Mở http://mercury.cert/" và lệnh curl có Copy.
- Biểu tượng mỗi bước: xong là `checkmark.circle.fill` `success` + "Xong"; bước đang làm là `circle.circle` `accent`; chưa tới là `circle`; bị chặn là `exclamationmark.circle.fill` `warning`, kèm lý do.
- Checkbox "Không hiện lại". Menu Help → "Hướng dẫn bắt đầu" mở lại thẻ dạng sheet.

## Vòng chất lượng: tiếp cận, bàn phím, hiệu năng

### Khả năng tiếp cận (bổ sung mục 6)

- Mọi nút chỉ có icon có `accessibilityLabel` tiếng Việt. Test `iconOnlyButtonsHaveVietnameseLabels` quét mã nguồn, test `mainWindowExposesNoUnlabeledContentButtons` duyệt cây accessibility của cửa sổ chính offscreen.
- Bảng có label "Danh sách flow". Mỗi dòng đọc gộp: "Flow 13, POST, api.acme.dev, đường dẫn /v1/orders?source=web, trạng thái 201, Created, 240 ms, từ Brave Browser, đánh dấu Đỏ".
- Badge không chỉ dùng màu: status lỗi có icon riêng, toggle nhóm "một phần" có gạch ngang, badge mạng có icon + chữ.
- Increase Contrast: chữ phụ, viền, accent và màu trạng thái có biến thể độ tương phản cao (`accessibilityHighContrastAqua/DarkAqua`).
- Reduce Motion: app không tự thêm animation; chèn dòng, cuộn và đổi lọc đều không animate.

### Phím tắt (cửa sổ chính)

| Phím | Lệnh | Nơi khai báo |
|---|---|---|
| ⌘N | Soạn request mới | File |
| ⌘O | Mở phiên… | File |
| ⌘S | Lưu phiên… | File |
| ⌘⇧E | Xuất HAR toàn phiên | File → Xuất HAR |
| ⌘F | Tìm flow (focus ô tìm) | Edit |
| ⌥⌘R | Rules… | Công cụ |
| ⌥⌘B | Breakpoint đang dừng… | Công cụ |
| ⌘⇧C | Copy cURL | Flow |
| ⌘R | Gửi lại | Flow |
| ⌥⌘D | So sánh 2 flow | Flow |
| ⌘D | Ghim / Bỏ ghim | Flow |
| ⌥⌘K | Ghi chú… | Flow |
| ⌘⇧R | Tạm dừng / tiếp tục ghi | Toolbar |
| ⌘⇧⌫ | Xoá phiên | Toolbar |
| ⌥⌘I | Hiện / ẩn inspector | Toolbar |
| ⌘I | Xem đường đi của flow | Thanh URL |
| ⌘J | Cuộn xuống flow mới | Bảng |
| ⌥↩ | Bật giải mã cho domain | Tunnel empty state |
| Esc | Bỏ chọn dòng (bảng có focus), Xoá lọc (khi không dòng nào khớp) | Bảng |
| Tab / ⇧Tab | Sidebar → Bảng → Chi tiết → Inspector | Cửa sổ chính |
| ↑ ↓ | Đổi mục sidebar khi sidebar có focus | Sidebar |

Không có phím trùng. Test `menuShortcutsAreUnique` kiểm tra lại mỗi lần build. Trong sheet thì ↩ là nút chính, Esc là Huỷ. Trong Compose và Breakpoint thì ⌘↩ là Gửi / Tiếp tục.

### Hiệu năng và bộ nhớ (release, 10.000 flow)

- p95 mỗi khung: lô 100 flow mới + bảng 8,4 ms; đổi chip lọc 13,6 ms; áp điều kiện tìm 10–15,8 ms; áp bộ lọc đã lưu 10,5 ms; chọn dòng mở chi tiết 6,7 ms; mở tab Body với JSON 1 MB 18 ms (parse 6 ms, cây JSON tạo con khi mở).
- Bảng luôn được giữ lại khi không dòng nào khớp; empty state đè lên trên, không dựng lại NSTableView.
- Bộ nhớ: giới hạn 512 MB tính trên ước lượng cả flow (body theo `malloc_good_size`, header, stages, chuỗi tìm kiếm, log script, message WS, 1 KB cho record).
- Body trên 64 KB (request, response, payload WebSocket) được ghi ra `~/Library/Caches/Mercury/bodies/<phiên>/<flowID>-req|res|ws-<id>` trên luồng nền, rồi thay bằng `Data(contentsOf:options: .alwaysMapped)`, nằm ngoài heap. Trong lúc chờ ghi, record giữ bản trong RAM. Kết quả được gộp mỗi 50 ms trên main actor, nên UI luôn đọc một bản record nhất quán. Body đã spool chỉ tính 1/64 vào giới hạn 512 MB. Dung lượng spool trên đĩa có giới hạn riêng 2 GB, vượt thì xoá flow cũ nhất.
- Xoá flow (giới hạn, xoá phiên, cập nhật flow) thì xoá file tương ứng. Lúc khởi động dọn sạch thư mục spool. Cửa sổ phiên chỉ đọc có thư mục riêng, đóng cửa sổ thì xoá. HAR, cURL, Compose, So sánh, Map Local đọc body qua `record.fullFlow` / `record.responseBody`.
- Không còn bước xoá thêm flow theo footprint. Sau mỗi lần xoá trên 50 MB hoặc 5% số flow vẫn gọi `malloc_zone_pressure_relief`. Cache icon giới hạn 256 mục; message WS của flow đã xoá được dọn.
- Chuỗi tìm kiếm của body lớn (tổng trên 8 KB) được tính trên luồng nền và gộp vào record mỗi 50 ms. Trong lúc chưa có, điều kiện `body:` tính tạm cho riêng flow đó, nên kết quả lọc không đổi khi chuỗi tới. Lô 100 flow body 100 KB: main p95 32–40 ms → 2,9 ms; bước gộp spool + chuỗi p95 5 ms.
- Đo với 10.000 flow body 100 KB (5 lần): store giữ đủ 10.000 flow, spool 977 MB trên đĩa, ước lượng heap 224 MB, footprint 343–412 MB (trước: 680–860 MB và chỉ giữ 4.516 flow). Mở body 1 MB đã spool: p95 34 ms.

## Mercury theme + HIG pass (2026-12-02)

Thay cho các chỗ tương ứng ở trên.

| Mục | Quy tắc |
| --- | --- |
| Màu | Nền và chữ ngả xám đá phiến theo icon Mercury. Accent là Mint. Giá trị ở bảng 1.1. Tint ở Dark tính lại theo `bg.surface` mới. |
| Tương phản | Chữ trên nền đạt ít nhất 4,5:1. `text.onAccent` trên `accent.fill`: 6,5. Badge đảo trên dòng chọn: 4,8. |
| Spacing | Chỉ dùng `PWSpace`: 2, 4, 8, 12, 16, 24. Không viết số lẻ 1, 3, 5, 6, 7 cho `padding` và `spacing`. Ngoại lệ: thụt lề canh theo icon (26, 34) và nét vẽ. |
| Cỡ chữ | Chữ nhỏ nhất 10pt. Cỡ 8 và 9 chỉ dùng cho SF Symbol. |
| Cỡ control | Mặc định `regular`. `small` cho banner, popover, dòng trong danh sách. `mini` chỉ cho `ProgressView` nằm trong badge hoặc capsule. Switch không dùng `mini`. |
| Nút chính | Mỗi vùng một nút `borderedProminent`. Sheet dùng `keyboardShortcut(.defaultAction)`, nút Huỷ đứng trước. Không tự vẽ nền cho nút. |
| Nút huỷ diệt | `role: .destructive`. Ở Breakpoint, "Huỷ request" đứng bên trái, tách khỏi "Bỏ qua sửa" và "Tiếp tục". |
| Nút chỉ có icon | Dùng `IconButton`: `borderless`, vùng bấm 24×24, luôn có tooltip và nhãn accessibility. |
| Nút dạng chữ | `borderless`, chữ `accent.text`. Phím tắt ghi ở tooltip, không ghi trong nhãn nút. |
| "N flow mới" | `borderedProminent`, `buttonBorderShape(.capsule)`. |
| Tint | Mọi cửa sổ đặt `.tint(PWColor.accent)` ở gốc. Không đặt tint riêng cho từng nút. |
