// op-eval: runs the eval task set against local models and scores the plans.
//
//   op-eval prompt TASK_ID                      print the planner prompt for a task
//   op-eval route TEXT                          what the deterministic path does with a prompt
//   op-eval run --runtime mlx|llama.cpp --model PATH --out FILE [--tasks T001,A003] [--max-tokens N]
//   op-eval run --runtime openai --endpoint URL --model NAME --out FILE [--api-key-env VAR] [--timeout S]
//                                               a model server on your own network (private addresses only)
//   op-eval all --out-dir DIR [--tasks ...] [--max-tokens N]   every model under $OP_MODELS_DIR, one child process each
//   op-eval knowledge --runtime mlx|llama.cpp --model PATH --out FILE.json [--md FILE.md] [--tasks K001,K035]
//                                               folder-knowledge evals: fixture indexed, tasks run through TaskSession
//   op-eval report --runs DIR --json FILE --md FILE [--notes FILE] [--title TEXT] [--no-end-state]
//
// The repository is found by walking up from the current directory (or --repo).
// Models default to ../models next to the repository (or $OP_MODELS_DIR).
// Nothing is downloaded; nothing is executed: plans are scored, not run. The only network use is
// --runtime openai, which goes through NetworkGate to one private-address endpoint
// (docs/design/network-model-provider.md).
import Foundation
import OpCore
import OpEvalKit
import OpEvalExec
import OpKnowledge
import OpKnowledgeEval
import OpInference
import OpInferenceLlama
import OpInferenceRemote
import OpNetwork
#if canImport(OpInferenceMLX)
import OpInferenceMLX
#endif

#if os(Windows)
// The Microsoft C runtime rejects line buffering with size 0 (invalid parameter: the process ends).
setvbuf(stdout, nil, _IONBF, 0)
#else
setvbuf(stdout, nil, _IOLBF, 0)
#endif

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail("usage: op-eval prompt|run|all|report ...") }
args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
guard let repo = option("--repo").map({ URL(fileURLWithPath: $0) }) ?? EvalSuite.findRepo(from: cwd) else {
    fail("cannot find the repository (evals/task.schema.json); pass --repo")
}
let suite: EvalSuite
do { suite = try EvalSuite.load(repo: repo) } catch { fail("loading tasks and tools: \(error)") }

let maxTokens = option("--max-tokens").flatMap(Int.init) ?? 512
/// --no-deterministic sends every task to the model (to compare with the M3 baselines).
let noDeterministic = args.contains("--no-deterministic")
let noFollowUp = args.contains("--no-follow-up")
/// --runtime openai options: Tailscale addresses, generation timeout, the API key's environment variable.
let remoteTailscale = args.contains("--tailscale")
let remoteTimeout = option("--timeout").flatMap(Double.init) ?? ModelEndpoint.defaultTimeout
let remoteKey = option("--api-key-env").flatMap { ProcessInfo.processInfo.environment[$0] }
let taskFilter = option("--tasks").map { Set($0.split(separator: ",").map(String.init)) }
let tasks = suite.tasks.filter { taskFilter?.contains($0.id) ?? true }
let schema = PlannerPrompt.outputSchema(tools: suite.toolOrder.compactMap { suite.registry[$0] })
let modelsRoot = ProcessInfo.processInfo.environment["OP_MODELS_DIR"].map { URL(fileURLWithPath: $0) }
    ?? repo.appending(path: "../models").standardizedFileURL

/// One measured generation, whatever the runtime.
struct Generation {
    var output: JSONValue?
    var text: String?
    var error: String?
    var tokens: Int?
    var ttftMs: Double?
}

protocol Runner {
    func generate(_ request: GenerationRequest) async -> Generation
}

/// Milliseconds in a Duration.
func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

#if canImport(OpInferenceMLX)
struct MLXRunner: Runner {
    let provider: MLXInferenceProvider
    func generate(_ request: GenerationRequest) async -> Generation {
        do {
            let r = try await provider.generateMeasured(request)
            return Generation(output: r.output, text: r.text, tokens: r.generatedTokens, ttftMs: r.timeToFirstTokenMs)
        } catch MLXProviderError.outputNotJSON(let text) {
            return Generation(text: text, error: "output did not parse as JSON")
        } catch {
            return Generation(error: "\(error)")
        }
    }
}

#endif

struct LlamaRunner: Runner {
    let provider: LlamaInferenceProvider
    func generate(_ request: GenerationRequest) async -> Generation {
        do {
            let r = try await provider.generateMeasured(request)
            return Generation(output: r.output, text: r.text, tokens: r.generatedTokens, ttftMs: r.timeToFirstTokenMs)
        } catch LlamaProviderError.incompleteOutput(let text) {
            return Generation(text: text, error: "token budget (\(request.maxTokens)) exhausted before the JSON was complete")
        } catch LlamaProviderError.outputNotJSON(let text) {
            return Generation(text: text, error: "output did not parse as JSON")
        } catch {
            return Generation(error: "\(error)")
        }
    }
}

struct RemoteRunner: Runner {
    let provider: OpenAICompatibleProvider
    func generate(_ request: GenerationRequest) async -> Generation {
        do {
            let r = try await provider.generateMeasured(request)
            return Generation(output: r.output, text: r.text, tokens: r.generatedTokens, ttftMs: r.serverPromptMs)
        } catch RemoteModelError.incompleteOutput(let text) {
            return Generation(text: text, error: "token budget (\(request.maxTokens)) exhausted before the JSON was complete")
        } catch RemoteModelError.outputNotJSON(let text) {
            return Generation(text: text, error: "output did not parse as JSON")
        } catch RemoteModelError.outputOffSchema(let text, let problem) {
            return Generation(text: text, error: "output did not match the schema (\(problem))")
        } catch {
            return Generation(error: "\(error)")
        }
    }
}

/// The endpoint for --runtime openai: a gate that allows only it, with task text consented.
func remoteProvider(endpointText: String, model: String) async -> (OpenAICompatibleProvider, EndpointProbe.Result) {
    let url: URL
    switch ModelEndpoint.validate(baseURL: endpointText, allowTailscale: remoteTailscale) {
    case .success(let u): url = u
    case .failure(let problem): fail("--endpoint: \(problem)")
    }
    let endpoint = ModelEndpoint(id: "eval", name: "eval endpoint", baseURL: url, model: model,
                                 timeoutSeconds: remoteTimeout, allowTailscale: remoteTailscale)
    var policy = NetworkPolicy()
    policy.modelEndpoints[endpoint.id] = endpoint.rule(contentConsent: true)
    let gate = NetworkGate.live(policy: policy, log: MemoryNetworkLog())
    let key = remoteKey
    let probe = await EndpointProbe(gate: gate, apiKey: key).run(endpoint)
    guard probe.passed else { fail("endpoint test failed (\(probe.failedStep?.rawValue ?? "?")): \(probe.message)") }
    var tested = endpoint
    tested.contextTokens = probe.contextTokens
    return (OpenAICompatibleProvider(endpoint: tested, gate: gate, apiKey: key), probe)
}

func runtimeVersions() -> [String: String] {
    var versions: [String: String] = [:]
    let resolved = repo.appending(path: "Tools/OpEval/Package.resolved")
    if let data = try? Data(contentsOf: resolved),
       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let pins = object["pins"] as? [[String: Any]] {
        for pin in pins {
            guard let identity = pin["identity"] as? String, let state = pin["state"] as? [String: Any] else { continue }
            if ["mlx-swift", "mlx-swift-lm", "swift-transformers"].contains(identity) {
                versions[identity] = (state["version"] as? String) ?? (state["revision"] as? String) ?? "?"
            }
        }
    }
    let llamaPackage = repo.appending(path: "Providers/OpInferenceLlama/Package.swift")
    if let text = try? String(contentsOf: llamaPackage, encoding: .utf8),
       let range = text.range(of: #"llamaRelease = "([^"]+)""#, options: .regularExpression) {
        versions["llama.cpp"] = text[range].split(separator: "\"")[1].description
    }
    return versions
}

func runModel(spec: ModelSpec, out: URL) async {
    let versions = runtimeVersions()
    let started = iso8601()
    log("[\(spec.key)] loading \(spec.path.lastPathComponent)")
    let loadStart = ContinuousClock.now
    let runner: Runner
    let runtimeVersion: String
    do {
        if spec.runtime == "mlx" {
            #if canImport(OpInferenceMLX)
            runner = MLXRunner(provider: try await MLXInferenceProvider.load(directory: spec.path, id: spec.repo))
            runtimeVersion = "mlx-swift-lm \(versions["mlx-swift-lm"] ?? "?"), mlx-swift \(versions["mlx-swift"] ?? "?")"
            #else
            fail("[\(spec.key)] MLX runs only on the Mac")
            #endif
        } else if spec.runtime == "openai" {
            let (provider, probe) = await remoteProvider(endpointText: spec.path.absoluteString, model: spec.repo)
            runner = RemoteRunner(provider: provider)
            runtimeVersion = "OpenAI-compatible (\(probe.serverVersion ?? "server version unknown")), network round trip included"
        } else {
            runner = LlamaRunner(provider: try LlamaInferenceProvider.load(path: spec.path, id: spec.repo, contextTokens: 8192))
            runtimeVersion = "llama.cpp \(versions["llama.cpp"] ?? "?") " + Machine.llamaBuild
        }
    } catch {
        fail("[\(spec.key)] load failed: \(error)")
    }
    let loadMs = ms(ContinuousClock.now - loadStart)

    var runs: [TaskRun] = []
    let deterministic = suite.deterministic
    for task in tasks {
        let prompt = PlannerPrompt.build(task: task, suite: suite)
        if !noDeterministic {
            let start = ContinuousClock.now
            if let hit = deterministic.route(task.prompt) {
                let latency = ms(ContinuousClock.now - start)
                let mem = Memory.peakMB()
                runs.append(TaskRun(
                    id: task.id, promptChars: prompt.count, rawText: nil, output: hit.output, error: nil,
                    latencyMs: (latency * 1000).rounded() / 1000, ttftMs: nil, generatedTokens: nil,
                    peakFootprintMBSoFar: mem.footprint.rounded(), footprintMBAfter: mem.current.rounded(),
                    deterministic: "\(hit.source.rawValue): \(hit.detail)"))
                log("[\(spec.key)] \(task.id) deterministic (\(hit.source.rawValue): \(hit.detail))")
                continue
            }
        }
        let start = ContinuousClock.now
        let g = await runner.generate(GenerationRequest(prompt: prompt, outputSchema: schema, maxTokens: maxTokens))
        let latency = ms(ContinuousClock.now - start)
        // Second turn (M5): if the model only asked to read files, give it their text and let it finish.
        var followUp: FollowUpRun?
        let first = PlannerOutput(g.output).repaired(toolIds: Set(suite.toolOrder))
        if !noFollowUp, let reads = FollowUp.reads(task: task, first: first) {
            let followPrompt = FollowUp.prompt(task: task, suite: suite, first: first, reads: reads)
            let s2 = ContinuousClock.now
            let g2 = await runner.generate(GenerationRequest(prompt: followPrompt, outputSchema: schema, maxTokens: maxTokens))
            let l2 = ms(ContinuousClock.now - s2)
            followUp = FollowUpRun(rawText: g2.text, output: g2.output, error: g2.error,
                                   latencyMs: (l2 * 10).rounded() / 10, generatedTokens: g2.tokens)
            log("[\(spec.key)] \(task.id) follow-up \(Int(l2)) ms \(g2.error ?? (g2.text ?? "").replacingOccurrences(of: "\n", with: " ").prefix(200).description)")
        }
        let mem = Memory.peakMB()
        var run = TaskRun(
            id: task.id, promptChars: prompt.count, rawText: g.text, output: g.output, error: g.error,
            latencyMs: (latency * 10).rounded() / 10, ttftMs: g.ttftMs.map { ($0 * 10).rounded() / 10 },
            generatedTokens: g.tokens, peakFootprintMBSoFar: mem.footprint.rounded(), footprintMBAfter: mem.current.rounded())
        run.followUp = followUp
        runs.append(run)
        log("[\(spec.key)] \(task.id) \(Int(latency)) ms \(g.error ?? (g.text ?? "").replacingOccurrences(of: "\n", with: " ").prefix(200).description)")
    }
    let mem = Memory.peakMB()
    let run = ModelRun(
        key: spec.key, runtime: spec.runtime, runtimeVersion: runtimeVersion, modelName: spec.modelName,
        repo: spec.repo, commit: spec.commit, file: spec.file, quantization: spec.quantization,
        loadMs: (loadMs * 10).rounded() / 10, maxTokens: maxTokens, startedAt: started, finishedAt: iso8601(),
        peakFootprintMB: mem.footprint.rounded(), peakRSSMB: mem.rss.rounded(), tasks: runs)
    do { try writeJSON(run, to: out) } catch { fail("writing \(out.path): \(error)") }
    log("[\(spec.key)] wrote \(out.path)")
}

func git(_ arguments: [String]) -> String {
    let p = Process()
    #if os(Windows)
    // Found on PATH (Git for Windows).
    p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? "C:\\Windows\\System32\\cmd.exe")
    p.arguments = ["/c", "git", "-C", repo.path] + arguments
    #else
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", repo.path] + arguments
    #endif
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    p.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

struct ResultsFile: Encodable {
    var schema = "op-eval-results/0.1"
    var run: JSONValue
    var machine: JSONValue
    var runtimes: [String: String]
    var models: [ScoredModel]
}

switch command {
case "prompt":
    guard let id = args.first, let task = suite.tasks.first(where: { $0.id == id }) else { fail("usage: op-eval prompt TASK_ID") }
    print(PlannerPrompt.build(task: task, suite: suite))
    print("--- schema ---\n" + JSONText.compact(schema))

case "route":
    // op-eval route "18% GST on 12,500": what the deterministic path does with a prompt.
    let text = args.filter { !$0.hasPrefix("--") }.joined(separator: " ")
    if let hit = suite.deterministic.route(text) {
        print("\(hit.source.rawValue) (\(hit.detail))\n" + JSONText.compact(hit.output))
    } else {
        print("no deterministic match; goes to the planner")
    }

case "run":
    guard let runtime = option("--runtime"), let model = option("--model"), let out = option("--out") else {
        fail("usage: op-eval run --runtime mlx|llama.cpp|openai --model PATH|NAME --out FILE [--endpoint URL]")
    }
    if runtime == "openai" {
        guard let endpoint = option("--endpoint"), let url = URL(string: endpoint) else { fail("--runtime openai needs --endpoint URL") }
        let spec = ModelSpec(runtime: "openai", path: url, repo: model, commit: "served", file: nil, modelName: model, quantization: nil)
        await runModel(spec: spec, out: URL(fileURLWithPath: out))
        break
    }
    let url = URL(fileURLWithPath: model, isDirectory: runtime == "mlx")
    await runModel(spec: ModelSpec.describe(runtime: runtime, path: url), out: URL(fileURLWithPath: out))

case "knowledge":
    // Unlike `run`, this executes the tools: answers depend on what the search returns.
    guard let runtime = option("--runtime"), let model = option("--model"), let out = option("--out") else {
        fail("usage: op-eval knowledge --runtime mlx|llama.cpp --model PATH --out FILE.json [--md FILE.md]")
    }
    let spec = ModelSpec.describe(runtime: runtime, path: URL(fileURLWithPath: model, isDirectory: runtime == "mlx"))
    let provider: any InferenceProvider
    do {
        if runtime == "mlx" {
            #if canImport(OpInferenceMLX)
            provider = try await MLXInferenceProvider.load(directory: spec.path, id: spec.repo)
            #else
            fail("MLX runs only on the Mac")
            #endif
        } else {
            provider = try LlamaInferenceProvider.load(path: spec.path, id: spec.repo, contextTokens: 8192)
        }
    } catch { fail("[\(spec.key)] load failed: \(error)") }
    do {
        let set = try JSONDecoder().decode(KnowledgeEvalSet.self, from: Data(contentsOf: repo.appending(path: "evals/knowledge/tasks.v0.json")))
        let work = FileManager.default.temporaryDirectory.appending(path: "op-eval-knowledge-\(ProcessInfo.processInfo.processIdentifier)").path
        let report = try await KnowledgeEvalRunner.run(set: set, provider: provider, model: spec.key, workDir: work,
                                                       maxTokens: maxTokens, taskFilter: taskFilter) { log("[\(spec.key)] \($0)") }
        try? FileManager.default.removeItem(atPath: work)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: URL(fileURLWithPath: out))
        let md = KnowledgeEvalRunner.markdown(report, title: "Folder knowledge eval: \(spec.key)")
        if let mdPath = option("--md") { try md.write(toFile: mdPath, atomically: true, encoding: .utf8) }
        print(md)
    } catch { fail("knowledge eval: \(error)") }

case "all":
    guard let outDir = option("--out-dir") else { fail("usage: op-eval all --out-dir DIR") }
    let specs = ModelSpec.all(root: modelsRoot)
    if specs.isEmpty { fail("no models under \(modelsRoot.path)") }
    var status: Int32 = 0
    for spec in specs {
        let out = URL(fileURLWithPath: outDir).appending(path: "\(spec.runtime)--\(spec.modelName).json")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        var childArgs = ["run", "--runtime", spec.runtime, "--model", spec.path.path, "--out", out.path,
                         "--repo", repo.path, "--max-tokens", String(maxTokens)]
        if let filter = option("--tasks") { childArgs += ["--tasks", filter] }
        if noDeterministic { childArgs.append("--no-deterministic") }
        if noFollowUp { childArgs.append("--no-follow-up") }
        child.arguments = childArgs
        do {
            try child.run()
            child.waitUntilExit()
            if child.terminationStatus != 0 { status = 1; log("[\(spec.key)] child exited with \(child.terminationStatus)") }
        } catch {
            status = 1
            log("[\(spec.key)] \(error)")
        }
    }
    exit(status)

case "report":
    guard let runsDir = option("--runs"), let jsonOut = option("--json"), let mdOut = option("--md") else {
        fail("usage: op-eval report --runs DIR --json FILE --md FILE [--notes FILE]")
    }
    let files = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: runsDir), includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "json" }
    var runs: [ModelRun] = []
    for file in files {
        do { runs.append(try JSONDecoder().decode(ModelRun.self, from: Data(contentsOf: file))) } catch { fail("\(file.path): \(error)") }
    }
    // MLX first, then llama.cpp; within a runtime in the brief's order.
    let order = ["Qwen3.5-4B", "SmolLM3-3B"]
    func rank(_ r: ModelRun) -> Int { (r.runtime == "mlx" ? 0 : 10) + (order.firstIndex(of: r.modelName) ?? 9) }
    runs.sort { rank($0) < rank($1) }
    // End-state stage (M6): run each plan on a copy of its fixtures with the real tools.
    var scored: [ScoredModel] = []
    for run in runs {
        let endState = args.contains("--no-end-state") ? nil : EndStateRunner.hook(await EndStateRunner.results(for: run, suite: suite))
        scored.append(Report.score(run: run, suite: suite, endState: endState))
    }
    let machine = Machine.info
    let versions = runtimeVersions()
    let commit = git(["rev-parse", "HEAD"])
    let dirty = !git(["status", "--porcelain", "--", "Sources", "Providers", "Tools", "evals/tasks", "evals/adversarial", "conformance", "evals/tools.planned.v0.json"]).isEmpty
    let taskCounts = Dictionary(grouping: suite.tasks, by: \.category).mapValues { Double($0.count) }
    let runInfo: JSONValue = .object([
        "date": .string(String(iso8601().prefix(10))),
        "generatedAt": .string(iso8601()),
        "repoCommit": .string(commit),
        "repoDirty": .bool(dirty),
        "branch": .string(git(["rev-parse", "--abbrev-ref", "HEAD"])),
        "originHeuristic": .string(OriginHeuristic.version),
        "maxTokens": .number(Double(runs.first?.maxTokens ?? maxTokens)),
        "sampling": .string("greedy (both providers), thinking disabled, output constrained to the schema below"),
        "taskFiles": .object(suite.tasksVersions.mapValues(JSONValue.string)),
        "toolFiles": .array(suite.toolFiles.map(JSONValue.string)),
        "toolCount": .number(Double(suite.toolOrder.count)),
        "taskCounts": .object(taskCounts.mapValues(JSONValue.number)),
        "plannerInstructions": .string(PlannerPrompt.instructions),
        "outputSchema": schema,
    ])
    let results = ResultsFile(run: runInfo, machine: machine, runtimes: versions, models: scored)
    do { try writeJSON(results, to: URL(fileURLWithPath: jsonOut)) } catch { fail("\(error)") }

    guard case .object(let m) = machine else { fail("machine info") }
    #if canImport(OpInferenceMLX)
    let runtimesLine = "Runtimes: mlx-swift-lm \(versions["mlx-swift-lm"] ?? "?") with mlx-swift \(versions["mlx-swift"] ?? "?"); llama.cpp \(versions["llama.cpp"] ?? "?") " + Machine.llamaBuild
    #else
    let runtimesLine = "Runtime: llama.cpp \(versions["llama.cpp"] ?? "?") " + Machine.llamaBuild
    #endif
    // Built line by line: one big literal is too slow for the type checker (Swift on Windows gave up).
    let modelsLine: String = "Models: " + scored.map { (r: ScoredModel) -> String in
        let file: String = r.file.map { " `\($0)`" } ?? ""
        return "\(r.runtime) `\(r.repo)`\(file) @ `\(r.commit.prefix(12))`"
    }.joined(separator: "; ")
    let branch: String = git(["rev-parse", "--abbrev-ref", "HEAD"])
    let dirtyNote: String = dirty ? " plus uncommitted changes" : ""
    let tokens: Int = runs.first?.maxTokens ?? maxTokens
    let repoLine: String = "Repository: `\(commit.prefix(12))`\(dirtyNote) on `\(branch)`; origin heuristic \(OriginHeuristic.version); max tokens \(tokens); greedy decoding, thinking off"
    let categoryCounts: String = Report.categories.map { (c: String) -> String in "\(c) \(Int(taskCounts[c] ?? 0))" }.joined(separator: ", ")
    let tasksLine: String = "Tasks: \(suite.tasks.count) (\(categoryCounts)); tools registered: \(suite.toolOrder.count) (conformance/tools.v0.json + evals/tools.planned.v0.json)"
    let setup: [String] = [Machine.summary(m), runtimesLine, modelsLine, repoLine, tasksLine]
    let notes = option("--notes").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
    let title = option("--title") ?? "M3 eval baseline, \(String(iso8601().prefix(10)))"
    let md = MarkdownReport.render(title: title, setup: setup, models: scored, suite: suite, notes: notes)
    do { try md.write(toFile: mdOut, atomically: true, encoding: .utf8) } catch { fail("\(error)") }
    log("wrote \(jsonOut) and \(mdOut)")

default:
    fail("unknown command \(command)")
}
