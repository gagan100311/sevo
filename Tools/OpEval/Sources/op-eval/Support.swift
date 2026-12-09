#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif
import Foundation
import OpCore

enum Memory {
    /// Peak resident set size and peak physical footprint, in MB. The footprint includes
    /// GPU buffers attributed to the process on Apple silicon. On Windows: peak working set,
    /// peak private bytes and current private bytes (GPU memory is not counted).
    static func peakMB() -> (rss: Double, footprint: Double, current: Double) {
        #if canImport(Darwin)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let rss = Double(usage.ru_maxrss) / 1_048_576  // bytes on macOS
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (rss, -1, -1) }
        return (rss, Double(info.ledger_phys_footprint_peak) / 1_048_576, Double(info.phys_footprint) / 1_048_576)
        #elseif os(Windows)
        var counters = PROCESS_MEMORY_COUNTERS_EX()
        let size = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
        counters.cb = size
        let ok = withUnsafeMutablePointer(to: &counters) {
            $0.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) {
                K32GetProcessMemoryInfo(GetCurrentProcess(), $0, size)
            }
        }
        guard ok else { return (-1, -1, -1) }
        let mb = { (b: SIZE_T) in Double(b) / 1_048_576 }
        return (mb(counters.PeakWorkingSetSize), mb(counters.PeakPagefileUsage), mb(counters.PrivateUsage))
        #else
        return (-1, -1, -1)
        #endif
    }
}

enum Machine {
    #if canImport(Darwin)
    static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }

    static func sysctlInt(_ name: String) -> Int64 {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : 0
    }
    #endif

    static var info: JSONValue {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if canImport(Darwin)
        return .object([
            "model": .string(sysctl("hw.model")),
            "chip": .string(sysctl("machdep.cpu.brand_string")),
            "ramGB": .number(Double(sysctlInt("hw.memsize")) / 1_073_741_824),
            "cpuCores": .number(Double(sysctlInt("hw.ncpu"))),
            "macOS": .string("\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"),
            "macOSBuild": .string(sysctl("kern.osversion")),
        ])
        #else
        let env = ProcessInfo.processInfo.environment
        return .object([
            "model": .string(env["COMPUTERNAME"].map { _ in "PC" } ?? "PC"),
            "chip": .string(env["PROCESSOR_IDENTIFIER"] ?? "?"),
            "ramGB": .number((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 * 10).rounded() / 10),
            "cpuCores": .number(Double(ProcessInfo.processInfo.processorCount)),
            "os": .string("Windows \(v.majorVersion).\(v.minorVersion) build \(v.patchVersion)"),
        ])
        #endif
    }

    /// How llama.cpp was built for this platform.
    static var llamaBuild: String {
        #if os(Windows)
        "(official win-vulkan-x64 build; CPU backends, Vulkan when a GPU driver has it)"
        #else
        "(prebuilt xcframework, Metal)"
        #endif
    }

    /// One line for the report's setup section.
    static func summary(_ m: [String: JSONValue]) -> String {
        func s(_ v: JSONValue?) -> String {
            switch v { case .string(let x)?: x; case .number(let n)?: n == n.rounded() ? String(Int(n)) : String(n); default: "?" }
        }
        if m["os"] != nil {
            return "Machine: \(s(m["chip"])), \(s(m["cpuCores"])) logical processors, \(s(m["ramGB"])) GB, \(s(m["os"]))"
        }
        return "Machine: \(s(m["model"])) (\(s(m["chip"])), \(s(m["cpuCores"])) cores, \(s(m["ramGB"])) GB), macOS \(s(m["macOS"])) (\(s(m["macOSBuild"])))"
    }
}

/// A local model on disk and how to describe it.
struct ModelSpec {
    var runtime: String  // "mlx" or "llama.cpp"
    var path: URL
    var repo: String
    var commit: String
    var file: String?
    var modelName: String
    var quantization: String?

    var key: String { "\(runtime)/\(modelName)" }

    static func describe(runtime: String, path: URL) -> ModelSpec {
        let isFile = !path.hasDirectoryPath && path.pathExtension == "gguf"
        let dir = isFile ? path.deletingLastPathComponent() : path
        var repo = dir.lastPathComponent.replacingOccurrences(of: "--", with: "/")
        var commit = "unknown"
        if let source = try? String(contentsOf: dir.appending(path: "SOURCE.txt"), encoding: .utf8),
           let line = source.split(separator: "\n").first {
            let parts = line.split(separator: "@", maxSplits: 1).map(String.init)
            repo = parts[0]
            if parts.count > 1 { commit = parts[1] }
        }
        let repoName = String(repo.split(separator: "/").last ?? "")
        let name = repoName.split(separator: "-").prefix(2).joined(separator: "-")
        var quant: String?
        if isFile {
            let stem = path.deletingPathExtension().lastPathComponent
            if let range = stem.range(of: #"(I?Q[0-9][A-Za-z0-9_]*|F16|BF16)$"#, options: .regularExpression) {
                quant = String(stem[range])
            }
        } else if let data = try? Data(contentsOf: dir.appending(path: "config.json")),
                  let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let q = (config["quantization"] ?? config["quantization_config"]) as? [String: Any],
                  let bits = q["bits"] as? Int {
            quant = "\(bits)-bit, group \(q["group_size"] as? Int ?? 0)"
        }
        return ModelSpec(runtime: runtime, path: path, repo: repo, commit: commit,
                         file: isFile ? path.lastPathComponent : nil, modelName: name, quantization: quant)
    }

    /// The five model/runtime pairs of the M3 baseline, found under `root`.
    static func all(root: URL) -> [ModelSpec] {
        let fm = FileManager.default
        func dirs(_ sub: String) -> [URL] {
            ((try? fm.contentsOfDirectory(at: root.appending(path: sub), includingPropertiesForKeys: nil)) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.path < $1.path }
        }
        var specs: [ModelSpec] = dirs("mlx").map { describe(runtime: "mlx", path: URL(fileURLWithPath: $0.path, isDirectory: true)) }
        for dir in dirs("gguf") {
            let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "gguf" }.sorted { $0.path < $1.path }
            specs += files.map { describe(runtime: "llama.cpp", path: $0) }
        }
        return specs
    }
}

func iso8601(_ date: Date = Date()) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: date)
}

func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var data = try encoder.encode(value)
    data.append(0x0A)
    try data.write(to: url)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
