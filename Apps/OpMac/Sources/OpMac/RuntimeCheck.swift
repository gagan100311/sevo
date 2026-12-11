import Foundation
import OpCore
import OpInference
import OpInferenceLlama
import OpInferenceMLX
import OpNetwork
import OpSpeechWhisper

/// Command-line checks that the packaged app can run local models.
///
///   Sevo.app/Contents/MacOS/OpMac --check-runtimes      # no model needed; CI runs this
///   Sevo.app/Contents/MacOS/OpMac --infer <model-id>    # a catalogue model downloaded in the app
///
/// Each prints one JSON line and exits: 0 when it worked, 1 when it did not.
enum RuntimeCheck {
    /// Loads both runtimes from inside the bundle: MLX's Metal library from
    /// Contents/Resources/mlx-swift_Cmlx.bundle and llama.framework from Contents/Frameworks.
    static func checkAndExit() -> Never {
        let mlx = MLXRuntimeCheck.run()
        let llama = LlamaRuntimeCheck.run()
        let ok = isOK(mlx) && isOK(llama)
        // whisper.cpp is linked into the app against llama.framework's ggml (voice, M14).
        let whisper = WhisperSpeechToText.systemInfo
        printLine(.object([
            "check": .string("runtimes"),
            "bundle": .string(Bundle.main.bundlePath),
            "mlx": mlx,
            "llama": llama,
            "whisper": .string(whisper),
            "ok": .bool(ok),
        ]))
        exit(ok ? 0 : 1)
    }

    /// Asks a downloaded catalogue model for one schema-constrained tool call, with the runtime
    /// the catalogue names. Nothing touches the network: models are read from disk only.
    static func inferAndExit(modelID: String) {
        Task.detached {
            var fields: [String: OpCore.JSONValue] = ["check": .string("infer"), "model": .string(modelID)]
            do {
                guard let url = await NetworkCenter.catalogueURL() else { throw Failure("no model catalogue") }
                let catalogue = try ModelCatalogue.load(from: url)
                guard let model = catalogue.models.first(where: { $0.id == modelID }) else {
                    throw Failure("unknown model id; known: \(catalogue.models.map(\.id).joined(separator: ", "))")
                }
                let directory = await NetworkCenter.modelsDirectory.appendingPathComponent(model.id)
                guard model.files.allSatisfy({ FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.path).path) }) else {
                    throw Failure("model not downloaded; run OpMac --download-model \(model.id) first")
                }
                fields["runtime"] = .string(model.runtime)
                let start = ContinuousClock.now
                let provider: any InferenceProvider
                switch model.runtime {
                case "mlx":
                    provider = try await MLXInferenceProvider.load(directory: directory, id: model.id)
                case "llama.cpp":
                    guard let gguf = model.files.first(where: { $0.path.hasSuffix(".gguf") }) else {
                        throw Failure("no .gguf file in the catalogue entry")
                    }
                    provider = try LlamaInferenceProvider.load(path: directory.appendingPathComponent(gguf.path), id: model.id)
                default:
                    throw Failure("unknown runtime \(model.runtime)")
                }
                fields["load_ms"] = .number(milliseconds(ContinuousClock.now - start))
                let generateStart = ContinuousClock.now
                let output = try await provider.generate(request)
                fields["generate_ms"] = .number(milliseconds(ContinuousClock.now - generateStart))
                fields["output"] = output
                var tool: String?
                if case .object(let o) = output, case .string(let t) = o["tool"] { tool = t }
                fields["ok"] = .bool(tool == "pdf.merge")
            } catch {
                fields["ok"] = .bool(false)
                fields["error"] = .string("\(error)")
            }
            let ok = fields["ok"] == .bool(true)
            printLine(.object(fields))
            exit(ok ? 0 : 1)
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// Same request as the providers' smoke tests.
    private static let request = GenerationRequest(
        prompt: """
            You turn a user's request into exactly one tool call, as JSON with "tool" and "arguments".
            Tools:
            - pdf.merge: arguments {"inputs": [paths in order], "output": path}
            - pdf.split: arguments {"input": path, "pages": page ranges, "outputDirectory": path}
            - file.trash: arguments {"paths": [paths]}
            Request: merge report.pdf and appendix.pdf into combined.pdf
            """,
        outputSchema: .object([
            "type": .string("object"),
            "required": .array([.string("tool"), .string("arguments")]),
            "properties": .object([
                "tool": .object([
                    "type": .string("string"),
                    "enum": .array([.string("pdf.merge"), .string("file.trash"), .string("pdf.split")]),
                ]),
                "arguments": .object(["type": .string("object")]),
            ]),
        ]),
        maxTokens: 256)

    private static func isOK(_ value: OpCore.JSONValue) -> Bool {
        if case .object(let o) = value, o["ok"] == .bool(true) { return true }
        return false
    }

    private static func milliseconds(_ d: Duration) -> Double {
        let c = d.components
        return (Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15).rounded()
    }

    private static func printLine(_ value: OpCore.JSONValue) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(value)) ?? Data(#"{"error":"encoding"}"#.utf8)
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }
}
