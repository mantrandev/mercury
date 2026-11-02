import AppKit
import Domain
import Foundation
@testable import Presentation
import SwiftUI
import Testing

@MainActor
struct PerfTests {
    nonisolated private static let enabled = ProcessInfo.processInfo.environment["PW_PERF"] != nil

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
                let elapsed = clock.measure {
                    modelPart = clock.measure { model.recomputeVisible() }.milliseconds
                    hosting.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                }
                searchModelTimes.append(modelPart)
                searchTimes.append(elapsed.milliseconds)
                print(String(format: "PERFCASE search %@ visible=%d %.2fms model=%.2fms", text, model.visible.count, elapsed.milliseconds, modelPart))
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
        #expect(model.totalCount == 10_000)
        window.close()
    }
}

extension Duration {
    var milliseconds: Double {
        let c = components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
