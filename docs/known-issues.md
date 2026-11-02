# Known issues

## 1. TSan báo data race ở `UnsafeContinuation.resume` (Swift runtime). Đã tránh được trong code của proxy_woman

**Kết luận:** cảnh báo đến từ `withUnsafeContinuation` của Swift runtime khi chạy với TSan. Tái hiện được bằng Swift thuần (xem bên dưới). Đã tránh bằng cách không await qua continuation unsafe:

- Code của proxy_woman không gọi trực tiếp `withUnsafeContinuation` hay `withUnsafeThrowingContinuation`.
- Các API async của SwiftNIO (`EventLoopFuture.get()`, `Channel.close()`, `Channel.writeAndFlush(_:)` bản async) dùng continuation unsafe bên trong. Engine và test của engine không gọi chúng nữa. Thay vào đó gọi bản trả về future, rồi await qua `checkedValue()` (engine) hoặc `checkedGet()` (test). Hai hàm này dùng `withCheckedThrowingContinuation`, nên còn bắt được lỗi resume hai lần.
- Sau khi đổi: `swift test --sanitize=thread` cho toàn repo, chạy 3 lần, ra **0 cảnh báo**.
- Quy tắc cho code mới: không dùng `.get()` hay các bản async của `close`, `writeAndFlush`, `bind`, `connect` trên `Channel` / `EventLoopFuture`. Dùng `future.checkedValue()`.

Phần dưới ghi lại phân tích gốc. Đọc khi TSan lại báo cảnh báo dạng này, ví dụ do code mới lỡ dùng `.get()`.

**Dấu hiệu nhận biết.** Cảnh báo luôn có dạng sau:

- Phía đọc: `UnsafeContinuation.resume(returning:)`, chạy trên luồng của event loop NIO (gọi từ `EventLoopFuture.get()`, `AsyncAwaitSupport.swift:97`).
- Phía ghi: một hàm async bất kỳ chạy tiếp sau `await` trên cùng task. Đã gặp ở `NIOProxyServer.reconcileListeners()`, `openRaw(...)` trong test, `ChannelOutboundInvoker.close(mode:)` của NIO, và `withUnsafeThrowingContinuation`.
- Vùng nhớ: một heap block 1016 hoặc 3120 byte do `swift::runJobInEstablishedExecutorContext` cấp phát. Đây là slab chứa async frame của task, không phải biến hay state nào của proxy_woman.

```
NIO thread                         task (GCD thread)
    |                                    |
    | resume(returning:) đọc frame cũ    |
    |----------------------------------->| task chạy tiếp
    |                                    | frame mới dùng lại cùng vùng nhớ, ghi vào
    |                                    | => TSan không thấy quan hệ happens-before
```

**Đã kiểm:**

| Lần chạy | Kết quả |
|---|---|
| `swift test --sanitize=thread --filter ProxyEngineTests`, 5 lần | 4/5 lần có 1 cảnh báo, ở 4 vị trí ghi khác nhau, cùng một phía đọc |
| Repro dùng SwiftNIO, không có code của app | 5/5 lần có cảnh báo, cùng stack |
| Repro Swift thuần với `withUnsafeContinuation` | 3/3 lần có cảnh báo |
| Repro Swift thuần với `withCheckedContinuation` | 0/3 lần |

Môi trường: Apple Swift 6.4.2 (swiftlang-6.4.2.1.9), macOS arm64.

**Repro tối giản.** Đây là một package riêng, không nằm trong repo.

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "tsan-repro2",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "Repro2")]
)
```

`Sources/Repro2/main.swift`:

```swift
import Dispatch

@inline(never)
func touchFrame(_ seed: Int) async -> Int {
    var values = [Int](repeating: seed, count: 4)
    await Task.yield()
    values[0] &+= seed
    return values.reduce(0, &+)
}

let queues = (0..<4).map { DispatchQueue(label: "resume.\($0)") }
let unsafe = CommandLine.arguments.contains("--unsafe")
await withTaskGroup(of: Int.self) { tasks in
    for worker in 0..<8 {
        tasks.addTask {
            var total = 0
            for index in 0..<20_000 {
                let queue = queues[index % queues.count]
                if unsafe {
                    total &+= await withUnsafeContinuation { continuation in
                        queue.async { continuation.resume(returning: index) }
                    }
                } else {
                    total &+= await withCheckedContinuation { continuation in
                        queue.async { continuation.resume(returning: index) }
                    }
                }
                total &+= await touchFrame(worker)
            }
            return total
        }
    }
    for await _ in tasks {}
}
print("done")
```

Chạy:

```
swift build --sanitize=thread --scratch-path /tmp/tsan-repro2-build
TSAN_OPTIONS=halt_on_error=0 /tmp/tsan-repro2-build/debug/Repro2 --unsafe    # có cảnh báo
TSAN_OPTIONS=halt_on_error=0 /tmp/tsan-repro2-build/debug/Repro2 --checked   # không có cảnh báo
```

**Cách xử lý:**

- Một cảnh báo TSan khớp đúng cả ba dấu hiệu trên thì bỏ qua.
- Cảnh báo nào có phía đọc hoặc phía ghi khác thì vẫn phải điều tra như một race thật.
- Không đổi `EventLoopFuture.get()` của SwiftNIO sang continuation khác chỉ để làm TSan im.

## 2. Mô phỏng mất gói chỉ là trễ, không làm mất gói TCP thật

**Kết luận:** proxy_woman chạy ở tầng ứng dụng, phía trên socket TCP. Ở tầng này chỉ có thể làm dữ liệu đến muộn hoặc ngắt kết nối. Không thể làm mất gói TCP thật. Vì vậy `packetLossPercent` không làm giảm throughput như mất gói thật trên mạng.

**Hành vi hiện tại** (`ThrottleHandler` cho tunnel và WebSocket, `BodyPacer` cho HTTP và HTTPS đã giải mã):

| `packetLossPercent` | Hành vi |
|---|---|
| 0 | Chỉ giới hạn băng thông và cộng độ trễ |
| 1–99 | Mỗi mẩu dữ liệu (4 KB với tunnel, 16 KB với HTTP) có xác suất p% bị trễ thêm `max(200 ms, 2 × latency)`, giống thời gian gửi lại. Dữ liệu không bao giờ bị mất. Bucket băng thông vẫn chạy tiếp trong lúc trễ, nên tổng thời gian gần như không đổi. Tester đo: 10% loss ở 1000 kbps, 625 KB vẫn mất 5,0–5,2 s, bằng lúc không loss |
| 100 | "Lỗ đen": proxy giữ dữ liệu, không bao giờ chuyển đi và ngừng đọc thêm. Request HTTP không tới server, response không tới client. Tunnel bị treo. Kết nối chỉ kết thúc khi client hoặc server tự timeout |

**Vì sao không làm giống thật được.** Khi mất gói thật, TCP gửi lại gói và giảm cửa sổ congestion, nên throughput tụt mạnh. Proxy nhận và gửi dữ liệu qua socket mà kernel đã đảm bảo toàn vẹn. Proxy không thấy và không điều khiển được việc gửi lại hay cửa sổ congestion.

**Muốn mất gói thật:** dùng công cụ ở tầng kernel, ví dụ Network Link Conditioner (Xcode Additional Tools) hoặc `dnctl` / `pfctl` (dummynet). Các công cụ này cần quyền admin và tác động lên toàn máy.

## 3. Bucket băng thông chia theo thứ tự đến (FIFO), không chia đều theo kết nối

**Kết luận:** mỗi profile mạng là một token bucket dùng chung cho mọi kết nối khớp. Tổng băng thông đúng bằng profile. Nhưng bucket cấp lượt theo thứ tự đến, không xoay vòng giữa các kết nối. Một kết nối đọc nhanh có thể giữ trước một phần băng thông, và kết nối khác phải chờ.

**Hành vi hiện tại:**

- Mỗi mẩu dữ liệu (4 KB với tunnel, 16 KB với HTTP) đặt chỗ trên bucket ngay khi proxy đọc được nó. Thời điểm giao của mẩu đó là lúc phần đặt chỗ kết thúc.
- Mỗi kết nối giữ tối đa khoảng 256 KB chờ giao. Quá mức này thì proxy ngừng đọc thêm từ kết nối đó (có backpressure).
- Vì vậy một kết nối mới có thể phải chờ tối đa khoảng `256 KB × số kết nối đang bận / tốc độ` rồi mới có byte đầu tiên. Ví dụ với profile 3G (780 kbps) và 2 kết nối bận, kết nối thứ ba chờ khoảng 5 giây.
- Tổng thời gian tải của nhiều kết nối song song vẫn đúng. Riêng TTFB của kết nối đến sau thì cao hơn khi so với mạng thật, nơi TCP chia băng thông gần đều cho các kết nối.

**Muốn sửa:** cần một bộ lập lịch round-robin theo kết nối thay cho việc đặt chỗ ngay. Mỗi lượt cấp một mẩu nhỏ cho từng kết nối đang chờ. Việc này đổi luồng dữ liệu của cả `ThrottleHandler` lẫn `BodyPacer`, nên chưa làm.
