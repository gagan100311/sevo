import AppKit
import Foundation

/// `OpMac --measure-open N`: opens and closes the warm Quick Panel N times,
/// prints p50 and p95 warm-open latency as JSON, then quits. Target: < 200 ms.
@MainActor
enum LatencyBenchmark {
    static func run(runs: Int) {
        var samples: [Double] = []
        func next() {
            guard samples.count < runs else { finish(samples); return }
            QuickPanelController.shared.show(trigger: .benchmark) { ms in
                samples.append(ms)
                QuickPanelController.shared.hide()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { next() }
            }
        }
        // Let launch settle so the first sample is a warm open.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { next() }
    }

    private static func finish(_ samples: [Double]) {
        let sorted = samples.sorted()
        func percentile(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return .nan }
            return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
        }
        let p50 = percentile(0.5), p95 = percentile(0.95)
        let result = String(format: #"{"metric":"quickPanelWarmOpenMs","runs":%d,"p50":%.2f,"p95":%.2f,"max":%.2f,"targetMs":200,"pass":%@}"#,
                            sorted.count, p50, p95, sorted.last ?? .nan, p95 < 200 ? "true" : "false")
        print(result)
        fflush(stdout)
        NSApp.terminate(nil)
    }
}
