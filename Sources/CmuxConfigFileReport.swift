// cmux-rbf (#cm-119.2): what `reload_config` says about the global cmux.json. In the app and the CLI, which
// uses only `CmuxConfigFileReport.prefix`. Plain values in, text out: no disk and no app state.
import CmuxFoundation
import Foundation

/// One line of the answer: where a setting is in the file, and what is wrong with it.
struct CmuxConfigFileProblem: Equatable, Sendable {
    /// Nil when the text could not be walked: no line is better than a wrong one.
    var line: Int?
    var place: String
    var words: String
}

/// Where every setting sits in the file as written, comments and all.
struct CmuxConfigSettingLines {
    /// Places in the checker's own form (`$.actions['deploy.prod'].type`), each with its line, counted from 1.
    private(set) var line: [String: Int] = [:]
    /// A setting whose name is already used beside it. cmux reads the first one and never sees this one.
    private(set) var repeats: [CmuxConfigFileProblem] = []
    /// The names cmux's readers use for a setting, each to its place.
    private var named: [String: String] = [:]
    private var starts: [String.Index] = []

    /// False when the walk could not follow a text the JSON reader took. Then no setting has a line.
    let walked: Bool

    init(_ source: String) {
        guard let root = JSONCObjectEditor.rootObject(in: source) else {
            walked = false
            return
        }
        walked = true
        var index = source.startIndex
        starts = [index]
        while index < source.endIndex {
            let character = source[index]
            index = source.index(after: index)
            if JSONCParser.isLineTerminator(character) { starts.append(index) }
        }
        object(root, "$", "", source)
    }

    /// Two settings the readers take under a second name. A complaint uses the first; the file may hold the second.
    private static let otherNames = [
        "ui.newWorkspace.contextMenu": "ui.newWorkspace.rightClick",
        "ui.surfaceTabBar.buttons": "surfaceTabBarButtons",
    ]

    /// Whether the file itself has this setting, under its first name or its second.
    func holds(_ name: String) -> Bool {
        line[place(named: name)] != nil
    }

    /// The place a reader's name means. A name the file doesn't hold (a missing key) goes under the longest one it does.
    func place(named name: String) -> String {
        var plain = Self.plain(name)
        for (first, second) in Self.otherNames where plain.hasPrefix(first) && named[plain] == nil && named[second] != nil {
            plain = second + plain.dropFirst(first.count)
        }
        if plain.isEmpty || plain == "root" { return "$" }
        if let place = named[plain] { return place }
        var cut = plain.endIndex
        while let dot = plain[..<cut].lastIndex(of: "."), dot > plain.startIndex {
            if let place = named[String(plain[..<dot])] { return place + String(plain[dot...]) }
            cut = dot
        }
        return "$." + name
    }

    /// The place's own line, or that of the nearest place around it: a missing key has no line of its own.
    /// Nil when no part of the place is in the file. The top level itself is line 1.
    func nearestLine(_ place: String) -> Int? {
        guard walked else { return nil }
        var current = place
        while true {
            if let found = line[current] { return found }
            guard let cut = current.lastIndex(where: { $0 == "." || $0 == "[" }), cut > current.startIndex else {
                return place == "$" ? 1 : nil
            }
            current = String(current[..<cut])
        }
    }

    static func shown(_ place: String) -> String {
        place == "$" ? "" : String(place.dropFirst(place.hasPrefix("$.") ? 2 : 1))
    }

    /// The checker's own rule for a child's place.
    static func child(_ place: String, key: String) -> String {
        if key.range(of: #"^[A-Za-z_][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil {
            return "\(place).\(key)"
        }
        let escaped = key.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return "\(place)['\(escaped)']"
    }

    /// One spelling for the ways cmux's readers write a name: `packs.Index 0`, `packs[0]`, `byCwd[~/x]`.
    private static func plain(_ name: String) -> String {
        name.replacingOccurrences(of: "[", with: ".")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: ".Index ", with: ".")
    }

    private func number(_ index: String.Index) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= index {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    private mutating func object(
        _ object: JSONCObjectEditor.ObjectRange,
        _ place: String,
        _ name: String,
        _ source: String
    ) {
        for property in object.properties {
            let childPlace = Self.child(place, key: property.key)
            let childLine = number(property.keyStart)
            if let first = line[childPlace] {
                repeats.append(CmuxConfigFileProblem(
                    line: childLine,
                    place: Self.shown(childPlace),
                    words: "is in the file twice; cmux uses the one on line \(first)"
                ))
                continue
            }
            let childName = name.isEmpty ? property.key : "\(name).\(property.key)"
            line[childPlace] = childLine
            named[Self.plain(childName)] = childPlace
            // The readers trim the names of actions and brokers.
            let trimmedKey = property.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = Self.plain(name.isEmpty ? trimmedKey : "\(name).\(trimmedKey)")
            if named[trimmed] == nil { named[trimmed] = childPlace }
            value(property.valueStart, childPlace, childName, source)
        }
    }

    private mutating func value(_ start: String.Index, _ place: String, _ name: String, _ source: String) {
        if source[start] == "{", let found = JSONCObjectEditor.parseObject(in: source, at: start) {
            object(found, place, name, source)
        }
        guard source[start] == "[" else { return }
        var index = source.index(after: start)
        var position = 0
        while true {
            index = JSONCObjectEditor.skipWhitespaceAndComments(in: source, from: index)
            guard index < source.endIndex, source[index] != "]" else { return }
            if source[index] == "," {
                index = source.index(after: index)
                continue
            }
            let itemPlace = "\(place)[\(position)]"
            let itemName = "\(name)[\(position)]"
            line[itemPlace] = number(index)
            named[Self.plain(itemName)] = itemPlace
            value(index, itemPlace, itemName, source)
            position += 1
            guard let end = JSONCObjectEditor.skipValue(in: source, from: index) else { return }
            index = end
        }
    }
}

enum CmuxConfigFileReport {
    /// Both answers about the file start so, and nothing else on the socket does. The socket event mapper and
    /// `cmux config set` take an answer that starts so as a reload that happened.
    static let prefix = "ERROR: cmux.json "
    static let reloadedAnswer = "OK Reloaded config"
    static let couldNotBeOpened = "The file could not be opened"

    /// What one of cmux's own readers refused: its name for the setting, and its words.
    /// `canBeInAPack`: the actions reader merges the packs into the file, and gives both the file's path.
    /// When the file doesn't hold the setting, it's a pack's, or it's one of cmux's own default buttons or menu items.
    struct Refusal: Sendable {
        var name: String
        var words: String
        var canBeInAPack = false
    }

    static let placesTheCheckerJudgesInShortcuts: Set<String> = [
        "$.shortcuts", "$.shortcuts.bindings", "$.shortcuts.when", "$.shortcuts.showModifierHoldHints",
    ]

    static func problems(source: String, root: Any, shortcuts: [Refusal], readers: [Refusal]) -> [CmuxConfigFileProblem] {
        let lines = CmuxConfigSettingLines(source)
        var found: [(place: String, words: String)] = CmuxConfigSemanticValidator(scope: .global)
            .validate(jsonObject: root)
            .filter { !isAtOrBelow($0.path, "$.shortcuts") || placesTheCheckerJudgesInShortcuts.contains($0.path) }
            .map { ($0.path, $0.message) }
        found += shortcuts.map { (lines.place(named: $0.name), $0.words) }
        var elsewhere: [CmuxConfigFileProblem] = []
        for refusal in readers {
            if refusal.canBeInAPack, lines.walked, !lines.holds(refusal.name) {
                elsewhere.append(CmuxConfigFileProblem(line: nil, place: refusal.name, words: withoutName(refusal)))
                continue
            }
            let place = lines.place(named: refusal.name)
            if !found.contains(where: { isAtOrBelow($0.place, place) }) {
                found.append((place, withoutName(refusal)))
            }
        }
        // "does not match any allowed form" says nothing once a complaint at that place, or inside it, says more.
        let noForm = CmuxConfigValidationLocalization()
            .string("config.validation.form.none", defaultValue: "does not match any allowed form")
        let telling = found.filter { $0.words != noForm }
        found = telling + found.filter { candidate in
            candidate.words == noForm && !telling.contains { isAtOrBelow($0.place, candidate.place) }
        }
        var words: [String: [String]] = [:]
        for complaint in found where !(words[complaint.place]?.contains(complaint.words) ?? false) {
            words[complaint.place, default: []].append(complaint.words)
        }
        // One mistake in the file can fail in cmux's default buttons and menu too, with the same words. Its own line is enough.
        let said = Set(found.map(\.words))
        elsewhere.removeAll { said.contains($0.words) }
        elsewhere = elsewhere.map {
            CmuxConfigFileProblem(line: nil, place: $0.place, words: $0.words + " (not written in cmux.json itself)")
        }
        let inTheFile = words.map { place, joined in
            CmuxConfigFileProblem(
                line: lines.nearestLine(place),
                place: CmuxConfigSettingLines.shown(place),
                words: joined.joined(separator: "; ")
            )
        }
        return (inTheFile + lines.repeats + elsewhere)
            .sorted { ($0.line ?? .max, $0.place, $0.words) < ($1.line ?? .max, $1.place, $1.words) }
    }

    static func answer(path: String, problems: [CmuxConfigFileProblem]) -> String {
        if problems.isEmpty { return reloadedAnswer }
        let count = problems.count == 1 ? "1 problem" : "\(problems.count) problems"
        let first = "\(prefix)has \(count) and was not fully applied. The terminal config was reloaded."
        let rest = problems.map { problem in
            let line = problem.line.map { "\($0):" } ?? ""
            let place = problem.place.isEmpty ? "" : "\(problem.place): "
            return "\(path):\(line) \(place)\(problem.words)"
        }
        return ([first] + rest).joined(separator: "\n")
    }

    /// `message` is the settings reader's own: `<path>:<line>: <words>`, or without the line.
    static func answer(cannotBeRead message: String) -> String {
        "\(prefix)can't be read: \(message). cmux.json was not applied; the terminal config was reloaded."
    }

    /// `<path>:<line>: <words>`, without whichever of the line and the words there is none of.
    static func message(path: String, line: Int?, words: String) -> String {
        let location = line.map { "\(path):\($0)" } ?? path
        return words.isEmpty ? location : "\(location): \(words)"
    }

    /// The message for a file the JSON reader or the comment stripper gave up on.
    static func message(path: String, error: any Error) -> String {
        let system = error as NSError
        let reason = system.userInfo[NSDebugDescriptionErrorKey] as? String
        // The system's general sentence ("The data couldn’t be read…") says nothing about the file.
        let isGeneralSentence = system.domain == NSCocoaErrorDomain && system.code == NSPropertyListReadCorruptError
        var words = reason ?? (isGeneralSentence ? "" : error.localizedDescription)
        var line: Int?
        // The position is an undocumented text of the system's. Worded differently, the whole text shows with no line.
        if let position = words.range(of: #" around line (\d+), column \d+\.?\s*$"#, options: .regularExpression) {
            line = Int(words[position].split(separator: " ")[2].dropLast())
            words = String(words[..<position.lowerBound])
        }
        while words.hasSuffix(".") { words.removeLast() }
        return message(path: path, line: line, words: words)
    }

    /// The line where the file's value starts, below any comment above it.
    static func lineWhereTheValueStarts(in data: Data) -> Int? {
        guard let text = try? JSONCParser.source(data: data).text else { return nil }
        let start = JSONCObjectEditor.skipWhitespaceAndComments(in: text, from: text.startIndex)
        return 1 + text[..<start].filter(JSONCParser.isLineTerminator).count
    }

    /// A reader's words often open with its own name for the setting. The answer puts the place there itself.
    private static func withoutName(_ refusal: Refusal) -> String {
        for lead in ["\(refusal.name): ", "\(refusal.name) "] where !refusal.name.isEmpty && refusal.words.hasPrefix(lead) {
            return String(refusal.words.dropFirst(lead.count))
        }
        return refusal.words
    }

    private static func isAtOrBelow(_ place: String, _ around: String) -> Bool {
        place == around || place.hasPrefix(around + ".") || place.hasPrefix(around + "[")
    }
}
