import AppKit
import Darwin
import Domain
import Foundation
@testable import Presentation
import SwiftUI
import Testing

@MainActor
struct PerfTests {
    nonisolated private static let enabled = ProcessInfo.processInfo.environment["MERCURY_PERF"] != nil

    private func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }

    private func batch(_ index: Int, size: Int) -> [FlowEvent] {
        (0..<size).map { offset in
            let n = index * size + offset
            let status = [200, 200, 200, 304, 404, 500][n % 6]
            let host = ["api.acme.dev", "cdn.acme.dev", "maps.apple.com", "example.com"][n % 4]
            return .completed(makeFlow(
                url: "https://\(host)/v1/items/\(n)?page=\(n % 7)",
                status: status,
                responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json")],
                responseBody: Data("{\"id\":\(n)}".utf8),
                reason: .decrypted
            ))
        }
    }

    private func report(_ label: String, _ values: [Double]) {
        print(String(format: "PERF %@ n=%d p50=%.2fms p95=%.2fms max=%.2fms", label, values.count, percentile(values, 0.5), percentile(values, 0.95), values.max() ?? 0))
    }

    @Test(.enabled(if: enabled))
    func tenThousandFlowsInBatches() {
        _ = NSApplication.shared
        let model = WorkspaceModel()
        model.proxyState = .running(host: "127.0.0.1", port: 9091)
        let hosting = NSHostingView(rootView: MainWindow(model: model, inspectorPresented: true))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1440, height: 900), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        let batchSize = 100
        let batches = 10_000 / batchSize
        var ingestTimes: [Double] = []
        var frameTimes: [Double] = []
        let clock = ContinuousClock()
        for index in 0..<batches {
            let events = batch(index, size: batchSize)
            let ingest = clock.measure { model.ingest(events) }
            let frame = clock.measure {
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            }
            ingestTimes.append(ingest.milliseconds)
            frameTimes.append(ingest.milliseconds + frame.milliseconds)
        }
        var noop: [Double] = []
        var layoutOnly: [Double] = []
        for _ in 0..<20 {
            noop.append(clock.measure {
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }.milliseconds)
        }
        for index in batches..<(batches + 20) {
            let events = batch(index, size: batchSize)
            layoutOnly.append(clock.measure {
                model.ingest(events)
                hosting.layoutSubtreeIfNeeded()
            }.milliseconds)
            window.displayIfNeeded()
        }
        var bottomTimes: [Double] = []
        var evictIngest: [Double] = []
        var stack: [NSView] = [hosting]
        var table: NSTableView?
        while let view = stack.popLast() {
            if let found = view as? NSTableView, found.numberOfColumns == FlowColumn.allCases.count { table = found; break }
            stack.append(contentsOf: view.subviews)
        }
        table?.scrollRowToVisible((table?.numberOfRows ?? 1) - 1)
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        for index in (batches + 20)..<(batches + 40) {
            let events = batch(index, size: batchSize)
            let ingestPart = clock.measure { model.ingest(events) }.milliseconds
            evictIngest.append(ingestPart)
            bottomTimes.append(ingestPart + clock.measure {
                hosting.layoutSubtreeIfNeeded()
            }.milliseconds)
            window.displayIfNeeded()
        }
        report("noop", noop)
        report("evict@top", layoutOnly)
        report("evict@bottom", bottomTimes)
        report("evict ingest only", evictIngest)
        report("ingest", ingestTimes)
        report("ingest+table", frameTimes)

        var filterTimes: [Double] = []
        var filterModelTimes: [Double] = []
        let filters: [[FilterToken]] = [[.status(.s5xx)], [.scope(.domain("acme.dev"))], [.scheme(.https), .status(.s4xx)], [.scope(.host("cdn.acme.dev"))], [], [.content(.json)], [.status(.s2xx), .status(.s3xx)], [.pipeline(.decrypted)], [.scope(.domain("apple.com"))], []]
        for _ in 0..<2 {
            for tokens in filters {
                var modelPart = 0.0
                let elapsed = clock.measure {
                    modelPart = clock.measure { model.filter.tokens = tokens }.milliseconds
                    hosting.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                }
                filterModelTimes.append(modelPart)
                filterTimes.append(elapsed.milliseconds)
                print(String(format: "PERFCASE %@ visible=%d %.2fms", tokens.map(\.label).joined(separator: "+"), model.visible.count, elapsed.milliseconds))
            }
        }
        let searches = ["header:content-type=json", "body:\"id\":42", "regex:/items/\\d+5\\?", "size>10", "duration>5ms", "host:cdn body:1 size<1kb", "method:get status:5xx", "acme", ""]
        var searchTimes: [Double] = []
        var searchModelTimes: [Double] = []
        var keystrokeTimes: [Double] = []
        var presetTimes: [Double] = []
        for _ in 0..<2 {
            for text in searches {
                keystrokeTimes.append(clock.measure {
                    model.searchFieldText = text
                    hosting.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                }.milliseconds)
                var modelPart = 0.0
                var layoutPart = 0.0
                let elapsed = clock.measure {
                    modelPart = clock.measure { model.recomputeVisible() }.milliseconds
                    layoutPart = clock.measure { hosting.layoutSubtreeIfNeeded() }.milliseconds
                    window.displayIfNeeded()
                }
                searchModelTimes.append(modelPart)
                searchTimes.append(elapsed.milliseconds)
                print(String(format: "PERFCASE search %@ visible=%d %.2fms model=%.2fms layout=%.2fms", text, model.visible.count, elapsed.milliseconds, modelPart, layoutPart))
            }
        }
        var presetFieldTimes: [Double] = []
        for text in searches + searches {
            presetTimes.append(clock.measure {
                model.applyFilterNow(FilterState(tokens: [], searchText: text))
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }.milliseconds)
            presetFieldTimes.append(clock.measure {
                model.searchFieldText = text
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }.milliseconds)
        }
        report("filter model only", filterModelTimes)
        report("filter+table", filterTimes)
        report("search keystroke", keystrokeTimes)
        report("saved filter apply+table", presetTimes)
        report("saved filter field sync", presetFieldTimes)
        report("search model only", searchModelTimes)
        report("search+table", searchTimes)
        report("all filters+table", filterTimes + searchTimes)

        let bigID = UUID()
        let bigJSON = Self.bigJSON(bytes: 1024 * 1024)
        model.ingest([.completed(makeFlow(id: bigID, url: "https://api.acme.dev/v1/big", responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json")], responseBody: bigJSON, reason: .decrypted))])
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        var selectTimes: [Double] = []
        let others = model.visible.suffix(30).map(\.id)
        for index in 0..<20 {
            let id = index % 2 == 0 ? bigID : others[index]
            selectTimes.append(clock.measure {
                model.selection = id
                hosting.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }.milliseconds)
        }
        report("select row + detail (1 MB JSON flow)", selectTimes)
        var bodyTimes: [Double] = []
        var decodeTimes: [Double] = []
        for _ in 0..<10 {
            var decoded: DecodedBody?
            decodeTimes.append(clock.measure { decoded = DecodedBody.make(data: bigJSON, headers: [HTTPHeader(name: "Content-Type", value: "application/json")]) }.milliseconds)
            guard case .tree(let root)? = decoded?.preferredStructure else { continue }
            let bodyHost = NSHostingView(rootView: JSONTreeView(root: root).frame(width: 700, height: 500))
            let bodyWindow = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
            bodyWindow.isReleasedWhenClosed = false
            bodyWindow.contentView = bodyHost
            bodyWindow.orderFrontRegardless()
            bodyTimes.append(clock.measure {
                bodyHost.layoutSubtreeIfNeeded()
                bodyWindow.displayIfNeeded()
            }.milliseconds)
            bodyWindow.close()
        }
        report("decode 1 MB JSON (background)", decodeTimes)
        let headers = [HTTPHeader(name: "Content-Type", value: "application/json")]
        report("  parse only", (0..<5).map { _ in clock.measure { _ = try? JSONSerialization.jsonObject(with: bigJSON) }.milliseconds })
        report("  JSONNode.parse", (0..<5).map { _ in clock.measure { _ = JSONNode.parse(bigJSON) }.milliseconds })
        report("  preferred viewer", (0..<5).map { _ in clock.measure { _ = BodyViewer.preferred(contentType: "application/json", data: bigJSON, kind: .json) }.milliseconds })
        report("  kind", (0..<5).map { _ in clock.measure { _ = BodyInspector.kind(of: bigJSON, contentType: "application/json") }.milliseconds })
        _ = headers
        report("render JSON tree", bodyTimes)
        report("open body tab total", zip(decodeTimes, bodyTimes).map { $0 + $1 })
        let mappedURL = FileManager.default.temporaryDirectory.appending(path: "pw-mapped-\(UUID().uuidString).json")
        try? bigJSON.write(to: mappedURL)
        var mappedTimes: [Double] = []
        for _ in 0..<10 {
            mappedTimes.append(clock.measure {
                guard let mapped = try? Data(contentsOf: mappedURL, options: .alwaysMapped) else { return }
                let decoded = DecodedBody.make(data: mapped, headers: [HTTPHeader(name: "Content-Type", value: "application/json")])
                guard case .tree(let root)? = decoded.preferredStructure else { return }
                let host = NSHostingView(rootView: JSONTreeView(root: root).frame(width: 700, height: 500))
                let bodyWindow = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
                bodyWindow.isReleasedWhenClosed = false
                bodyWindow.contentView = host
                bodyWindow.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                bodyWindow.displayIfNeeded()
                bodyWindow.close()
            }.milliseconds)
        }
        try? FileManager.default.removeItem(at: mappedURL)
        report("open spooled (mmap) 1 MB body", mappedTimes)
        #expect(model.totalCount == 10_000)
        window.close()
    }

    static func bigJSON(bytes: Int) -> Data {
        var items: [String] = []
        var size = 2
        var index = 0
        while size < bytes {
            let item = "{\"id\":\(index),\"name\":\"Sản phẩm \(index)\",\"price\":\(index * 1000),\"tags\":[\"a\",\"b\"],\"active\":\(index % 2 == 0)}"
            items.append(item)
            size += item.utf8.count + 1
            index += 1
        }
        return Data(("{\"items\":[" + items.joined(separator: ",") + "],\"total\":\(index)}").utf8)
    }

    static func footprint() -> Int {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int(usage.ri_phys_footprint) : 0
    }

    @Test(.enabled(if: enabled))
    func memoryStaysWithinBudgetWithLargeBodies() async {
        let model = WorkspaceModel()
        let root = FileManager.default.temporaryDirectory.appending(path: "pw-spool-perf-\(UUID().uuidString)", directoryHint: .isDirectory)
        let spool = BodySpool.session(root: root)
        model.spool = spool
        let before = Self.footprint()
        let template = Array(Self.bigJSON(bytes: 100 * 1024))
        var peak = before
        let clock = ContinuousClock()
        var batchTimes: [Double] = []
        var mergeTimes: [Double] = []
        for batchIndex in 0..<100 {
            let events: [FlowEvent] = (0..<100).map { offset in
                var bytes = template
                let n = batchIndex * 100 + offset
                let stamp = Array(String(format: "%08d", n).utf8)
                bytes.replaceSubrange(20..<28, with: stamp)
                return .completed(makeFlow(url: "https://api.acme.dev/v1/items/\(n)", responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json")], responseBody: Data(bytes), reason: .decrypted))
            }
            batchTimes.append(clock.measure { model.ingest(events) }.milliseconds)
            for _ in 0..<5 { await Task.yield() }
            if batchIndex % 5 == 4 {
                await spool.flush()
                for _ in 0..<20 { await Task.yield() }
                mergeTimes.append(clock.measure {
                    model.applySpoolResults()
                    model.applyBodyTexts()
                }.milliseconds)
            }
            if batchIndex % 10 == 9 { peak = max(peak, Self.footprint()) }
        }
        await spool.flush()
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(200))
        model.applySpoolResults()
        model.applyBodyTexts()
        report("ingest 100 flows x 100 KB (main thread)", batchTimes)
        report("merge spool + body text (main thread)", mergeTimes)
        let released = malloc_zone_pressure_relief(nil, 0)
        let after = Self.footprint()
        print("PERF memory released=\(released / 1048576)MB")
        let mb = { (value: Int) in Double(value) / 1024 / 1024 }
        print(String(format: "PERF memory flows=%d evicted=%d storeBytes=%.1fMB spool=%.1fMB footprintBefore=%.1fMB after=%.1fMB peak=%.1fMB growth=%.1fMB", model.store.count, model.store.evictedCount, mb(model.store.totalBytes), mb(model.store.spoolBytes), mb(before), mb(after), mb(peak), mb(after - before)))
        if ProcessInfo.processInfo.environment["MERCURY_VMMAP"] != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/vmmap")
            process.arguments = ["--summary", String(getpid())]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try? process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            print("VMMAP\n" + output)
        }
        #expect(model.store.totalBytes <= FlowStore.defaultMaxBytes)
        #expect(model.store.count == 10_000)
        #expect(after < 640 * 1024 * 1024)
        let spooled = model.store.records.filter(\.isSpooled).count
        print("PERF memory spooledRecords=\(spooled)")
        spool.removeAll()
        await spool.flush()
        try? FileManager.default.removeItem(at: root)
    }
}

extension Duration {
    var milliseconds: Double {
        let c = components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
