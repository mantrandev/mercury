# Báo cáo hồi quy cuối cùng của engine (commit 8144397)

Ngày: 2026-11-02. Snapshot sạch `/tmp/pw-snap-final`, tạo bằng `git archive` từ commit `8144397` (HEAD). Binary: `/tmp/pw-snap-final/.build/out/Products/Debug/pw-cli`. Chỉ dùng cổng 9092–9098 và chỉ kill PID do tôi khởi động. Script thử nằm ở `/tmp/pw-test/`, ngoài repo: `soak.py`, `fstart.sh`, `ws-live.py`, `wsclient.py`, `srv2.py`, `streamsrv.py`, `wsecho.py`.

Ký hiệu nguồn:
- **[Chạy]**: đã chạy thật bằng curl, script hoặc probe.
- **[Đọc code]**: suy ra từ code, chưa chạy.

## Kết luận

**Đạt.**
- Mọi lỗi Cao và Trung bình đã báo ở W5, W6, W7 đều đã sửa và kiểm lại bằng chạy thật.
- Soak 10 phút với khoảng 35.900 request hỗn hợp: 0 lỗi ngoài dự kiến, không crash, fd/RSS/CPU không tăng tuyến tính, không có crash report mới.
- Có 1 phát hiện mới mức Trung bình (N1) và 2 test flaky.

**Build và test:**
- `swift build --product pw-cli`: thành công.
- `swift test --filter "ProxyEngineTests|CertificatesTests|DomainTests"`: **160/161 pass**. Gồm 131 test trong 26 suite, 22 test trong 6 suite, và 8 test trong 1 suite.
- Test fail là `ScriptTests.infiniteLoopTimesOutAndProxyStaysHealthy`: đo được 2,53 giây, vượt ngưỡng 2,5 giây. Chạy lại riêng 3 lần đều pass (2,15–2,25 giây), nên đây là test flaky do máy tải nặng.
- Log test có 13.727 dòng `NIO API misuse: EmbeddedEventLoop is not thread-safe`. Mã nguồn không còn dùng `EmbeddedChannel`; các dòng này đến từ `EmbeddedChannel` trong test (`WebSocketTests`, `H2LeakTests`, `W6RegressionTests`). NIO ghi chú lỗi này "sẽ thành crash bắt buộc ở bản sau", nên nên sửa test.
- Domain chỉ có `import Foundation` (18 file). Không có comment Swift.

## 1. Kiểm lại lỗi đã báo [Chạy]

| Lỗi | Cách kiểm | Kết quả |
|---|---|---|
| **W7 C1**: crash sau khoảng 4.700 kết nối | 10 luồng × 2.000 kết nối qua `pw-cli --port 9092` (cấu hình mặc định) | **Đã sửa.** Accept đủ 20.000 kết nối và **không crash**. 16.279 request ra 200; khoảng 3.700 request cuối ra 502 `errno 49`, vì máy hết cổng ephemeral (24.424 socket `TIME_WAIT`, giới hạn của bài test chứ không phải lỗi proxy). Sau khi `TIME_WAIT` hết, proxy trả 200 bình thường và không còn socket rò. Không có crash report mới |
| **W7 T1**: script treo chặn script khác | 5 request song song vào rule `loop` | **Đã sửa.** Request tới rule khác (`count`) xong trong 4 ms, khi chạy cùng 2 rule đang lặp là 9,6 ms. Các request cùng rule `loop` vẫn chạy lần lượt (1,07 / 2,14 / … / 5,34 giây), vì mỗi rule có một `JSContext` riêng chạy tuần tự |
| **W7 T2**: `Set-Cookie` bị gộp | Script thêm header vào response có 2 `Set-Cookie` (một cái chứa `Expires` có dấu phẩy) | **Đã sửa.** Client nhận 2 dòng riêng: `set-cookie: a=1` và `set-cookie: b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT` |
| **W6 C2**: SOCKS rò fd | 15 kết nối đóng trước khi bắt tay xong | **Đã sửa.** Còn 0 `CLOSE_WAIT`. Kết nối SOCKS im lặng bị đóng sau 10,0 giây |
| **W6 T1**: throttle upload bỏ qua body nhỏ | Upload 200 KB và 600 KB qua profile 3G | **Đã sửa.** Mất 4,95 và 14,65 giây, mong đợi 4,8 và 14,5 giây |
| **W6 T2**: throttle theo URL không áp cho MITM | `--throttle '1000:1000:0:0@https://speed.cloudflare.com/__down*'`, tải 500 KB | **Đã sửa.** h1 mất 4,24 giây, h2 mất 4,22 giây (mong đợi khoảng 4 giây). Path không khớp mất 0,13 giây |
| **W6 T3**: băng thông không chia giữa các kết nối | 4 lượt tải 300 KB song song qua 3G | **Đã sửa.** Tổng thời gian 12,4 giây, khớp với băng thông dùng chung. Hành vi mới: các kết nối hoàn tất lần lượt ở 3,2 / 6,3 / 9,3 / 12,4 giây (xếp hàng theo thứ tự, không chia đều), xem L-a |
| **W6 T4**: HTTP thường qua SOCKS hỏng khi bật `--ssl-all` | `curl --socks5-hostname` tới `http://127.0.0.1:9098` và `http://example.com` | **Đã sửa.** Cả hai ra 200, nhờ `TLSRecordSniffer` |
| **W6 T5**: reverse proxy trỏ về chính nó lặp vô hạn | `--reverse 9093=http://127.0.0.1:9093` | **Đã sửa.** Trả `508` `reverse proxy trỏ về chính nó (reverse_proxy_loop)` trong 12 ms. Chỉ 2 fd, CPU 1,5% |
| **W5**: rò socket của kết nối h2 | 10 lần `curl --http2` tới google qua `--ssl-all` | **Đã sửa.** Sau 3 giây còn 0 socket ngoài LISTEN |

## 2. Smoke từng tính năng [Chạy, trừ ghi chú]

| Tính năng | Case | Kết quả |
|---|---|---|
| HTTP | GET qua proxy | 200 |
| Tunnel | TLS local, instance không có SSL list | 200 |
| MITM h1 | `example.com` | `1.1 200` |
| MITM h2 | `www.google.com` | `2 200` |
| SSE | local `/sse` | event đầu tới sau 0,00 giây |
| SSE thật | `stream.wikimedia.org` (MITM) | có `event: message` |
| WebSocket `ws://` local | text, binary, ping/pong, phân mảnh, 5 MB, close | đều đúng |
| WebSocket `wss://echo.websocket.org` (MITM) | issuer `proxy_woman Root CA` | echo `smoke` đúng |
| Map Local | `bodyText` | 200 `smoke-mock` |
| Map Remote | `remote.smoke` → 127.0.0.1:9098 | 200 |
| Block | `returnStatus 451` | 451 |
| Allow list | `/allowed/1` và `/other` | cả hai 200; chỉ ghi flow cho `/allowed/1` |
| Breakpoint | CLI | CLI in cảnh báo rồi cho request đi tiếp (200). Phần sửa request/response, timeout, đồng thời, MITM, h2 đã kiểm qua `BreakpointTests` và `rulesAndBreakpointsApplyToHTTP2Streams` (đều pass) |
| Script | sửa URL | upstream nhận `/scripted-ok` |
| Throttle | xem mục 1 | đạt |
| DNS | `--dns smoke.test=127.0.0.1` cùng `--upstream-proxy` | xem N1. Phần DNS đơn lẻ đã kiểm ở W6 |
| Proxy ngoài | `--upstream-proxy http://127.0.0.1:9094` cho `https://example.com` | 200, CONNECT đi qua proxy ngoài |
| SOCKS | HTTP | 200 |
| SOCKS | HTTPS đã giải mã | 200 |
| Reverse | `9093` → `http://127.0.0.1:9098` | 200 |
| Remote | `--remote`, gọi qua IP LAN `172.16.10.109` | proxy 200 |
| Remote | `/pw-cert` qua IP LAN | 200 |
| Trang cert | `http://pw.cert/ca.crt` | 200 `application/x-x509-ca-cert` |

## 3. Soak 10 phút [Chạy]

**Cấu hình:** `pw-cli start --port 9092 --ssl-all --rules rules-soak.json`. File rules có Map Local, Block, script cho request và response (HTTP), và script cho response HTTPS của `example.com`.

Traffic do `soak.py` sinh ra chạy song song, liên tục:
- h1 thường (3 luồng)
- tải 2 MB
- Map Local
- Block
- script
- MITM h1 tới `example.com`
- MITM h2 tới `google` và `cloudflare`
- WebSocket (mỗi phiên 20 message)
- SSE
- CONNECT tới server cert tự ký (mong đợi 502, để chạy đường MITM lỗi)

Lý do có dòng cuối: với `--ssl-all`, mọi CONNECT đều đi qua MITM, nên không có traffic tunnel thô trong soak. Tunnel thô đã kiểm riêng ở mục 2.

| Phút | fd (tcp) | RSS | Footprint | CPU | Request tích luỹ | Lỗi ngoài dự kiến |
|---|---|---|---|---|---|---|
| 0 | 35 (7) | 28 MB | 14 MB | 0% | 12 | 0 |
| 1 | 27 (1) | 41 MB | 20 MB | 29,6% | 3.595 | 0 |
| 2 | 28 (2) | 38 MB | 20 MB | 26,8% | 7.209 | 0 |
| 3 | 27 (1) | 42 MB | 21 MB | 25,9% | 10.856 | 0 |
| 4 | 31 (5) | 42 MB | 20 MB | 25,9% | 14.521 | 0 |
| 5 | 29 (3) | 41 MB | 21 MB | 22,1% | 18.026 | 0 |
| 6 | 31 (5) | 39 MB | 21 MB | 25,4% | 21.685 | 0 |
| 7 | 33 (7) | 40 MB | 21 MB | 20,5% | 25.329 | 0 |
| 8 | 31 (5) | 45 MB | 23 MB | 22,1% | 28.809 | 0 |
| 9 | 31 (5) | 42 MB | 20 MB | 22,0% | 32.502 | 0 |
| 10 | 29 (3) | 37 MB | 21 MB | 0,9% | 35.864 | 0 |
| +5 giây idle | 27 (1) | 21 MB | 18 MB | 0% | 35.865 | 0 |
| +60 giây idle | 27 (0 socket ngoài LISTEN) | — | 18 MB | — | — | — |

Số request đạt theo loại: h1 26.120, tải 2 MB 1.150, Map Local 1.877, Block 1.880, script 2.724, WebSocket 1.165 phiên, MITM h1 281, MITM h2 google 182, MITM h2 cloudflare 90, SSE 100, CONNECT tới cert tự ký 296 (đều ra 502 như mong đợi). Không có lỗi nào ngoài dự kiến.

Flow có lỗi chỉ gồm `blocked_by_rule` (1.880) và `upstream_cert_self_signed` (296), đều là mong đợi. Không có crash report `pw-cli` mới: hai report gần nhất là 11:42 và 11:43, từ đợt W7.

## Phát hiện mới

### Trung bình

#### N1. CONNECT chở dữ liệu không phải TLS bị hỏng khi host khớp SSL list [Chạy]

**Vị trí:** `Sources/ProxyEngine/HTTPProxyHandler+Connect.swift:226-240`. Bộ dò `TLSRecordSniffer` chỉ được gắn khi `socksMode`. Bản sửa T4 của W6 chỉ áp cho SOCKS, chưa áp cho HTTP CONNECT.

**Tái hiện và thực tế:**

| Case | Instance `--ssl-all` | Instance không có SSL list |
|---|---|---|
| `ws://` kiểu trình duyệt: `CONNECT 127.0.0.1:9096`, rồi gửi handshake WebSocket dạng chữ | CONNECT trả 200, sau đó kết nối **bị đóng** | `101 Switching Protocols` |
| `curl -p` (`--proxytunnel`) tới `http://127.0.0.1:9098/` | exit 52, flow ghi `client không nói TLS (http_request)` | 200 |
| HTTP thường đi qua một `pw-cli` khác bật `--ssl-all` làm proxy ngoài (`pw-cli` luôn dùng CONNECT với proxy ngoài) | 502 `closed_before_response` | — |

**Ảnh hưởng:** Chrome và Safari đi `ws://` qua HTTP proxy bằng CONNECT tới cổng 80. Khi người dùng bật SSL Proxying cho host đó, hoặc bật "SSL cho mọi host", mọi WebSocket không mã hoá của host đó sẽ hỏng.

**Hướng sửa:** gắn `TLSRecordSniffer` cho cả CONNECT thường, giống nhánh SOCKS.

### Thấp

| # | Nguồn | Mô tả |
|---|---|---|
| L-a | [Chạy] | Bucket băng thông chung phục vụ theo thứ tự đến trước, không chia đều. Kết nối đến sau phải chờ kết nối trước xong (4 lượt tải hoàn tất lần lượt sau 3, 6, 9, 12 giây) |
| L-b | [Chạy] | Hai test flaky: `ScriptTests.infiniteLoopTimesOutAndProxyStaysHealthy` (ngưỡng 2,5 giây quá sát) và `NetworkFeatureTests.downloadAndUploadThroughputMatchProfile` (fail ở W7) |
| L-c | [Chạy] | 13.727 cảnh báo `EmbeddedEventLoop is not thread-safe` từ test. NIO cho biết sẽ thành crash ở bản sau |

## Chưa kiểm được

- Soak không có traffic tunnel thô, vì `--ssl-all` đưa mọi CONNECT vào MITM. Tunnel đã kiểm riêng.
- Breakpoint chưa kiểm tương tác qua CLI (CLI chỉ tự cho đi tiếp). Đã dựa vào test.
- Remote từ một thiết bị thật khác máy.
- Chưa chạy 20.000 kết nối liền mạch vì máy hết cổng ephemeral sau khoảng 16.000 request. Tuy vậy proxy đã accept đủ 20.000 kết nối, nên phần chống crash đã được kiểm.

## Dọn dẹp

- Chỉ kill các PID ghi trong `/tmp/pw-test/fin.pids`: các instance `pw-cli`, `srv2.py`, `streamsrv.py`, `wsecho.py`.
- `lsof -nP -iTCP:9092-9098 -sTCP:LISTEN` trả kết quả rỗng.
