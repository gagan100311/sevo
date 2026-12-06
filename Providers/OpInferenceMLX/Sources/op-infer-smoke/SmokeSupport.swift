// Shared by both provider packages' op-infer-smoke (kept identical in each).
import Darwin
import Foundation
import OpCore
import OpInference

enum Smoke {
    static let prompt = """
        You turn a user's request into exactly one tool call, as JSON with "tool" and "arguments".
        Tools:
        - pdf.merge: arguments {"inputs": [paths in order], "output": path}
        - pdf.split: arguments {"input": path, "pages": page ranges, "outputDirectory": path}
        - file.trash: arguments {"paths": [paths]}
        Request: merge report.pdf and appendix.pdf into combined.pdf
        """

    static let schema: JSONValue = .object([
        "type": .string("object"),
        "required": .array([.string("tool"), .string("arguments")]),
        "properties": .object([
            "tool": .object([
                "type": .string("string"),
                "enum": .array([.string("pdf.merge"), .string("file.trash"), .string("pdf.split")]),
            ]),
            "arguments": .object(["type": .string("object")]),
        ]),
    ])

    static var request: GenerationRequest {
        GenerationRequest(prompt: prompt, outputSchema: schema, maxTokens: 256)
    }

    /// Peak resident set size and peak physical footprint (includes GPU buffers
    /// attributed to the process on Apple silicon), in MB.
    static func peakMemoryMB() -> (rss: Double, footprint: Double) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let rss = Double(usage.ru_maxrss) / 1_048_576  // bytes on macOS
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = kr == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : -1
        return (rss, footprint)
    }

    static func modelID(for url: URL) -> String {
        let dir = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        if let source = try? String(contentsOf: dir.appending(path: "SOURCE.txt"), encoding: .utf8),
            let line = source.split(separator: "\n").first
        {
            let repo = line.split(separator: "@").first.map(String.init) ?? String(line)
            return url.hasDirectoryPath ? repo : "\(repo)/\(url.lastPathComponent)"
        }
        return url.lastPathComponent
    }

    static func jsonLine(_ fields: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(JSONValue.object(fields))) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    static func round1(_ value: Double) -> JSONValue { .number((value * 10).rounded() / 10) }

    /// With several models, runs each in a child process so peak memory is per model.
    /// Returns nil when this process should run the single model itself.
    static func runChildrenIfNeeded(models: [URL]) -> Int32? {
        if models.count == 1 { return nil }
        var status: Int32 = 0
        for model in models {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            child.arguments = [model.path]
            do {
                try child.run()
                child.waitUntilExit()
                if child.terminationStatus != 0 {
                    status = 1
                    print(jsonLine([
                        "model": .string(modelID(for: model)),
                        "error": .string("child exited with status \(child.terminationStatus)"),
                    ]))
                }
            } catch {
                status = 1
                print(jsonLine(["model": .string(modelID(for: model)), "error": .string("\(error)")]))
            }
        }
        return status
    }

    static func modelsRoot() -> URL {
        if let root = ProcessInfo.processInfo.environment["OP_MODELS_DIR"] {
            return URL(fileURLWithPath: root)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "../../../models").standardizedFileURL
    }
}
