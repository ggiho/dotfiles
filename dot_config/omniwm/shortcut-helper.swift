import AppKit
import Carbon
import Darwin
import Foundation

// Carbon hotkeys need no new Accessibility permission. Only window shortcuts depend on OmniWM.
// Horizontal keys retain one repeat owner across tmux/app boundaries; J/K pass through.
let omniBundleID = "com.barut.OmniWM"
let weztermBundleID = "com.github.wez.wezterm"
let rexBundleID = "com.superlogical.rex"
let signature: OSType = 0x4f574d48
let inputHotKeyID: UInt32 = 0 // Window shortcuts start at 1.
let cli = "/opt/homebrew/bin/omniwmctl"

enum Shortcut: UInt32, CaseIterable {
    case left = 1, down, up, right, narrower, taller, shorter, wider
    case moveLeft, moveRight
    case joinLeft, joinRight

    var keyCode: UInt32 {
        switch self {
        case .left, .narrower, .moveLeft, .joinLeft: return UInt32(kVK_ANSI_H)
        case .down, .taller: return UInt32(kVK_ANSI_J)
        case .up, .shorter: return UInt32(kVK_ANSI_K)
        case .right, .wider, .moveRight, .joinRight: return UInt32(kVK_ANSI_L)
        }
    }

    var isFocus: Bool { rawValue <= Shortcut.right.rawValue }
    var isHorizontalFocus: Bool { self == .left || self == .right }
    var isWindowMove: Bool { self == .moveLeft || self == .moveRight }
    var isJoin: Bool { self == .joinLeft || self == .joinRight }
    var repeats: Bool { !isJoin }
    var isResize: Bool { !isFocus && !isWindowMove && !isJoin }
    var modifiers: UInt32 {
        if isJoin { return UInt32(optionKey | cmdKey | shiftKey) }
        return UInt32(optionKey) | (isWindowMove ? UInt32(cmdKey) : isResize ? UInt32(shiftKey) : 0)
    }

    func shouldRegister(running: Bool, frontmostBundleID: String?) -> Bool {
        guard running else { return false }
        if isFocus && frontmostBundleID == rexBundleID { return false }
        return !(isFocus && frontmostBundleID == weztermBundleID && !isHorizontalFocus)
    }

    func arguments(layout: String) -> [String]? {
        switch self {
        case .left: return ["command", "focus", "left"]
        case .down: return ["command", "focus", "down"]
        case .up: return ["command", "focus", "up"]
        case .right: return ["command", "focus", "right"]
        case .moveLeft: return ["command", "move", "left"]
        case .moveRight: return ["command", "move", "right"]
        case .joinLeft, .joinRight: return nil
        default: break
        }
        let grow = self == .wider || self == .taller
        let horizontal = self == .narrower || self == .wider
        switch layout {
        case "niri":
            return ["command", horizontal ? "set-container-primary-span" : "set-window-secondary-span",
                    grow ? "+10%" : "-10%"]
        case "dwindle":
            return ["command", "resize", horizontal ? "horizontal" : "vertical", grow ? "grow" : "shrink"]
        default: return nil
        }
    }
}

struct HoldSequence {
    private(set) var shortcut: Shortcut?
    private var nextRepeat = 0.0

    mutating func press(_ shortcut: Shortcut, at time: Double) -> Shortcut? {
        guard self.shortcut != shortcut else { return nil }
        self.shortcut = shortcut
        nextRepeat = time + 0.25
        return shortcut
    }

    mutating func release(_ shortcut: Shortcut) {
        if self.shortcut == shortcut { self.shortcut = nil }
    }

    mutating func cancel() {
        shortcut = nil
    }

    mutating func repeatIfDue(at time: Double, modifiersMatch: Bool) -> Shortcut? {
        guard modifiersMatch else { cancel(); return nil }
        guard let shortcut, time >= nextRepeat else { return nil }
        // Keep the original cadence; a late callback must not delay every later repeat.
        // Skip missed intervals instead of replaying a burst of stale commands.
        nextRepeat += (floor((time - nextRepeat) / 0.08) + 1) * 0.08
        return shortcut
    }
}

func runCLI(_ arguments: [String], executable: String = cli) -> Data? {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.standardError
    do {
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    } catch {
        fputs("OmniWM shortcut command failed: \(error)\n", stderr)
        return nil
    }
}

func focusedWeztermPane(in data: Data, pid: pid_t) -> Int? {
    guard let clients = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          let client = clients.first(where: { ($0["pid"] as? Int) == Int(pid) }),
          let pane = client["focused_pane_id"] as? Int, pane >= 0 else { return nil }
    return pane
}

func terminalNavigationArguments(_ shortcut: Shortcut, pane: Int) -> [String]? {
    guard shortcut.isHorizontalFocus else { return nil }
    return ["cli", "--no-auto-start", "send-text", "--no-paste", "--pane-id", String(pane),
            "--", "\u{1b}" + (shortcut == .left ? "h" : "l")]
}

struct WindowJoinPlan: Equatable {
    let workspace: String
    let direction: String
    let needsExtraction: Bool
    let rollbackUpMoves: Int
}

func windowJoinPlan(_ shortcut: Shortcut, windows: [[String: Any]]) -> WindowJoinPlan? {
    guard shortcut.isJoin,
          let source = windows.first(where: { $0["isFocused"] as? Bool == true }),
          source["mode"] as? String == "tiling",
          let sourceID = source["id"] as? String,
          let sourceColumn = source["columnIndex"] as? Int,
          let workspace = (source["workspace"] as? [String: Any])?["id"] as? String else { return nil }
    let candidates = windows.filter {
        ($0["workspace"] as? [String: Any])?["id"] as? String == workspace
            && $0["mode"] as? String == "tiling" && $0["columnIndex"] as? Int != nil
    }
    let columns = Set(candidates.compactMap { $0["columnIndex"] as? Int })
    let neighbour = shortcut == .joinLeft
        ? columns.filter { $0 < sourceColumn }.max()
        : columns.filter { $0 > sourceColumn }.min()
    guard neighbour != nil else { return nil }
    let members = candidates.filter { $0["columnIndex"] as? Int == sourceColumn }.sorted {
        let firstY = ($0["frame"] as? [String: Any])?["y"] as? Double ?? 0
        let secondY = ($1["frame"] as? [String: Any])?["y"] as? Double ?? 0
        return firstY == secondY ? ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") : firstY < secondY
    }
    guard let index = members.firstIndex(where: { $0["id"] as? String == sourceID }) else { return nil }
    return WindowJoinPlan(workspace: workspace,
                          direction: shortcut == .joinLeft ? "left" : "right",
                          needsExtraction: members.count > 1, rollbackUpMoves: members.count - 1 - index)
}

func nativeCommandExecuted(_ arguments: [String]) -> Bool {
    guard let data = runCLI(["command"] + arguments) else { return false }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "executed"
}

func joinWindow(_ shortcut: Shortcut) {
    guard let data = runCLI(["query", "windows", "--fields", "id,workspace,column-index,frame,mode,is-focused", "--format", "json"]),
          let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = response["result"] as? [String: Any],
          let payload = result["payload"] as? [String: Any],
          let windows = payload["windows"] as? [[String: Any]],
          let plan = windowJoinPlan(shortcut, windows: windows),
          let workspaceData = runCLI(["query", "workspaces", "--workspace", plan.workspace, "--fields", "layout", "--format", "json"]),
          let workspaceResponse = try? JSONSerialization.jsonObject(with: workspaceData) as? [String: Any],
          let workspaceResult = workspaceResponse["result"] as? [String: Any],
          let workspacePayload = workspaceResult["payload"] as? [String: Any],
          let workspaces = workspacePayload["workspaces"] as? [[String: Any]],
          workspaces.first?["layout"] as? String == "niri" else { return }
    // Native consumption preserves the destination's width, members and display mode.
    // Extract only the selected source first when it currently shares a column.
    if plan.needsExtraction, !nativeCommandExecuted(["move", plan.direction]) { return }
    if nativeCommandExecuted(["consume-or-expel-window-" + plan.direction]) { return }
    if plan.needsExtraction {
        let opposite = plan.direction == "left" ? "right" : "left"
        if nativeCommandExecuted(["consume-or-expel-window-" + opposite]) {
            for _ in 0..<plan.rollbackUpMoves { _ = nativeCommandExecuted(["move", "up"]) }
        } else {
            fputs("OmniWM window join was refused and the source could not be restored\n", stderr)
        }
    }
}

func queryRows(_ kind: String, _ selectors: [String], fields: String) -> [[String: Any]]? {
    guard let data = runCLI(["query", kind] + selectors + ["--fields", fields, "--json"]),
          let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = response["result"] as? [String: Any],
          let payload = result["payload"] as? [String: Any] else { return nil }
    return payload[kind] as? [[String: Any]]
}

// The Canary's shrinkToFit setting resizes the neighbour in the same layout pass.
func dividerArguments(_ shortcut: Shortcut, indices: [Int], windows: [[String: Any]]) -> [String]? {
    guard indices.count == 2, shortcut == .narrower || shortcut == .wider,
          let selected = windows.first(where: { $0["isFocused"] as? Bool == true }),
          selected["mode"] as? String == "tiling", selected["isFullscreen"] as? Bool == false,
          let index = selected["columnIndex"] as? Int, indices.contains(index),
          let id = selected["id"] as? String,
          let selectedFrame = selected["frame"] as? [String: Any],
          let selectedX = selectedFrame["x"] as? Double,
          let other = windows.first(where: { row in
              row["mode"] as? String == "tiling" && row["isFullscreen"] as? Bool == false
                  && row["columnIndex"] as? Int == (index == indices[0] ? indices[1] : indices[0])
          }), let otherFrame = other["frame"] as? [String: Any],
          let otherX = otherFrame["x"] as? Double,
          let selectedWidth = selectedFrame["width"] as? Double,
          let otherWidth = otherFrame["width"] as? Double,
          selectedX + selectedWidth <= otherX + 1 || otherX + otherWidth <= selectedX + 1
    else { return nil }
    let grow = (selectedX > otherX) == (shortcut == .narrower)
    return ["window", "set-container-primary-span", id, grow ? "+10%" : "-10%"]
}

func execute(_ shortcut: Shortcut, terminalPID: pid_t? = nil) {
    if shortcut.isJoin { joinWindow(shortcut); return }
    if shortcut.isHorizontalFocus, let terminalPID {
        let wezterm = "/opt/homebrew/bin/wezterm"
        guard let clients = runCLI(["cli", "--no-auto-start", "list-clients", "--format", "json"], executable: wezterm),
              let pane = focusedWeztermPane(in: clients, pid: terminalPID),
              let arguments = terminalNavigationArguments(shortcut, pane: pane) else { return }
        _ = runCLI(arguments, executable: wezterm)
        return
    }
    if shortcut.isFocus || shortcut.isWindowMove {
        guard let args = shortcut.arguments(layout: "") else { return }
        _ = runCLI(args)
        return
    }
    guard let workspace = queryRows("workspaces", ["--current"], fields: "id,layout,columns")?.first,
          let layout = workspace["layout"] as? String else { return }
    if layout == "niri", shortcut == .narrower || shortcut == .wider,
       let columns = workspace["columns"] as? [[String: Any]], let id = workspace["id"] as? String {
        let indices = columns.filter { $0["viewport"] as? String == "intersecting" }
            .compactMap { $0["index"] as? Int }
        if indices.count == 2 {
            guard let windows = queryRows("windows", ["--workspace", id, "--visible"],
                                          fields: "id,column-index,is-focused,is-fullscreen,mode,frame") else { return }
            if let args = dividerArguments(shortcut, indices: indices, windows: windows) {
                _ = runCLI(args)
                return
            }
        }
    }
    guard let args = shortcut.arguments(layout: layout) else { return }
    _ = runCLI(args)
}

enum InputLanguage: String {
    case english, korean

    var rgb: [String: Double] {
        switch self {
        case .english: return ["red": 137 / 255.0, "green": 180 / 255.0, "blue": 250 / 255.0]
        case .korean: return ["red": 245 / 255.0, "green": 169 / 255.0, "blue": 127 / 255.0]
        }
    }

    static func detect(id: String, languages: [String]) -> InputLanguage? {
        let id = id.lowercased()
        if id.hasSuffix(".roman") { return .english }
        let language = languages.first?.lowercased().split(separator: "-").first
        if language == "ko" { return .korean }
        if language == "en" { return .english }
        if id.contains("korean") { return .korean }
        if ["com.apple.keylayout.abc", "com.apple.keylayout.us"].contains(id) { return .english }
        return nil
    }
}

// Let the keyboard owner commit both ABC and Korean before the next keystroke.
// A nonactivating Rex panel can own the keyboard while another app is frontmost.
// Adapted from https://github.com/laishulu/macism/blob/v4.0.0/TSMUtils.swift
private enum FocusedInput {
    private typealias Focus = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<DarwinBoolean>) -> OSStatus
    private typealias PID = @convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>) -> OSStatus
    private typealias Port = @convention(c) (CFAllocator?, CFString, pid_t) -> Unmanaged<CFMessagePort>?
    private typealias Flatten = @convention(c) (TISInputSource, UnsafeMutablePointer<Unmanaged<AnyObject>?>) -> DarwinBoolean

    // These APIs are private. A missing symbol leaves the public TIS path available.
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: type)
    }
    private static let focus = symbol("CPSGetKeyFocusProcess", Focus.self)
    private static let getPID = symbol("GetProcessPID", PID.self)
    private static let port = symbol("CFMessagePortCreatePerProcessRemote", Port.self)
    private static let flatten = symbol("_CreateFlattenedInputSource", Flatten.self)

    private static func keyboardOwner() -> pid_t? {
        var serial = ProcessSerialNumber()
        var flag: DarwinBoolean = false
        var pid: pid_t = 0
        guard focus?(&serial, &flag) == noErr, getPID?(&serial, &pid) == noErr,
              pid > 0, pid != getpid() else { return nil }
        return pid
    }

    static func needsFallback(status: Int32, reply: Data?) -> Bool {
        // A receive timeout means the request was delivered. Sending it again
        // can interrupt composition while a newly opened app loads its IME.
        if status == kCFMessagePortReceiveTimeout { return false }
        guard status == kCFMessagePortSuccess else { return true }
        guard let reply, !reply.isEmpty else { return false }
        guard let result = try? PropertyListSerialization.propertyList(from: reply, format: nil)
                as? [String: Any] else { return true }
        guard let code = result["tsmInputModeReplyToServerErrorKey"] else { return false }
        return code as? Int != 0
    }

    static func select(_ source: TISInputSource) -> Bool {
        var flattened: Unmanaged<AnyObject>?
        guard let pid = keyboardOwner(), let flatten, let port,
              flatten(source, &flattened).boolValue, let value = flattened?.takeRetainedValue(),
              let destination = port(nil, "com.apple.tsm.portname" as CFString, pid)?.takeRetainedValue(),
              let payload = try? PropertyListSerialization.data(
                fromPropertyList: ["tsmInputSourceSelectedInpSrcKey": value], format: .xml, options: 0)
        else { return false }

        // Bound both waits and keep this synchronous request out of the normal hotkey run loop.
        var response: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(destination, 7, payload as CFData, 0.05, 0.3,
                                             "OmniWMInputReply" as CFString, &response)
        let reply = response?.takeRetainedValue() as Data?
        if !needsFallback(status: status, reply: reply) { return true }
        // Don't apply the previous app's selection to a newly focused app.
        return keyboardOwner() != pid
    }
}

struct KeyboardInputSource {
    static let abc = "com.apple.keylayout.ABC"
    static let korean = "com.apple.inputmethod.Korean.2SetKorean"

    let id: String
    let languages: [String]

    var language: InputLanguage? { InputLanguage.detect(id: id, languages: languages) }

    private static func describe(_ source: TISInputSource) -> KeyboardInputSource? {
        guard let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        let id = Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
        let languages = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages).flatMap {
            Unmanaged<CFArray>.fromOpaque($0).takeUnretainedValue() as? [String]
        } ?? []
        return KeyboardInputSource(id: id, languages: languages)
    }

    static func current() -> KeyboardInputSource? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return describe(source)
    }

    static func select(_ id: String) {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let source = sources.first else {
            fputs("Input source unavailable: \(id)\n", stderr)
            return
        }
        if FocusedInput.select(source) { return }
        let status = TISSelectInputSource(source)
        if status != noErr { fputs("Could not select \(id): \(status)\n", stderr) }
    }

    var toggleTarget: String { id == Self.abc ? Self.korean : Self.abc }
}

enum BorderColorUpdateError: Error {
    case missingColorSection, missingComponent(String), concurrentChange
}

func updatingBorderColors(in document: String, language: InputLanguage) throws -> String {
    let borders = try NSRegularExpression(pattern: #"(?ms)^([ \t]*)borders\s*=\s*\{.*?^\1\},"#)
    guard let group = borders.firstMatch(in: document, range: NSRange(document.startIndex..., in: document))
    else { throw BorderColorUpdateError.missingColorSection }
    let sections = try NSRegularExpression(pattern: #"(?m)^[ \t]*(color|darkColor)[ \t]*=[ \t]*\{[^{}]*\}"#)
    let matches = sections.matches(in: document, range: group.range)
    guard matches.contains(where: { Range($0.range(at: 1), in: document).map { document[$0] == "color" } == true })
    else { throw BorderColorUpdateError.missingColorSection }
    var result = document
    for match in matches.reversed() {
        guard let range = Range(match.range, in: result) else { continue }
        var block = String(result[range])
        for (component, target) in language.rgb {
            let regex = try NSRegularExpression(pattern: #"(?m)^[ \t]*"# + component + #"[ \t]*=[ \t]*([0-9.eE+-]+)(?=[ \t]*[,}])"#)
            guard let found = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)),
                  let valueRange = Range(found.range(at: 1), in: block),
                  let current = Double(block[valueRange].trimmingCharacters(in: .whitespaces)), current.isFinite,
                  let numericRange = block.range(of: block[valueRange].trimmingCharacters(in: .whitespaces), range: valueRange)
            else { throw BorderColorUpdateError.missingComponent(component) }
            if abs(current - target) > 0.00000001 {
                block.replaceSubrange(numericRange, with: String(target))
            }
        }
        result.replaceSubrange(range, with: block)
    }
    return result
}

// Rex's Quick Terminal is a nonactivating panel. Its global Option-E binding
// must stay in Rex, since showing the panel need not change the active app.
final class QuickTerminalInput {
    private var timer: DispatchSourceTimer?
    private var pid: pid_t?
    private var visible = false

    static func isPanel(_ window: [String: Any], pid: pid_t) -> Bool {
        guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
              window[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue,
              let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
        // Exclude Rex's small floating controls.
        return (bounds["Width"] ?? 0) >= 240 && (bounds["Height"] ?? 0) >= 120
    }

    private func isVisible() -> Bool? {
        guard let pid, let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }
        return windows.contains { Self.isPanel($0, pid: pid) }
    }

    func update(source: KeyboardInputSource) {
        let rex = NSRunningApplication.runningApplications(withBundleIdentifier: rexBundleID).first
        let target = source.id == KeyboardInputSource.abc ? nil : rex?.processIdentifier
        guard target != pid else { return }
        timer?.cancel()
        timer = nil
        pid = target
        guard target != nil else { return }
        // Respect a manual switch to Korean inside an already open panel.
        visible = isVisible() ?? true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16),
                       leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.checkPanel() }
        self.timer = timer
        timer.resume()
    }

    private func checkPanel() {
        // Avoid enumerating windows while idle. No keyboard events are intercepted.
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged) < 0.2
            || CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
            || (visible && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < 0.2)
            else { return }
        guard let shown = isVisible(), shown != visible else { return }
        visible = shown
        if shown { KeyboardInputSource.select(KeyboardInputSource.abc) }
    }
}

// Accessed only by the serial border writer. Reuse the open file across switches,
// but recheck its identity because OmniWM and editors can replace it on save.
final class BorderSettingsFile {
    private var handle: FileHandle?

    private func matches(_ file: URL) -> Bool {
        var opened = stat()
        var current = stat()
        guard let handle, fstat(handle.fileDescriptor, &opened) == 0,
            lstat(file.path, &current) == 0
        else { return false }
        return opened.st_dev == current.st_dev && opened.st_ino == current.st_ino
            && current.st_nlink == 1 && current.st_mode & S_IFMT == S_IFREG
    }

    // Only overwrite digits. A short write must leave a valid settings document.
    static func digitRange(from old: Data, to new: Data) -> Range<Int>? {
        guard old.count == new.count,
            let first = old.indices.first(where: { old[$0] != new[$0] }),
            let last = old.indices.last(where: { old[$0] != new[$0] }),
            last - first < 512
        else { return nil }
        for i in first...last where old[i] != new[i] {
            guard (48...57).contains(old[i]), (48...57).contains(new[i]) else { return nil }
        }
        return first..<(last + 1)
    }

    private func read(_ file: URL) throws -> Data {
        guard let handle else { return try Data(contentsOf: file) }
        try handle.seek(toOffset: 0)
        return try handle.readToEnd() ?? Data()
    }

    func update(_ file: URL, language: InputLanguage) throws -> Bool {
        for _ in 0..<3 {
            if !matches(file) {
                handle = try? FileHandle(forUpdating: file)
                if !matches(file) { handle = nil }
            }
            let data = try read(file)
            let text = String(decoding: data, as: UTF8.self)
            let updated = try updatingBorderColors(in: text, language: language)
            guard updated != text else { return false }
            let next = Data(updated.utf8)
            if let handle, let range = Self.digitRange(from: data, to: next) {
                guard try read(file) == data, matches(file) else { continue }
                try handle.seek(toOffset: UInt64(range.lowerBound))
                try handle.write(contentsOf: next[range])
                if matches(file) { return true }
                continue
            }

            // Preserve atomic replacement for changes to the document's layout.
            let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
            guard try Data(contentsOf: file) == data else { continue }
            handle = nil
            try next.write(to: file, options: .atomic)
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
            }
            return true
        }
        throw BorderColorUpdateError.concurrentChange
    }
}

final class InputBorderController {
    private let settings = BorderSettingsFile()
    private let quickTerminal = QuickTerminalInput()
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?
    private let writer = DispatchQueue(label: "com.giho.omniwm-input-border", qos: .userInitiated)
    private var pendingWrite: DispatchWorkItem?

    func start() {
        for name in [kTISNotifySelectedKeyboardInputSourceChanged, kTISNotifyEnabledKeyboardInputSourcesChanged].compactMap({ $0 }) {
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name as String), object: nil, queue: .main
            ) { [weak self] _ in self?.inputChanged() })
        }
        scheduleRefresh()
    }

    func inputChanged() {
        // Read the actual selection on the next run-loop turn, even if F19's
        // notification hasn't arrived. A failed switch must not predict a color.
        DispatchQueue.main.async { [weak self] in
            if let source = KeyboardInputSource.current() { self?.updateBorder(source) }
        }
        scheduleRefresh()
    }

    func scheduleRefresh() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = work
        // TIS can still report the old input source inside its change notification.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: work)
    }

    private func refresh() {
        guard let source = KeyboardInputSource.current() else { return }
        updateBorder(source)
        quickTerminal.update(source: source)
    }

    private func updateBorder(_ source: KeyboardInputSource) {
        // Keep file I/O off the hotkey loop and serialize writes across rapid switches.
        pendingWrite?.cancel()
        guard let language = source.language else { return }
        let work = DispatchWorkItem { [weak self] in self?.writeBorder(language, sourceID: source.id) }
        pendingWrite = work
        writer.async(execute: work)
    }

    private func writeBorder(_ language: InputLanguage, sourceID: String) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: omniBundleID).isEmpty else { return }
        let configHome = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let root: URL
        if let configHome, configHome.hasPrefix("/") {
            root = URL(fileURLWithPath: configHome)
        } else {
            root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        }
        let file = root.appendingPathComponent("omniwm/settings.luau").resolvingSymlinksInPath()
        do {
            if try settings.update(file, language: language) {
                print("Input border: \(language.rawValue) \(sourceID)")
                fflush(stdout)
            }
        } catch {
            fputs("Could not update input-language border: \(error)\n", stderr)
        }
    }
}

func fullscreenDisplayIDs(in displays: [[String: Any]]) -> Set<String>? {
    guard !displays.isEmpty else { return nil }
    var result = Set<String>()
    for display in displays {
        guard let id = display["Display Identifier"] as? String, !id.isEmpty,
              let current = display["Current Space"] as? [String: Any],
              let type = current["type"] as? Int, type == 0 || type == 4 else { return nil }
        if type == 4 { result.insert(id) }
    }
    return result
}

struct FullscreenExitTracker {
    private var previous: Set<String>?

    mutating func observe(_ current: Set<String>?) -> Set<String> {
        guard let current else { return [] }
        let exited = previous?.subtracting(current) ?? []
        previous = current
        return exited
    }
}

final class FullscreenBarRefreshController {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private let library: UnsafeMutableRawPointer?
    private let connection: MainConnection?
    private let copySpaces: CopySpaces?
    private let queue = DispatchQueue(label: "com.giho.omniwm-fullscreen-bar")
    private var observer: NSObjectProtocol?
    private var tracker = FullscreenExitTracker()
    private var generation = 0
    private var pending: DispatchWorkItem?

    init() {
        library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        connection = library.flatMap { dlsym($0, "SLSMainConnectionID") }.map {
            unsafeBitCast($0, to: MainConnection.self)
        }
        copySpaces = library.flatMap { dlsym($0, "SLSCopyManagedDisplaySpaces") }.map {
            unsafeBitCast($0, to: CopySpaces.self)
        }
    }

    private func currentFullscreenDisplays() -> Set<String>? {
        guard let connection, let copySpaces,
              let displays = copySpaces(connection())?.takeRetainedValue() as? [[String: Any]] else { return nil }
        return fullscreenDisplayIDs(in: displays)
    }

    func start() {
        guard connection != nil, copySpaces != nil else {
            fputs("Fullscreen bar refresh unavailable: native Space symbols missing\n", stderr)
            return
        }
        _ = tracker.observe(currentFullscreenDisplays())
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            generation += 1
            sample(generation: generation, remaining: 24)
        }
    }

    private func sample(generation: Int, remaining: Int) {
        guard self.generation == generation else { return }
        let exited = tracker.observe(currentFullscreenDisplays())
        if !exited.isEmpty {
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let fullscreen = currentFullscreenDisplays(),
                      fullscreen.isDisjoint(with: exited),
                      !NSRunningApplication.runningApplications(withBundleIdentifier: omniBundleID).isEmpty else { return }
                queue.async {
                    guard let data = runCLI(["query", "workspace-bar", "--format", "json"]),
                          let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let result = response["result"] as? [String: Any],
                          let payload = result["payload"] as? [String: Any],
                          let monitors = payload["monitors"] as? [[String: Any]],
                          monitors.contains(where: { $0["enabled"] as? Bool == true }) else { return }
                    // Paired toggles invalidate/recreate the bar while preserving its manual
                    // visibility state. They issue no focus command and never rewrite settings.
                    guard runCLI(["command", "toggle-workspace-bar"]) != nil else { return }
                    _ = runCLI(["command", "toggle-workspace-bar"])
                    print("Fullscreen bar refresh: native fullscreen exited")
                    fflush(stdout)
                }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
        // Space notifications may precede the end of the transition. Sample only this
        // short event window; there is no idle polling timer.
        if remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.sample(generation: generation, remaining: remaining - 1)
            }
        }
    }
}

final class ShortcutHelper {
    private var inputHotKey: EventHotKeyRef?
    private var inputKeyDown = false
    private var registrations: [Shortcut: EventHotKeyRef] = [:]
    private let commands = DispatchQueue(label: "com.giho.omniwm-shortcuts.commands", qos: .userInteractive)
    private var observers: [NSObjectProtocol] = []
    private var reported: Set<Shortcut> = []
    private var hold = HoldSequence()
    private var repeatTimer: DispatchSourceTimer?
    private var commandsInFlight = 0
    private let inputBorder = InputBorderController()
    private let fullscreenBar = FullscreenBarRefreshController()

    func start() {
        // Kanata sends F19. Leave the system's F18 input shortcut available as a fallback.
        let status = RegisterEventHotKey(UInt32(kVK_F19), 0,
                                         EventHotKeyID(signature: signature, id: inputHotKeyID),
                                         GetApplicationEventTarget(), 0, &inputHotKey)
        if status != noErr { fputs("Could not register F19: \(status)\n", stderr) }
        print("Shortcut helper: individual-window Alt+Cmd+H/L routing active")
        fflush(stdout)
        inputBorder.start()
        fullscreenBar.start()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification,
                      NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didActivateApplicationNotification] {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
        refresh()
    }

    func refresh() {
        inputBorder.scheduleRefresh()
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: omniBundleID).isEmpty
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for shortcut in Shortcut.allCases {
            let wanted = shortcut.shouldRegister(running: running, frontmostBundleID: bundleID)
            if !wanted, let registration = registrations.removeValue(forKey: shortcut) {
                released(shortcut)
                UnregisterEventHotKey(registration)
            } else if wanted, registrations[shortcut] == nil {
                var reference: EventHotKeyRef?
                let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                                EventHotKeyID(signature: signature, id: shortcut.rawValue),
                                                GetApplicationEventTarget(), 0, &reference)
                if status == noErr, let reference {
                    registrations[shortcut] = reference
                } else {
                    fputs("Could not register OmniWM shortcut \(shortcut): \(status)\n", stderr)
                }
            }
        }
        let active = Set(registrations.keys)
        if active != reported {
            print("Registered focus=\(active.filter(\.isFocus).count) resize=\(active.filter(\.isResize).count) windowMoves=\(active.filter(\.isWindowMove).count) joins=\(active.filter(\.isJoin).count) frontmost=\(bundleID ?? "unknown")")
            fflush(stdout)
            reported = active
        }
    }

    func inputKey(pressed: Bool) {
        guard inputKeyDown != pressed else { return }
        inputKeyDown = pressed
        if pressed, let source = KeyboardInputSource.current() {
            KeyboardInputSource.select(source.toggleTarget)
            inputBorder.inputChanged()
        }
    }

    func pressed(_ shortcut: Shortcut) {
        guard registrations[shortcut] != nil,
              let initial = hold.press(shortcut, at: ProcessInfo.processInfo.systemUptime)
        else { return }
        submit(initial)
        repeatTimer?.cancel()
        repeatTimer = nil
        guard shortcut.repeats else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(80), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            self?.repeatHeldKey()
        }
        repeatTimer = timer
        timer.resume()
    }

    func released(_ shortcut: Shortcut) {
        hold.release(shortcut)
        if hold.shortcut == nil {
            repeatTimer?.cancel()
            repeatTimer = nil
        }
    }

    private func repeatHeldKey() {
        guard let shortcut = hold.shortcut else { return }
        let mask = UInt32(optionKey | shiftKey | controlKey | cmdKey)
        let expected = shortcut.modifiers
        let matches = (GetCurrentKeyModifiers() & mask) == expected
        if let next = hold.repeatIfDue(at: ProcessInfo.processInfo.systemUptime, modifiersMatch: matches) {
            submit(next, isRepeat: true)
        }
        if hold.shortcut == nil {
            repeatTimer?.cancel()
            repeatTimer = nil
        }
    }

    private func submit(_ shortcut: Shortcut, isRepeat: Bool = false) {
        // Preserve discrete presses; hold-repeat ticks never queue behind a running command.
        guard !isRepeat || commandsInFlight == 0 else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let terminalPID = frontmost?.bundleIdentifier == weztermBundleID ? frontmost?.processIdentifier : nil
        commandsInFlight += 1
        commands.async {
            execute(shortcut, terminalPID: terminalPID)
            DispatchQueue.main.async { self.commandsInFlight -= 1 }
        }
    }
}

if CommandLine.arguments.contains("--self-test") {
    assert(Shortcut(rawValue: inputHotKeyID) == nil)
    func inputReply(_ status: Int) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: ["tsmInputModeReplyToServerErrorKey": status],
                                            format: .binary, options: 0)
    }
    assert(!FocusedInput.needsFallback(status: kCFMessagePortSuccess, reply: nil))
    assert(!FocusedInput.needsFallback(status: kCFMessagePortSuccess, reply: inputReply(0)))
    assert(FocusedInput.needsFallback(status: kCFMessagePortSuccess, reply: inputReply(-1)))
    assert(FocusedInput.needsFallback(status: kCFMessagePortSuccess, reply: Data([0xff])))
    assert(FocusedInput.needsFallback(status: kCFMessagePortSendTimeout, reply: nil))
    assert(!FocusedInput.needsFallback(status: kCFMessagePortReceiveTimeout, reply: nil))
    assert(KeyboardInputSource(id: KeyboardInputSource.abc, languages: ["en"]).toggleTarget == KeyboardInputSource.korean)
    assert(KeyboardInputSource(id: KeyboardInputSource.korean, languages: ["ko"]).toggleTarget == KeyboardInputSource.abc)
    let panel: [String: Any] = [kCGWindowOwnerPID as String: pid_t(42), kCGWindowLayer as String: 3,
                                kCGWindowBounds as String: ["Width": 1056.0, "Height": 636.0]]
    assert(QuickTerminalInput.isPanel(panel, pid: 42))
    assert(!QuickTerminalInput.isPanel(panel, pid: 43))
    var other = panel
    other[kCGWindowLayer as String] = 0
    assert(!QuickTerminalInput.isPanel(other, pid: 42))
    other = panel
    other[kCGWindowBounds as String] = ["Width": 84.0, "Height": 77.0]
    assert(!QuickTerminalInput.isPanel(other, pid: 42))
    let regularDisplay: [String: Any] = ["Display Identifier": "display-a", "Current Space": ["type": 0]]
    let fullscreenDisplay: [String: Any] = ["Display Identifier": "display-a", "Current Space": ["type": 4]]
    assert(fullscreenDisplayIDs(in: [regularDisplay]) == [])
    assert(fullscreenDisplayIDs(in: [fullscreenDisplay]) == ["display-a"])
    assert(fullscreenDisplayIDs(in: []) == nil)
    assert(fullscreenDisplayIDs(in: [["Display Identifier": "display-a"]]) == nil)
    var exits = FullscreenExitTracker()
    assert(exits.observe(["display-a"]).isEmpty) // Startup in fullscreen must not redraw.
    assert(exits.observe(nil).isEmpty) // An incomplete transition is not an exit.
    assert(exits.observe(["display-a"]).isEmpty)
    assert(exits.observe([]) == ["display-a"])
    assert(exits.observe([]).isEmpty) // Exactly once per exit.
    assert(exits.observe(["display-a", "display-b"]).isEmpty)
    assert(exits.observe(["display-b"]) == ["display-a"])
    assert(exits.observe([]) == ["display-b"])
    for rightFocused in [false, true] {
        let left: [String: Any] = ["id": "0", "mode": "tiling", "isFullscreen": false, "isFocused": !rightFocused,
                                   "columnIndex": 4, "frame": ["x": 0.0, "width": 500.0]]
        let right: [String: Any] = ["id": "1", "mode": "tiling", "isFullscreen": false, "isFocused": rightFocused,
                                    "columnIndex": 5, "frame": ["x": 510.0, "width": 500.0]]
        let tiles = [left, right]
        let target = rightFocused ? "1" : "0"
        assert(dividerArguments(.narrower, indices: [4, 5], windows: tiles) ==
               ["window", "set-container-primary-span", target, rightFocused ? "+10%" : "-10%"])
        assert(dividerArguments(.wider, indices: [4, 5], windows: tiles) ==
               ["window", "set-container-primary-span", target, rightFocused ? "-10%" : "+10%"])
    }
    // Validate behavior across both layouts and reject an unknown layout.
    assert(Shortcut.narrower.arguments(layout: "niri") == ["command", "set-container-primary-span", "-10%"])
    assert(Shortcut.wider.arguments(layout: "niri") == ["command", "set-container-primary-span", "+10%"])
    assert(Shortcut.narrower.arguments(layout: "dwindle") == ["command", "resize", "horizontal", "shrink"])
    assert(Shortcut.taller.arguments(layout: "niri") == ["command", "set-window-secondary-span", "+10%"])
    assert(Shortcut.shorter.arguments(layout: "dwindle") == ["command", "resize", "vertical", "shrink"])
    assert(Shortcut.wider.arguments(layout: "dwindle") == ["command", "resize", "horizontal", "grow"])
    assert(Shortcut.narrower.arguments(layout: "unknown") == nil)
    assert(Shortcut.moveLeft.arguments(layout: "niri") == ["command", "move", "left"])
    assert(Shortcut.moveRight.arguments(layout: "niri") == ["command", "move", "right"])
    assert(Shortcut.moveLeft.modifiers == UInt32(optionKey | cmdKey))
    assert(Shortcut.joinLeft.modifiers == UInt32(optionKey | cmdKey | shiftKey))
    assert(Shortcut.joinRight.shouldRegister(running: true, frontmostBundleID: weztermBundleID))
    assert(!Shortcut.joinLeft.isResize && !Shortcut.joinLeft.repeats && Shortcut.moveLeft.repeats)
    func joinRow(_ id: String, _ column: Int, _ y: Double, focused: Bool = false, workspace: String = "ws") -> [String: Any] {
        ["id": id, "columnIndex": column, "frame": ["y": y], "isFocused": focused,
         "mode": "tiling", "workspace": ["id": workspace]]
    }
    let joinRows = [joinRow("source", 2, 0, focused: true), joinRow("source-sibling", 2, 400),
                    joinRow("left-bottom", 1, 400), joinRow("left-top", 1, 0), joinRow("right", 3, 0),
                    joinRow("other-workspace", 1, 0, workspace: "other")]
    assert(windowJoinPlan(.joinLeft, windows: joinRows) == WindowJoinPlan(
        workspace: "ws", direction: "left", needsExtraction: true, rollbackUpMoves: 1))
    assert(windowJoinPlan(.joinRight, windows: joinRows)?.direction == "right")
    assert(windowJoinPlan(.joinRight, windows: joinRows)?.needsExtraction == true)
    assert(windowJoinPlan(.joinLeft, windows: [joinRow("solo", 2, 0, focused: true), joinRow("target", 1, 0)])?.needsExtraction == false)
    assert(windowJoinPlan(.joinLeft, windows: [joinRow("edge", 1, 0, focused: true)]) == nil)
    assert(windowJoinPlan(.joinRight, windows: [joinRow("edge", 1, 0, focused: true)]) == nil)
    assert(windowJoinPlan(.moveLeft, windows: joinRows) == nil)
    assert(Shortcut.left.modifiers == UInt32(optionKey))
    assert(Shortcut.narrower.modifiers == UInt32(optionKey | shiftKey))
    assert(Shortcut.wider.modifiers == UInt32(optionKey | shiftKey))
    assert(Shortcut.narrower.keyCode == UInt32(kVK_ANSI_H))
    assert(Shortcut.wider.keyCode == UInt32(kVK_ANSI_L))
    for bundleID in ["com.apple.finder", weztermBundleID] {
        assert(Shortcut.left.shouldRegister(running: true, frontmostBundleID: bundleID))
        assert(Shortcut.right.shouldRegister(running: true, frontmostBundleID: bundleID))
        assert(!Shortcut.left.shouldRegister(running: false, frontmostBundleID: bundleID))
        assert(Shortcut.down.shouldRegister(running: true, frontmostBundleID: bundleID) == (bundleID != weztermBundleID))
        assert(Shortcut.wider.shouldRegister(running: true, frontmostBundleID: bundleID))
        assert(Shortcut.moveLeft.shouldRegister(running: true, frontmostBundleID: bundleID))
        assert(!Shortcut.moveRight.shouldRegister(running: false, frontmostBundleID: bundleID))
    }
    for shortcut in Shortcut.allCases {
        assert(shortcut.shouldRegister(running: true, frontmostBundleID: rexBundleID) == !shortcut.isFocus)
    }
    let clients = Data("[{\"pid\":12,\"focused_pane_id\":7},{\"pid\":34,\"focused_pane_id\":8}]".utf8)
    assert(focusedWeztermPane(in: clients, pid: 34) == 8)
    assert(focusedWeztermPane(in: clients, pid: 56) == nil)
    assert(focusedWeztermPane(in: Data("invalid".utf8), pid: 34) == nil)
    assert(terminalNavigationArguments(.left, pane: 8)?.suffix(2) == ["--", "\u{1b}h"])
    assert(terminalNavigationArguments(.right, pane: 8)?.suffix(2) == ["--", "\u{1b}l"])
    assert(terminalNavigationArguments(.down, pane: 8) == nil)
    var sequence = HoldSequence()
    assert(sequence.press(.left, at: 0) == .left)
    assert(sequence.repeatIfDue(at: 0.1, modifiersMatch: true) == nil)
    assert(sequence.repeatIfDue(at: 0.25, modifiersMatch: true) == .left)
    assert(sequence.press(.left, at: 0.26) == nil) // Ignore native autorepeat duplicates.
    assert(sequence.repeatIfDue(at: 0.3, modifiersMatch: true) == nil)
    assert(sequence.repeatIfDue(at: 0.34, modifiersMatch: true) == .left)
    sequence.release(.left)
    assert(sequence.repeatIfDue(at: 1, modifiersMatch: true) == nil)
    assert(sequence.press(.right, at: 2) == .right)
    sequence.release(.left) // Releasing the old direction must not stop the new one.
    assert(sequence.repeatIfDue(at: 2.25, modifiersMatch: true) == .right)
    assert(sequence.repeatIfDue(at: 2.4, modifiersMatch: false) == nil)
    assert(sequence.repeatIfDue(at: 3, modifiersMatch: true) == nil)
    assert(sequence.press(.taller, at: 4) == .taller)
    assert(sequence.repeatIfDue(at: 4.25, modifiersMatch: true) == .taller)
    sequence.cancel()
    assert(sequence.repeatIfDue(at: 5, modifiersMatch: true) == nil)
    assert(sequence.press(.moveLeft, at: 6) == .moveLeft)
    assert(sequence.repeatIfDue(at: 6.1, modifiersMatch: true) == nil)
    assert(sequence.repeatIfDue(at: 6.25, modifiersMatch: true) == .moveLeft)
    assert(sequence.repeatIfDue(at: 6.34, modifiersMatch: true) == .moveLeft)
    sequence.release(.moveLeft)
    assert(sequence.repeatIfDue(at: 7, modifiersMatch: true) == nil)
    assert(sequence.press(.moveRight, at: 8) == .moveRight)
    assert(sequence.repeatIfDue(at: 8.25, modifiersMatch: false) == nil)
    // Late callbacks retain the original timeline, including after a long stall.
    var cadence = HoldSequence()
    assert(cadence.press(.left, at: 0) == .left)
    assert(cadence.repeatIfDue(at: 0.25, modifiersMatch: true) == .left)
    assert(cadence.repeatIfDue(at: 0.335, modifiersMatch: true) == .left)
    assert(cadence.repeatIfDue(at: 0.411, modifiersMatch: true) == .left)
    assert(cadence.repeatIfDue(at: 0.491, modifiersMatch: true) == .left)
    assert(cadence.repeatIfDue(at: 1.0, modifiersMatch: true) == .left)
    assert(cadence.repeatIfDue(at: 1.001, modifiersMatch: true) == nil)
    assert(cadence.repeatIfDue(at: 1.05, modifiersMatch: true) == .left)
    cadence.release(.left)
    assert(cadence.repeatIfDue(at: 1.13, modifiersMatch: true) == nil)
    assert(InputLanguage.detect(id: "com.apple.inputmethod.Korean.2SetKorean", languages: ["ko"]) == .korean)
    assert(InputLanguage.detect(id: "com.apple.keylayout.ABC", languages: ["en"]) == .english)
    assert(InputLanguage.detect(id: "com.apple.inputmethod.Korean.Roman", languages: ["ko"]) == .english)
    assert(InputLanguage.detect(id: "com.apple.inputmethod.Korean.3SetKorean", languages: []) == .korean)
    assert(InputLanguage.detect(id: "third-party-korean", languages: ["ko-KR"]) == .korean)
    assert(InputLanguage.detect(id: "unknown", languages: ["ja"]) == nil)
    let document = """
    -- 한영 색상 🎨
    borders = {
        width = 5.0,
        color = {
            red = 0.5372549019607843, -- keep comment
            green = 0.7058823529411765,
            blue = 0.9803921568627451,
            alpha = 0.9,
        },
        darkColor = {
            red = 0.5372549019607843,
            green = 0.7058823529411765,
            blue = 0.9803921568627451,
            alpha = 1.0,
        },
    },
    other = {
        red = 0.123,
        shortcut = "Option+Space",
    },
    """
    do {
        let unchangedEnglish = try updatingBorderColors(in: document, language: .english)
        assert(unchangedEnglish == document)
        let orange = try updatingBorderColors(in: document, language: .korean)
        assert(orange.contains("red = 0.9607843137254902, -- keep comment"))
        assert(orange.components(separatedBy: "blue = 0.4980392156862745").count == 3)
        assert(orange.contains("width = 5.0") && orange.contains("alpha = 0.9"))
        assert(orange.contains("red = 0.123") && orange.contains("shortcut = \"Option+Space\""))
        let unchangedKorean = try updatingBorderColors(in: orange, language: .korean)
        assert(unchangedKorean == orange)
        let restoredEnglish = try updatingBorderColors(in: orange, language: .english)
        assert(restoredEnglish == document)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let settings = BorderSettingsFile()
        try document.write(to: file, atomically: true, encoding: .utf8)
        let original = try FileHandle(forReadingFrom: file)
        defer { try? original.close() }
        let changed = try settings.update(file, language: .korean)
        let sameFile = try original.readToEnd()
        assert(changed && sameFile == Data(orange.utf8))
        let repeated = try settings.update(file, language: .korean)
        assert(!repeated)
        let edited = orange + "-- saved by editor\n"
        try edited.write(to: file, atomically: true, encoding: .utf8)
        _ = try settings.update(file, language: .english)
        let saved = try String(contentsOf: file, encoding: .utf8)
        assert(saved == document + "-- saved by editor\n")
        assert(BorderSettingsFile.digitRange(from: Data("1.0".utf8), to: Data("0.25".utf8)) == nil)
        assert(BorderSettingsFile.digitRange(from: Data("1.0".utf8), to: Data("1e2".utf8)) == nil)
        do {
            _ = try updatingBorderColors(in: "borders = {\n    color = {\n        red = 0.5,\n    },\n},", language: .korean)
            fatalError("Missing color fields must not be rewritten")
        } catch BorderColorUpdateError.missingComponent { }
    } catch { fatalError("Language-border checks failed: \(error)") }
    print("Shortcut, repeat/release, fullscreen-exit tracking, input-language detection, color round-trip and config-preservation checks passed")
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let helper = ShortcutHelper()
    var specs = [
        EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
        EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
    ]
    let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == signature
        else { return OSStatus(eventNotHandledErr) }
        let helper = Unmanaged<ShortcutHelper>.fromOpaque(context).takeUnretainedValue()
        if id.id == inputHotKeyID {
            helper.inputKey(pressed: GetEventKind(event) == UInt32(kEventHotKeyPressed))
            return noErr
        }
        guard let shortcut = Shortcut(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
        if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
            helper.released(shortcut)
        } else {
            helper.pressed(shortcut)
        }
        return noErr
    }, 2, &specs, Unmanaged.passUnretained(helper).toOpaque(), nil)
    guard installStatus == noErr else {
        fputs("Could not install OmniWM shortcut handler: \(installStatus)\n", stderr)
        exit(1)
    }
    helper.start()
    withExtendedLifetime(helper) { app.run() }
}

/* FocusedInput attribution
MIT License

Copyright (c) 2023 https://github.com/laishulu

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
