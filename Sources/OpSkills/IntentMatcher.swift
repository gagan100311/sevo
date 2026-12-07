import Foundation
import OpCore

/// A deterministic match of a prompt against a skill's `deterministicPatterns`.
public struct IntentMatch: Sendable, Hashable {
    public struct Call: Sendable, Hashable {
        public var step: String
        public var tool: String
        public var arguments: [String: JSONValue]
    }
    public var skillId: String
    public var intentId: String
    public var pattern: String
    public var slots: [String: JSONValue]
    public var calls: [Call]
}

/// Matches prompts against skill grammar patterns such as `merge {sources:files} into {output:string}`
/// and fills the intent's plan template, with no model involved. A prompt that does not match a
/// pattern completely, or whose slot values do not have the declared type, does not match: it goes
/// to the planner instead. Plans with `forEach` or `fromStep` are left to the planner too.
public struct IntentMatcher: Sendable {
    enum Segment: Sendable, Hashable {
        case literal(String)
        case slot(name: String, type: String?)
    }

    struct Compiled: Sendable {
        var skillId: String
        var intent: SkillManifest.Intent
        var pattern: String
        var segments: [Segment]
        var literalCount: Int
    }

    let patterns: [Compiled]

    public init(manifests: [SkillManifest]) {
        var compiled: [Compiled] = []
        for manifest in manifests {
            for intent in manifest.intents {
                for pattern in intent.deterministicPatterns ?? [] {
                    let segments = Self.compile(pattern)
                    let literals = segments.filter { if case .literal = $0 { true } else { false } }.count
                    compiled.append(Compiled(skillId: manifest.id, intent: intent, pattern: pattern,
                                             segments: segments, literalCount: literals))
                }
            }
        }
        patterns = compiled
    }

    static func compile(_ pattern: String) -> [Segment] {
        pattern.split(whereSeparator: \.isWhitespace).map { raw in
            let s = String(raw)
            if s.hasPrefix("{"), s.hasSuffix("}") {
                let inner = s.dropFirst().dropLast().split(separator: ":", maxSplits: 1).map(String.init)
                return .slot(name: inner[0], type: inner.count > 1 ? inner[1] : nil)
            }
            return .literal(s.lowercased())
        }
    }

    static func words(_ prompt: String) -> [String] {
        var text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".!?".contains(last) { text.removeLast() }
        // Commas become their own word so file lists split cleanly.
        text = text.replacingOccurrences(of: ",", with: " , ")
        return text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public func match(_ prompt: String) -> IntentMatch? {
        let words = Self.words(prompt)
        guard !words.isEmpty else { return nil }
        var best: (match: IntentMatch, literals: Int)?
        for p in patterns {
            guard let bindings = Self.bind(p.segments, 0, words, 0, intent: p.intent, [:]),
                  let calls = Self.plan(p.intent, bindings) else { continue }
            if best == nil || p.literalCount > best!.literals {
                best = (IntentMatch(skillId: p.skillId, intentId: p.intent.id, pattern: p.pattern,
                                    slots: bindings, calls: calls), p.literalCount)
            }
        }
        return best?.match
    }

    static func bind(_ segments: [Segment], _ si: Int, _ words: [String], _ wi: Int,
                     intent: SkillManifest.Intent, _ bindings: [String: JSONValue]) -> [String: JSONValue]? {
        if si == segments.count { return wi == words.count ? bindings : nil }
        guard wi < words.count else { return nil }
        switch segments[si] {
        case .literal(let lit):
            guard words[wi].lowercased() == lit else { return nil }
            return bind(segments, si + 1, words, wi + 1, intent: intent, bindings)
        case .slot(let name, let declared):
            let type = declared ?? intent.slots[name]?.type ?? "string"
            let options = intent.slots[name]?.options
            for end in (wi + 1)...words.count {
                let text = words[wi..<end].joined(separator: " ").replacingOccurrences(of: " , ", with: ", ")
                guard let value = convert(text, type: type, options: options) else { continue }
                var next = bindings
                next[name] = value
                if let done = bind(segments, si + 1, words, end, intent: intent, next) { return done }
            }
            return nil
        }
    }

    static let deictic: Set<String> = ["this", "these", "that", "those", "it", "them", "selected", "all", "every",
                                       "my", "the", "a", "an", "some"]

    static func isFileName(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains(" "), !deictic.contains(text.lowercased()) else { return false }
        guard let dot = text.lastIndex(of: "."), dot != text.startIndex else { return false }
        let ext = text[text.index(after: dot)...]
        return !ext.isEmpty && ext.count <= 5 && ext.allSatisfy { $0.isLetter || $0.isNumber }
    }

    /// For file slots, `options` lists the allowed extensions ("pdf"); nil allows any.
    static func hasAllowedExtension(_ name: String, _ options: [String]?) -> Bool {
        guard let options else { return true }
        return options.contains((name as NSString).pathExtension.lowercased())
    }

    /// Page ranges as the PDF tools take them: "2-5", "1,3", "4-z". Spoken forms are
    /// normalised: "2 to 5", "1 and 3", "4 to the end", "3 through 6".
    static func pageRange(_ text: String) -> String? {
        var t = " " + text.lowercased() + " "
        for (spoken, written) in [(" to the end ", "-z "), (" to end ", "-z "), (" to the last ", "-z "), (" to last ", "-z "),
                                  (" onwards ", "-z "), (" through ", "-"), (" to ", "-"), (" and ", ",")] {
            t = t.replacingOccurrences(of: spoken, with: written)
        }
        let compact = t.filter { !$0.isWhitespace }
        let part = #"[0-9]+(-([0-9]+|z))?"#
        guard compact.range(of: "^\(part)(,\(part))*$", options: .regularExpression) != nil else { return nil }
        return compact
    }

    static func convert(_ text: String, type: String, options: [String]?) -> JSONValue? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        switch type {
        case "string":
            guard !trimmed.split(separator: " ").allSatisfy({ deictic.contains($0.lowercased()) }) else { return nil }
            return .string(trimmed)
        case "integer":
            guard let n = Int(trimmed) else { return nil }
            return .number(Double(n))
        case "number":
            guard let n = Double(trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : trimmed), n.isFinite else { return nil }
            return .number(n)
        case "file":
            return isFileName(trimmed) && hasAllowedExtension(trimmed, options) ? .string(trimmed) : nil
        case "folder":
            guard !trimmed.contains(" "), !deictic.contains(trimmed.lowercased()) else { return nil }
            return .string(trimmed)
        case "files":
            // Names separated by ",", "and" or "&"; a list cannot start or end with a separator.
            let parts = trimmed.replacingOccurrences(of: ",", with: " , ").split(whereSeparator: \.isWhitespace).map(String.init)
            func isSeparator(_ p: String) -> Bool { p == "," || p.lowercased() == "and" || p == "&" }
            guard let first = parts.first, let last = parts.last, !isSeparator(first), !isSeparator(last) else { return nil }
            var items: [String] = []
            for p in parts where !isSeparator(p) {
                guard isFileName(p), hasAllowedExtension(p, options) else { return nil }
                items.append(p)
            }
            return items.isEmpty ? nil : .array(items.map(JSONValue.string))
        case "enum":
            guard let match = options?.first(where: { $0.lowercased() == trimmed.lowercased() }) else { return nil }
            return .string(match)
        case "pageRange":
            return pageRange(trimmed).map(JSONValue.string)
        case "url":
            let lower = trimmed.lowercased()
            guard !trimmed.contains(" "), lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
            return .string(trimmed)
        default:
            // boolean, date and duration slots need a parser; leave them to the planner for now.
            return nil
        }
    }

    static func plan(_ intent: SkillManifest.Intent, _ bindings: [String: JSONValue]) -> [IntentMatch.Call]? {
        for (name, slot) in intent.slots where slot.required ?? true {
            if bindings[name] == nil { return nil }
        }
        var calls: [IntentMatch.Call] = []
        for step in intent.plan {
            if step.forEach != nil { return nil }
            var arguments: [String: JSONValue] = [:]
            for (key, source) in step.arguments {
                if let slot = source.slot {
                    if let value = bindings[slot] { arguments[key] = value }
                } else if let literal = source.literal {
                    arguments[key] = literal
                } else {
                    return nil  // fromStep needs execution results
                }
            }
            calls.append(IntentMatch.Call(step: step.step, tool: step.tool, arguments: arguments))
        }
        return calls
    }
}
