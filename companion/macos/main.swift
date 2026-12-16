// Ask AI companion: a menu-bar app that connects the Ask AI World of Warcraft
// addon to Claude or ChatGPT. See ../../README.md for how the bridge works.
//
// Game -> app: the addon draws the question as a black/white grid and takes a
// screenshot; this app reads the grid from the Screenshots folder and deletes it.
// App -> game: this app presses Ctrl+Option+Shift+F9, waits for the addon's
// "ready" screenshot, then pastes the answer with Cmd+V and restores the clipboard.

import AppKit
import ApplicationServices
import ImageIO
import Security
import ServiceManagement

// MARK: - Constants shared with the addon

let gridColumns = 200          // data columns; must match Beacon.lua
let frameHeaderBytes = 12
let kindQuestion = 1, kindReady = 2, kindPing = 3
let wowBundleID = "com.blizzard.worldofwarcraft"
let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "tga", "bmp"]
/// Seconds before start-up within which screenshots are still read as messages.
let recentMessageWindow: TimeInterval = 120

/// How long answers should be; the keys are stored in the settings.
let answerLengths: [(key: String, title: String, rule: String)] = [
    ("short", "Short",
     "Be very brief: give the answer in 1 to 3 short lines, with no preamble and no reasoning unless the player asks for it. Go longer only when the player explicitly asks for details or a guide."),
    ("normal", "Normal",
     "Be brief: lead with the answer, usually 2 to 6 short lines. Go longer only when the player asks for a guide or step-by-step help."),
    ("detailed", "Detailed",
     "Lead with the answer, then explain the reasoning and add useful tips, up to about 15 short lines. Go longer when the player asks for a guide or step-by-step help."),
]

/// The instructions sent to Claude, built from the current settings.
func systemPrompt() -> String {
    let lengthRule = (answerLengths.first { $0.key == Settings.answerLength } ?? answerLengths[1]).rule
    var prompt = basePrompt.replacingOccurrences(of: "{LENGTH}", with: lengthRule)
    let extra = Settings.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
    if !extra.isEmpty {
        prompt += "\n\nThe player's own preferences. Follow them over the defaults above, but always keep to plain text:\n" + extra
    }
    return prompt
}

let basePrompt = """
You are a World of Warcraft expert answering questions in the player's in-game chat window (the "Ask AI" tab).

The game is the "WoW Forever" client: classic-era (vanilla-style) content on a modern client, which may differ from the original game in places. Questions can come with:
- <character>: the player's character as read from the game right now (level, race, class, talents, gear, stats, quest log). It is sent again whenever it changes.
- Details of every item or quest the player linked, read from the in-game tooltips and quest log. Items they would replace are listed as "Currently equipped".
Trust this game data over your memory when the two disagree. If you are not sure something applies to this version, say so in a few words.

How to answer:
- Plain text only. The chat window cannot show Markdown: no asterisks, # headings, tables or code blocks. Short lines; a line starting with "- " is fine for a list.
- {LENGTH}
- Write item, quest, spell and talent names exactly as the game spells them, in square brackets like [Name], so the chat can make them clickable.
- Gear: weigh the stats for this character's class, talents and level, and give a clear recommendation.
- Quests: give concrete directions - where to go (zone, landmarks, rough coordinates if you know them), what to kill or collect, and useful tips.
- Talents: recommend specific next points for this character's build and level.
- Reply in the language the player wrote in.
"""

// MARK: - Settings

enum Settings {
    private static let defaults = UserDefaults.standard

    static var defaultScreenshotsDir: String {
        // The app normally lives in <game>/Interface/AddOns/AskAI/companion/.
        var game = Bundle.main.bundleURL
        for _ in 0..<5 { game.deleteLastPathComponent() }
        if FileManager.default.fileExists(atPath: game.appendingPathComponent("Interface").path) {
            return game.appendingPathComponent("Screenshots").path
        }
        return "/Applications/World of Warcraft/_forever_/Screenshots"
    }

    static var screenshotsDir: String {
        get {
            let saved = defaults.string(forKey: "screenshotsDir") ?? ""
            return saved.isEmpty ? defaultScreenshotsDir : saved
        }
        set { defaults.set(newValue, forKey: "screenshotsDir") }
    }
    static var model: String {
        get {
            let saved = defaults.string(forKey: "model") ?? ""
            return saved.isEmpty ? "claude-opus-5-5" : saved
        }
        set { defaults.set(newValue, forKey: "model") }
    }
    static var effort: String {
        get { defaults.string(forKey: "effort") ?? "medium" }
        set { defaults.set(newValue, forKey: "effort") }
    }
    /// "short", "normal" or "detailed".
    static var answerLength: String {
        get { defaults.string(forKey: "answerLength") ?? "normal" }
        set { defaults.set(newValue, forKey: "answerLength") }
    }
    /// "claude" or "openai".
    static var provider: String {
        get { defaults.string(forKey: "provider") ?? "claude" }
        set { defaults.set(newValue, forKey: "provider") }
    }
    static var openAIModel: String {
        get {
            let saved = defaults.string(forKey: "openAIModel") ?? ""
            return saved.isEmpty ? "gpt-6.2-astra" : saved
        }
        set { defaults.set(newValue, forKey: "openAIModel") }
    }
    /// Free-text preferences added to the instructions for the AI.
    static var instructions: String {
        get { defaults.string(forKey: "instructions") ?? "" }
        set { defaults.set(newValue, forKey: "instructions") }
    }
    /// "auto", "api" or "cli".
    static var backend: String {
        get { defaults.string(forKey: "backend") ?? "auto" }
        set { defaults.set(newValue, forKey: "backend") }
    }
}

/// API keys live in the login Keychain, never in a file.
struct KeyStore {
    static let anthropic = KeyStore(account: "anthropic-api-key")
    static let openAI = KeyStore(account: "openai-api-key")

    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.askai.companion",
         kSecAttrAccount as String: account]
    }

    func load() -> String? {
        #if ASKAI_TEST
        return nil   // tests never touch the real Keychain
        #endif
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    func save(_ key: String) {
        SecItemDelete(query as CFDictionary)
        var request = query
        request[kSecValueData as String] = Data(key.utf8)
        SecItemAdd(request as CFDictionary, nil)
    }

    func remove() {
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Reading the grid from a screenshot

struct GrayImage {
    let width: Int
    let height: Int
    let pixels: [UInt8]   // row 0 is the top of the image

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        pixels = buffer
    }

    func lum(_ x: Int, _ y: Int) -> Int {
        Int(pixels[y * width + x])
    }
}

enum Decoded {
    case notOurs
    case corrupt
    case frame(kind: Int, id: Int, payload: Data)
}

func adler32(_ data: Data) -> UInt32 {
    var a: UInt32 = 1, b: UInt32 = 0
    for byte in data {
        a = (a + UInt32(byte)) % 65521
        b = (b + a) % 65521
    }
    return b << 16 | a
}

/// Centres of the alternating white/black timing cells at the start of a line.
func timingCentres(_ values: [Bool], cell: Int, limit: Int?) -> [Double] {
    var centres: [Double] = []
    var start = 0
    var index = 0
    var i = 1
    while i <= values.count {
        if i == values.count || values[i] != values[start] {
            let length = i - start
            if values[start] != (index % 2 == 0) { break }
            // The run after the last timing cell merges with the black margin.
            if Double(length) < 0.5 * Double(cell) || Double(length) > 1.6 * Double(cell) { break }
            centres.append(Double(start) + Double(length) / 2)
            if let limit, centres.count == limit { break }
            index += 1
            start = i
        }
        i += 1
    }
    return centres
}

func decodeGrid(_ image: GrayImage) -> Decoded {
    var threshold = 128
    guard image.width >= 50, image.height >= 20, image.lum(1, 1) >= threshold else { return .notOurs }

    // Size of the top-left (white) cell.
    guard let cellW = (0..<min(image.width, 64)).first(where: { image.lum($0, 1) < threshold }),
          let cellH = (0..<min(image.height, 64)).first(where: { image.lum(1, $0) < threshold }),
          cellW >= 2, cellH >= 2 else { return .notOurs }

    let y0 = cellH / 2
    let row = (0..<min(image.width, cellW * (gridColumns + 4))).map { image.lum($0, y0) > threshold }
    let colX = timingCentres(row, cell: cellW, limit: gridColumns + 1)
    guard colX.count == gridColumns + 1 else { return .notOurs }
    let x0 = cellW / 2
    let column = (0..<image.height).map { image.lum(x0, $0) > threshold }
    let rowY = timingCentres(column, cell: cellH, limit: nil)
    guard rowY.count >= 2 else { return .notOurs }

    // Refine the threshold from the timing cells.
    var white = 0, black = 0, whites = 0, blacks = 0
    for (i, x) in colX.enumerated() {
        if i % 2 == 0 { white += image.lum(Int(x), y0); whites += 1 } else { black += image.lum(Int(x), y0); blacks += 1 }
    }
    threshold = (white / whites + black / blacks) / 2

    let capacity = (rowY.count - 1) * gridColumns / 8

    func read(_ count: Int) -> Data {
        var out = Data(capacity: count)
        var value: UInt8 = 0
        var bits = 0
        for y in rowY.dropFirst() {
            for x in colX.dropFirst() {
                value = value << 1 | (image.lum(Int(x), Int(y)) > threshold ? 1 : 0)
                bits += 1
                if bits == 8 {
                    out.append(value)
                    value = 0
                    bits = 0
                    if out.count == count { return out }
                }
            }
        }
        return out
    }

    guard capacity >= frameHeaderBytes else { return .notOurs }
    let head = [UInt8](read(frameHeaderBytes))
    guard head.count == frameHeaderBytes, head[0] == 0x41, head[1] == 0x49, head[2] == 1 else { return .notOurs }
    let kind = Int(head[3])
    let id = Int(head[4]) << 8 | Int(head[5])
    let length = Int(head[6]) << 8 | Int(head[7])
    let checksum = UInt32(head[8]) << 24 | UInt32(head[9]) << 16 | UInt32(head[10]) << 8 | UInt32(head[11])
    guard frameHeaderBytes + length <= capacity else { return .corrupt }
    let frame = read(frameHeaderBytes + length)
    let payload = frame.subdata(in: frameHeaderBytes..<frame.count)
    guard adler32(payload) == checksum else { return .corrupt }
    return .frame(kind: kind, id: id, payload: payload)
}

// MARK: - Talking to the AI

struct AskError: Error {
    let message: String
}

final class Conversation {
    var apiMessages: [[String: Any]] = []     // assistant content is kept exactly as returned
    var cliTurns: [(speaker: String, text: String)] = []
    var openAIInput: [[String: Any]] = []     // plain user and assistant messages
    var backendName: String?                  // a switch of connection starts afresh
    var context: String?
    var turns = 0

    func reset() {
        apiMessages = []
        cliTurns = []
        openAIInput = []
        backendName = nil
        context = nil
        turns = 0
    }
}

enum Backend {
    case api(key: String)
    case cli(path: String)
    case openAI(key: String)

    static func findCLI() -> String? {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The connection to use with the current settings, or nil if none is set up.
    static func current() -> Backend? {
        if Settings.provider == "openai" { return KeyStore.openAI.load().map { .openAI(key: $0) } }
        let choice = Settings.backend
        if choice != "cli", let key = KeyStore.anthropic.load() { return .api(key: key) }
        if choice != "api", let path = findCLI() { return .cli(path: path) }
        return nil
    }

    var name: String {
        switch self {
        case .api: return "Anthropic API"
        case .cli: return "Claude Code login"
        case .openAI: return "OpenAI API"
        }
    }

    /// The AI's name, for messages to the player.
    var aiName: String {
        if case .openAI = self { return "ChatGPT" }
        return "Claude"
    }

    /// The AI that the settings point at, set up or not.
    static var chosenAIName: String { Settings.provider == "openai" ? "ChatGPT" : "Claude" }
}

func askAPI(key: String, conversation: Conversation, text: String) -> Result<String, AskError> {
    conversation.apiMessages.append(["role": "user", "content": text])
    func fail(_ message: String) -> Result<String, AskError> {
        conversation.apiMessages.removeLast()
        return .failure(AskError(message: message))
    }

    var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 300
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
    request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
    let body: [String: Any] = [
        "model": Settings.model,
        "max_tokens": 16000,
        "system": systemPrompt(),
        "output_config": ["effort": Settings.effort],
        "fallbacks": "default",
        "messages": conversation.apiMessages,
    ]
    guard let encoded = try? JSONSerialization.data(withJSONObject: body) else { return fail("Could not build the request.") }
    request.httpBody = encoded

    var responseData: Data?
    var status = 0
    var transportError: Error?
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        responseData = data
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        transportError = error
        done.signal()
    }.resume()
    done.wait()

    if transportError != nil { return fail("Could not reach Claude. Check the internet connection.") }
    let json = responseData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    if status != 200 {
        let detail = (json?["error"] as? [String: Any])?["message"] as? String ?? "no details"
        switch status {
        case 401: return fail("Claude rejected the API key. Check it in the Ask AI settings.")
        case 429: return fail("Claude is rate limited right now. Try again in a minute.")
        default: return fail("Claude API error \(status): \(detail)")
        }
    }
    guard let json, let content = json["content"] as? [[String: Any]] else { return fail("Claude sent an unreadable reply.") }
    if json["stop_reason"] as? String == "refusal" { return fail("Claude declined to answer that one.") }
    let answer = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if answer.isEmpty { return fail("Claude sent an empty reply.") }
    conversation.apiMessages.append(["role": "assistant", "content": content])
    return .success(answer)
}

/// Sends a request and waits for the reply; returns the status code, the parsed JSON and whether it arrived at all.
func postJSON(_ request: URLRequest) -> (status: Int, json: [String: Any]?, reached: Bool) {
    var responseData: Data?
    var status = 0
    var transportError: Error?
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        responseData = data
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        transportError = error
        done.signal()
    }.resume()
    done.wait()
    let json = responseData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    return (status, json, transportError == nil)
}

/// ChatGPT through the OpenAI Responses API. Nothing is stored at OpenAI
/// (`store: false`); the conversation is resent as plain messages each time.
func askOpenAI(key: String, conversation: Conversation, text: String) -> Result<String, AskError> {
    conversation.openAIInput.append(["role": "user", "content": text])
    func fail(_ message: String) -> Result<String, AskError> {
        conversation.openAIInput.removeLast()
        return .failure(AskError(message: message))
    }

    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 300
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    let body: [String: Any] = [
        "model": Settings.openAIModel,
        "instructions": systemPrompt(),
        "input": conversation.openAIInput,
        "reasoning": ["effort": Settings.effort],
        "max_output_tokens": 16000,
        "store": false,
    ]
    guard let encoded = try? JSONSerialization.data(withJSONObject: body) else { return fail("Could not build the request.") }
    request.httpBody = encoded

    let (status, json, reached) = postJSON(request)
    if !reached { return fail("Could not reach ChatGPT. Check the internet connection.") }
    if status != 200 {
        let detail = (json?["error"] as? [String: Any])?["message"] as? String ?? "no details"
        switch status {
        case 401: return fail("OpenAI rejected the API key. Check it in the Ask AI settings.")
        case 429: return fail("ChatGPT is rate limited or out of credit: \(detail)")
        default: return fail("OpenAI API error \(status): \(detail)")
        }
    }
    guard let json, let output = json["output"] as? [[String: Any]] else { return fail("ChatGPT sent an unreadable reply.") }
    let parts = output.filter { $0["type"] as? String == "message" }
        .flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
    let answer = parts.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if answer.isEmpty {
        if parts.contains(where: { $0["type"] as? String == "refusal" }) { return fail("ChatGPT declined to answer that one.") }
        if let reason = (json["incomplete_details"] as? [String: Any])?["reason"] as? String {
            return fail("ChatGPT stopped before answering (\(reason)).")
        }
        return fail("ChatGPT sent an empty reply.")
    }
    conversation.openAIInput.append(["role": "assistant", "content": answer])
    return .success(answer)
}

func askCLI(path: String, conversation: Conversation, text: String) -> Result<String, AskError> {
    conversation.cliTurns.append((speaker: "player", text: text))
    func fail(_ message: String) -> Result<String, AskError> {
        conversation.cliTurns.removeLast()
        return .failure(AskError(message: message))
    }

    var prompt = text
    if conversation.cliTurns.count > 1 {
        let parts = conversation.cliTurns.map { "<\($0.speaker)>\n\($0.text)\n</\($0.speaker)>" }
        prompt = "Our conversation so far, oldest first:\n\n" + parts.joined(separator: "\n\n") + "\n\nAnswer the player's last message."
    }

    let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("askai-companion")
    try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-p", "--model", Settings.model, "--effort", Settings.effort,
                         "--system-prompt", systemPrompt(), "--tools", "", "--no-session-persistence",
                         "--output-format", "text"]
    process.currentDirectoryURL = workDir
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    process.environment = environment
    let input = Pipe(), output = Pipe(), errors = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors

    do { try process.run() } catch { return fail("Could not start Claude Code.") }
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: timeout)
    input.fileHandleForWriting.write(Data(prompt.utf8))
    try? input.fileHandleForWriting.close()
    var errorData = Data()
    let errorReader = DispatchGroup()
    DispatchQueue.global().async(group: errorReader) { errorData = errors.fileHandleForReading.readDataToEndOfFile() }
    let outputData = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    errorReader.wait()
    timeout.cancel()

    let answer = String(decoding: outputData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if process.terminationStatus != 0 || answer.isEmpty {
        let errorText = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var detail = (errorText.isEmpty ? answer : errorText).components(separatedBy: "\n").first ?? ""
        if detail.isEmpty { detail = "no output" }
        let lowered = detail.lowercased()
        if lowered.contains("auth") || lowered.contains("login") {
            detail += " - open Terminal, run `claude` and sign in with /login."
        }
        return fail("Claude Code: " + detail)
    }
    conversation.cliTurns.append((speaker: "assistant", text: answer))
    return .success(answer)
}

/// Answers questions one at a time, off the main thread.
final class Brain {
    private let queue = DispatchQueue(label: "askai.brain")
    private var conversations: [String: Conversation] = [:]
    private let maxTurns = 20

    func answer(payload: Data, completion: @escaping (Result<String, AskError>) -> Void) {
        queue.async {
            let result = self.answerNow(payload)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func answerNow(_ payload: Data) -> Result<String, AskError> {
        var fields = String(decoding: payload, as: UTF8.self).components(separatedBy: "\u{1f}")
        while fields.count < 4 { fields.append("") }
        let who = fields[0], flags = fields[1], question = fields[2], character = fields[3]

        guard let backend = Backend.current() else {
            return .failure(AskError(message: "\(Backend.chosenAIName) is not set up yet. Open Settings from the Ask AI menu-bar icon."))
        }
        let conversation = conversations[who] ?? Conversation()
        conversations[who] = conversation
        if flags.contains("reset") || conversation.turns >= maxTurns || conversation.backendName != backend.name {
            conversation.reset()
            conversation.backendName = backend.name
        }

        var text = question
        if !character.isEmpty && character != conversation.context {
            text = "<character>\n\(character)\n</character>\n\n\(question)"
        }
        let result: Result<String, AskError>
        switch backend {
        case .api(let key): result = askAPI(key: key, conversation: conversation, text: text)
        case .cli(let path): result = askCLI(path: path, conversation: conversation, text: text)
        case .openAI(let key): result = askOpenAI(key: key, conversation: conversation, text: text)
        }
        if case .success = result {
            conversation.context = character.isEmpty ? conversation.context : character
            conversation.turns += 1
        }
        return result
    }
}

// MARK: - Talking to the game

enum Keyboard {
    static var trusted: Bool { AXIsProcessTrusted() }

    private static func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, source: CGEventSource) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
        usleep(8000)
    }

    /// Presses `key` while holding `modifiers` (pairs of key code and flag), like a person would.
    private static func chord(_ key: CGKeyCode, modifiers: [(CGKeyCode, CGEventFlags)]) -> Bool {
        guard trusted, let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        var flags: CGEventFlags = []
        for (code, flag) in modifiers {
            flags.insert(flag)
            post(code, down: true, flags: flags, source: source)
        }
        post(key, down: true, flags: flags, source: source)
        usleep(20000)
        post(key, down: false, flags: flags, source: source)
        for (code, flag) in modifiers.reversed() {
            flags.remove(flag)
            post(code, down: false, flags: flags, source: source)
        }
        return true
    }

    /// Ctrl+Option+Shift+F9: the addon binds ALT-CTRL-SHIFT-F9.
    static func pressHotkey() -> Bool {
        chord(101, modifiers: [(59, .maskControl), (58, .maskAlternate), (56, .maskShift)])
    }

    /// Cmd+V.
    static func pressPaste() -> Bool {
        chord(9, modifiers: [(55, .maskCommand)])
    }
}

func wowIsFront() -> Bool {
    NSWorkspace.shared.frontmostApplication?.bundleIdentifier == wowBundleID
}

func encodeReply(id: Int, status: String, body: String) -> String {
    "#AAI1#" + Data("\(id)\n\(status)\n\(body)".utf8).base64EncodedString() + "#END"
}

/// Hands answers to the game one at a time: hotkey, wait for "ready", paste.
final class Delivery {
    private(set) var outbox: [String] = []
    private var waiting = false
    private var ready = false
    private var nextTry = Date.distantPast
    private var deadline = Date.distantPast

    var busy: Bool { !outbox.isEmpty }

    func push(_ payload: String) { outbox.append(payload) }
    func onReady() { ready = true }

    func step() {
        let now = Date()
        if !waiting {
            guard !outbox.isEmpty, now >= nextTry else { return }
            guard wowIsFront() else { nextTry = now.addingTimeInterval(1); return }
            ready = false
            guard Keyboard.pressHotkey() else { nextTry = now.addingTimeInterval(5); return }
            waiting = true
            deadline = now.addingTimeInterval(4)
        } else if ready {
            waiting = false
            nextTry = now.addingTimeInterval(2)
            guard wowIsFront() else { return }
            if paste(outbox[0]) {
                outbox.removeFirst()
                nextTry = now.addingTimeInterval(1)
            }
        } else if now > deadline {
            // Busy typing, in combat, or the game missed the key: try again.
            waiting = false
            nextTry = now.addingTimeInterval(2)
        }
    }

    private func paste(_ text: String) -> Bool {
        let board = NSPasteboard.general
        let previous = board.string(forType: .string)
        board.clearContents()
        board.setString(text, forType: .string)
        let ours = board.changeCount
        let pasted = Keyboard.pressPaste()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard board.changeCount == ours else { return }   // you copied something else meanwhile
            board.clearContents()
            if let previous { board.setString(previous, forType: .string) }
        }
        return pasted
    }
}

/// Finds new screenshots that carry a message from the addon.
final class ScreenshotWatcher {
    private var folder = ""
    private var seen: Set<String> = []
    private var pending: [String: (size: Int, attempts: Int)] = [:]

    private func list() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { imageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    func poll() -> [(kind: Int, id: Int, payload: Data)] {
        if folder != Settings.screenshotsDir {
            folder = Settings.screenshotsDir
            // Screenshots taken shortly before the app started may be questions
            // asked while it was not running yet: only older ones are skipped.
            let cutoff = Date().addingTimeInterval(-recentMessageWindow)
            seen = Set(list().filter { name in
                let path = (folder as NSString).appendingPathComponent(name)
                let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                return (modified ?? .distantPast) < cutoff
            })
            pending = [:]
            return []
        }
        var found: [(kind: Int, id: Int, payload: Data)] = []
        for name in list() where !seen.contains(name) {
            let path = (folder as NSString).appendingPathComponent(name)
            let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
            let state = pending[name] ?? (size: -1, attempts: 0)
            if size == 0 || size != state.size {
                pending[name] = (size: size, attempts: state.attempts)   // still being written
                continue
            }
            var result = Decoded.corrupt
            if let image = GrayImage(url: URL(fileURLWithPath: path)) { result = decodeGrid(image) }
            switch result {
            case .frame(let kind, let id, let payload):
                try? FileManager.default.removeItem(atPath: path)   // our own grid screenshot, not one of yours
                found.append((kind: kind, id: id, payload: payload))
            case .corrupt where state.attempts < 3:
                pending[name] = (size: size, attempts: state.attempts + 1)
                continue
            default:
                break
            }
            seen.insert(name)
            pending[name] = nil
        }
        return found
    }
}

// MARK: - Settings window

final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let providerPopup = NSPopUpButton()
    private let backendPopup = NSPopUpButton()
    private let keyField = NSSecureTextField()
    private let modelField = NSTextField()
    private let openAIKeyField = NSSecureTextField()
    private let openAIModelField = NSTextField()
    private var grid: NSGridView!
    private var claudeRows: [Int] = []
    private var openAIRows: [Int] = []
    private let effortPopup = NSPopUpButton()
    private let folderField = NSTextField()
    private let lengthPopup = NSPopUpButton()
    private let instructionsField = NSTextField()
    private let backends = [("auto", "Automatic"), ("api", "Anthropic API key"), ("cli", "Claude Code login")]
    private let efforts = ["low", "medium", "high"]
    private let providers = [("claude", "Claude"), ("openai", "ChatGPT")]

    func show() {
        if window == nil { build() }
        load()
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        return field
    }

    private func build() {
        providerPopup.addItems(withTitles: providers.map { $0.1 })
        providerPopup.target = self
        providerPopup.action = #selector(providerChanged)
        backendPopup.addItems(withTitles: backends.map { $0.1 })
        effortPopup.addItems(withTitles: efforts.map { $0.capitalized })
        lengthPopup.addItems(withTitles: answerLengths.map { $0.title })
        for field in [keyField, modelField, openAIKeyField, openAIModelField, folderField, instructionsField] {
            field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }
        // A few wrapping lines for the player's own instructions.
        instructionsField.usesSingleLineMode = false
        instructionsField.cell?.wraps = true
        instructionsField.cell?.isScrollable = false
        instructionsField.placeholderString = "Optional, e.g. \"No greetings. Always answer in English.\""
        instructionsField.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let removeKey = NSButton(title: "Remove Key", target: self, action: #selector(removeKey))
        let keyRow = NSStackView(views: [keyField, removeKey])
        let removeOpenAIKey = NSButton(title: "Remove Key", target: self, action: #selector(removeOpenAIKey))
        let openAIKeyRow = NSStackView(views: [openAIKeyField, removeOpenAIKey])
        let choose = NSButton(title: "Choose...", target: self, action: #selector(chooseFolder))
        let folderRow = NSStackView(views: [folderField, choose])

        let note = NSTextField(wrappingLabelWithString:
            "Automatic uses the API key if one is saved, otherwise your Claude Code login. The key is stored in your Keychain.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        let openAINote = NSTextField(wrappingLabelWithString:
            "Needs an OpenAI API key (platform.openai.com), billed per use. A ChatGPT Plus subscription does not include one. The key is stored in your Keychain.")
        openAINote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        openAINote.textColor = .secondaryLabelColor
        for text in [note, openAINote] { text.preferredMaxLayoutWidth = 400 }

        let save = NSButton(title: "Save", target: self, action: #selector(save))
        save.keyEquivalent = "\r"

        let grid = NSGridView(views: [
            [label("AI:"), providerPopup],
            [label("Connect with:"), backendPopup],          // rows 1-4: Claude
            [label("API key:"), keyRow],
            [NSGridCell.emptyContentView, note],
            [label("Model:"), modelField],
            [label("OpenAI API key:"), openAIKeyRow],        // rows 5-7: ChatGPT
            [NSGridCell.emptyContentView, openAINote],
            [label("Model:"), openAIModelField],
            [label("Effort:"), effortPopup],
            [label("Answer length:"), lengthPopup],
            [label("Your instructions:"), instructionsField],
            [label("Screenshots folder:"), folderRow],
            [NSGridCell.emptyContentView, save],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.cell(for: save)?.xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        self.grid = grid
        claudeRows = [1, 2, 3, 4]
        openAIRows = [5, 6, 7]

        let content = NSView()
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        ])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Ask AI Settings"
        window.isReleasedWhenClosed = false
        window.contentView = content
        window.delegate = self
        self.window = window
    }

    /// Shows only the rows for the chosen AI.
    private func showProviderRows() {
        let openAI = providers[max(0, providerPopup.indexOfSelectedItem)].0 == "openai"
        for row in claudeRows { grid.row(at: row).isHidden = openAI }
        for row in openAIRows { grid.row(at: row).isHidden = !openAI }
        if let window, let content = window.contentView {
            content.layoutSubtreeIfNeeded()
            window.setContentSize(content.fittingSize)   // no gap where the hidden rows were
        }
    }

    @objc private func providerChanged() {
        showProviderRows()
    }

    private func load() {
        providerPopup.selectItem(at: providers.firstIndex { $0.0 == Settings.provider } ?? 0)
        showProviderRows()
        openAIModelField.stringValue = Settings.openAIModel
        openAIKeyField.stringValue = ""
        openAIKeyField.placeholderString = KeyStore.openAI.load() == nil ? "sk-..." : "Saved - type a new key to replace it"
        backendPopup.selectItem(at: backends.firstIndex { $0.0 == Settings.backend } ?? 0)
        effortPopup.selectItem(at: efforts.firstIndex(of: Settings.effort) ?? 1)
        lengthPopup.selectItem(at: answerLengths.firstIndex { $0.key == Settings.answerLength } ?? 1)
        instructionsField.stringValue = Settings.instructions
        modelField.stringValue = Settings.model
        folderField.stringValue = Settings.screenshotsDir
        keyField.stringValue = ""
        keyField.placeholderString = KeyStore.anthropic.load() == nil ? "sk-ant-..." : "Saved - type a new key to replace it"
    }

    @objc private func save() {
        Settings.provider = providers[max(0, providerPopup.indexOfSelectedItem)].0
        Settings.openAIModel = openAIModelField.stringValue.trimmingCharacters(in: .whitespaces)
        let openAIKey = openAIKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !openAIKey.isEmpty { KeyStore.openAI.save(openAIKey) }
        Settings.backend = backends[max(0, backendPopup.indexOfSelectedItem)].0
        Settings.effort = efforts[max(0, effortPopup.indexOfSelectedItem)]
        Settings.answerLength = answerLengths[max(0, lengthPopup.indexOfSelectedItem)].key
        Settings.instructions = instructionsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        Settings.model = modelField.stringValue.trimmingCharacters(in: .whitespaces)
        Settings.screenshotsDir = folderField.stringValue.trimmingCharacters(in: .whitespaces)
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { KeyStore.anthropic.save(key) }
        window?.close()
    }

    @objc private func removeKey() {
        KeyStore.anthropic.remove()
        load()
    }

    @objc private func removeOpenAIKey() {
        KeyStore.openAI.remove()
        load()
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: folderField.stringValue)
        if panel.runModal() == .OK, let url = panel.url {
            folderField.stringValue = url.path
        }
    }
}

// MARK: - Updates

/// Where new versions are announced. The hidden "updateFeedURL" setting points
/// somewhere else for testing (any URL that serves the same JSON, file:// too).
let releasesFeed = "https://api.github.com/repos/andriitrebukhin/AskAI/releases/latest"

struct Release {
    let version: String
    let appZip: URL
    let addonZip: URL?
}

/// "v1.10.2" -> [1, 10, 2]
func versionNumbers(_ text: String) -> [Int] {
    text.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".")
        .map { Int($0.prefix { $0.isNumber }) ?? 0 }
}

func isVersion(_ a: String, newerThan b: String) -> Bool {
    let x = versionNumbers(a), y = versionNumbers(b)
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}

/// Finds new releases on GitHub and installs them when the player says so. An
/// update is only installed if it is signed with the same certificate as this
/// app, which also keeps the Accessibility permission valid.
final class Updater {
    private(set) var available: Release?
    private(set) var installing = false
    private var lastCheck = Date.distantPast
    private var mentioned: String?          // version already announced in game

    var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    private var feed: URL {
        UserDefaults.standard.string(forKey: "updateFeedURL").flatMap(URL.init(string:)) ?? URL(string: releasesFeed)!
    }

    /// Checks at most every six hours.
    func checkIfDue() {
        guard Date().timeIntervalSince(lastCheck) > 6 * 3600 else { return }
        check { _ in }
    }

    /// Calls back on the main thread with nil, or a message saying why the check failed.
    func check(completion: @escaping (String?) -> Void) {
        lastCheck = Date()
        var request = URLRequest(url: feed)
        request.timeoutInterval = 30
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AskAI-Companion", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, error in
            var problem: String?
            var found: Release?
            if error != nil {
                problem = "Could not reach GitHub."
            } else if let json = data.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
                      let tag = json["tag_name"] as? String {
                let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                let assets = (json["assets"] as? [[String: Any]]) ?? []
                func asset(_ name: String) -> URL? {
                    (assets.first { $0["name"] as? String == name }?["browser_download_url"] as? String).flatMap(URL.init(string:))
                }
                if let app = asset("AskAI-Companion-macOS-\(version).zip") {
                    found = Release(version: version, appZip: app, addonZip: asset("AskAI-\(version).zip"))
                } else {
                    problem = "The latest release has no app download."
                }
            } else {
                problem = "GitHub sent an unreadable answer."
            }
            DispatchQueue.main.async {
                if let found, isVersion(found.version, newerThan: self.currentVersion) {
                    self.available = found
                } else if problem == nil {
                    self.available = nil
                }
                completion(problem)
            }
        }.resume()
    }

    /// A line for the game the first time an update is found, otherwise nil.
    func announcement() -> String? {
        guard let available, mentioned != available.version else { return nil }
        mentioned = available.version
        return "(Ask AI \(available.version) is available: click the Ask AI icon in the menu bar > Install Update.)"
    }

    /// The addon folder this app updates, if it is a plain install (not a git checkout).
    static func addonFolder() -> URL? {
        let game = URL(fileURLWithPath: Settings.screenshotsDir).deletingLastPathComponent()
        let folder = game.appendingPathComponent("Interface/AddOns/AskAI")
        let files = FileManager.default
        guard files.fileExists(atPath: folder.appendingPathComponent("AskAI.toc").path),
              !files.fileExists(atPath: folder.appendingPathComponent(".git").path) else { return nil }
        return folder
    }

    /// Downloads, checks and installs `release`, then restarts the app. Calls back
    /// on the main thread only if something went wrong.
    func install(_ release: Release, appBundle: URL = Bundle.main.bundleURL, relaunch: Bool = true,
                 failed: @escaping (String) -> Void) {
        guard !installing else { return }
        installing = true
        DispatchQueue.global().async {
            let problem = Updater.installNow(release, appBundle: appBundle)
            DispatchQueue.main.async {
                self.installing = false
                if let problem { failed(problem); return }
                if relaunch { Updater.relaunch(appBundle) }
            }
        }
    }

    static func installNow(_ release: Release, appBundle: URL) -> String? {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("askai-update-\(UUID().uuidString)")
        defer { try? files.removeItem(at: work) }
        do { try files.createDirectory(at: work, withIntermediateDirectories: true) } catch { return "Could not make a work folder." }

        // 1. Download and unpack everything before changing anything.
        guard let newApp = fetch(release.appZip, into: work.appendingPathComponent("app"))?
                .appendingPathComponent("Ask AI.app"),
              files.fileExists(atPath: newApp.path) else { return "Could not download the new app." }
        var newAddon: URL?
        let addonFolder = addonFolder()
        if let zip = release.addonZip, addonFolder != nil {
            guard let addon = fetch(zip, into: work.appendingPathComponent("addon"))?.appendingPathComponent("AskAI"),
                  files.fileExists(atPath: addon.appendingPathComponent("AskAI.toc").path) else {
                return "Could not download the new addon."
            }
            newAddon = addon
        }

        // 2. The new app must be signed like this one, and be the version announced.
        if let problem = checkSignature(of: newApp, matches: appBundle) { return problem }
        let newInfo = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        guard newInfo?["CFBundleIdentifier"] as? String == "com.askai.companion",
              newInfo?["CFBundleShortVersionString"] as? String == release.version else {
            return "The download is not Ask AI \(release.version)."
        }

        // 3. Swap them in.
        do { _ = try files.replaceItemAt(appBundle, withItemAt: newApp) } catch {
            return "Could not replace the app: \(error.localizedDescription)"
        }
        if let newAddon, let addonFolder {
            do { _ = try files.replaceItemAt(addonFolder, withItemAt: newAddon) } catch {
                return "The app was updated, but not the addon: \(error.localizedDescription)"
            }
        }
        return nil
    }

    /// Downloads a zip and unpacks it into `folder`.
    private static func fetch(_ url: URL, into folder: URL) -> URL? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("AskAI-Companion", forHTTPHeaderField: "User-Agent")
        var data: Data?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { body, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200   // file:// has no status
            data = status == 200 ? body : nil
            done.signal()
        }.resume()
        done.wait()
        guard let data, !data.isEmpty else { return nil }
        let zip = folder.appendingPathExtension("zip")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: zip)
        } catch { return nil }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        guard (try? ditto.run()) != nil else { return nil }
        ditto.waitUntilExit()
        return ditto.terminationStatus == 0 ? folder : nil
    }

    /// nil if `candidate` is validly signed and meets the designated requirement of `current`.
    static func checkSignature(of candidate: URL, matches current: URL) -> String? {
        var currentCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(current as CFURL, [], &currentCode) == errSecSuccess, let currentCode,
              SecCodeCopyDesignatedRequirement(currentCode, [], &requirement) == errSecSuccess, let requirement else {
            return "Could not read this app's signature."
        }
        var text: CFString?
        SecRequirementCopyString(requirement, [], &text)
        if !((text as String?) ?? "").contains("certificate") {
            return "This copy of Ask AI cannot update itself. Download the new version from the website."
        }
        var newCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidate as CFURL, [], &newCode) == errSecSuccess, let newCode else {
            return "Could not read the download's signature."
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(newCode, flags, requirement) == errSecSuccess else {
            return "The download is not signed by Ask AI, so it was not installed."
        }
        return nil
    }

    /// Starts the app again once this process has quit.
    static func relaunch(_ app: URL) {
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\""
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, app.path]
        try? shell.run()
        NSApp.terminate(nil)
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let connectionLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Allow Key Presses (Accessibility)...", action: #selector(openAccessibility), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let updateItem = NSMenuItem(title: "", action: #selector(installUpdate), keyEquivalent: "")
    private let checkItem = NSMenuItem(title: "Check for Updates...", action: #selector(checkForUpdates), keyEquivalent: "")
    private let updater = Updater()

    private let settings = SettingsWindowController()
    private let watcher = ScreenshotWatcher()
    private let delivery = Delivery()
    private let brain = Brain()
    private var thinking = 0
    private var wowRunning = false
    private var lastRunningCheck = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if others.contains(where: { $0 != me }) {
            NSApp.terminate(nil)
            return
        }

        buildMainMenu()
        NSLog("Ask AI %@ started; Accessibility permission: %@", updater.currentVersion, Keyboard.trusted ? "yes" : "no")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: "Ask AI") {
            image.isTemplate = true
            statusItem.button?.image = image
        } else {
            statusItem.button?.title = "AI"
        }

        let menu = NSMenu()
        menu.delegate = self
        permissionItem.target = self
        loginItem.target = self
        updateItem.target = self
        checkItem.target = self
        let settingsItem = NSMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(statusLine)
        menu.addItem(connectionLine)
        menu.addItem(permissionItem)
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(settingsItem)
        menu.addItem(loginItem)
        menu.addItem(checkItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Ask AI", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        if !Keyboard.trusted {
            // Shows the system prompt that leads to the Accessibility settings.
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
        }
        if Backend.current() == nil { settings.show() }

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Text fields only get Cmd+C/V/X/A when an Edit menu exists.
    private func buildMainMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private func tick() {
        if !updater.installing { updater.checkIfDue() }
        let now = Date()
        if now.timeIntervalSince(lastRunningCheck) > 2 {
            lastRunningCheck = now
            wowRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: wowBundleID).isEmpty
        }
        guard wowRunning else { return }

        for message in watcher.poll() {
            switch message.kind {
            case kindQuestion:
                thinking += 1
                brain.answer(payload: message.payload) { [weak self] result in
                    guard let self else { return }
                    self.thinking -= 1
                    switch result {
                    case .success(let answer):
                        let note = self.updater.announcement().map { "\n\n" + $0 } ?? ""
                        self.delivery.push(encodeReply(id: message.id, status: "ok", body: answer + note))
                    case .failure(let error): self.delivery.push(encodeReply(id: message.id, status: "error", body: error.message))
                    }
                }
            case kindReady:
                delivery.onReady()
            case kindPing:
                let via = Backend.current().map { "\($0.aiName) is connected through the \($0.name)." }
                    ?? "\(Backend.chosenAIName) is not set up yet - open Settings from the menu-bar icon."
                var body = "The bridge works (app \(updater.currentVersion)). " + via
                if let note = updater.announcement() { body += "\n" + note }
                delivery.push(encodeReply(id: message.id, status: "ok", body: body))
            default:
                break
            }
        }
        delivery.step()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if !Keyboard.trusted {
            statusLine.title = "Needs permission to press keys"
        } else if thinking > 0 {
            statusLine.title = "\(Backend.chosenAIName) is thinking..."
        } else if delivery.busy {
            statusLine.title = "Answer waiting for the game"
        } else if !wowRunning {
            statusLine.title = "Waiting for World of Warcraft"
        } else {
            statusLine.title = "Ready"
        }
        connectionLine.title = Backend.current().map { "\($0.aiName): \($0.name)" } ?? "\(Backend.chosenAIName): not set up"
        permissionItem.isHidden = Keyboard.trusted
        updateItem.isHidden = updater.available == nil
        updateItem.title = updater.installing ? "Installing update..."
            : "Install Update \(updater.available?.version ?? "")..."
        updateItem.isEnabled = !updater.installing
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func openSettings() {
        settings.show()
    }

    private func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func checkForUpdates() {
        updater.check { [weak self] problem in
            guard let self else { return }
            if let problem {
                self.tell("Could not check for updates", problem)
            } else if let release = self.updater.available {
                self.confirmInstall(release)
            } else {
                self.tell("Ask AI is up to date", "You have the latest version, \(self.updater.currentVersion).")
            }
        }
    }

    @objc private func installUpdate() {
        if let release = updater.available { confirmInstall(release) }
    }

    private func confirmInstall(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = "Install Ask AI \(release.version)?"
        var text = "You have \(updater.currentVersion). Ask AI restarts after the update."
        text += Updater.addonFolder() == nil
            ? " Update the addon yourself from the website."
            : " The addon is updated too: type /reload in the game afterwards."
        alert.informativeText = text
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "What's New")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            updater.install(release) { [weak self] problem in self?.tell("Update failed", problem) }
        case .alertSecondButtonReturn:
            if let url = URL(string: "https://github.com/andriitrebukhin/AskAI/releases/tag/v\(release.version)") {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }

    @objc private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Start at Login"
            alert.informativeText = error.localizedDescription + "\n\nYou can also add Ask AI under System Settings > General > Login Items."
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}

// MARK: - Entry point

if let flag = CommandLine.arguments.firstIndex(of: "--decode"), CommandLine.arguments.count > flag + 1 {
    // Developer check: print what a screenshot decodes to.
    guard let image = GrayImage(url: URL(fileURLWithPath: CommandLine.arguments[flag + 1])) else {
        print("unreadable image")
        exit(2)
    }
    switch decodeGrid(image) {
    case .frame(let kind, let id, let payload):
        print("frame kind=\(kind) id=\(id) bytes=\(payload.count) adler=\(adler32(payload))")
        exit(0)
    case .corrupt:
        print("corrupt")
    case .notOurs:
        print("not an Ask AI screenshot")
    }
    exit(1)
}

#if ASKAI_TEST
runTests()   // developer build with a test harness: swiftc -D ASKAI_TEST main.swift <tests>.swift
#else
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
