import Cocoa
import ServiceManagement
import WebKit

let repo = "nitrocode-dev/the-eye-of-claude"

/// Follows every live Claude Code session log. Reads only; sends nothing anywhere.
final class LogFollower {
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    private var offsets: [URL: UInt64] = [:]
    private var lastScan = Date.distantPast
    private var helperInfo: [URL: Data] = [:]
    var onLines: ((String, Bool, [String]) -> Void)?
    /// The status bar plugin saves what Claude Code tells it here, usage limits included.
    private var usageFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/claude-statusbar/last_stdin.json")
    private var lastUsage = Data()
    var onUsage: ((String, Double) -> Void)?
    private var openChats: Set<String>?
    private var sentOpen = false
    var onOpen: (([String]?) -> Void)?

    func tick() {
        if Date().timeIntervalSince(lastScan) > 2 { lastScan = Date(); readOpenChats(); scan(); readUsage() }
        for url in offsets.keys { read(url, backfill: false) }
    }

    /// Claude Code keeps one small file per open chat and removes it when the chat closes.
    private func readOpenChats() {
        let dir = root.deletingLastPathComponent().appendingPathComponent("sessions")
        var ids: Set<String>?
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            ids = []
            for f in files where f.pathExtension == "json" {
                guard let data = try? Data(contentsOf: f) else { continue }   // closed just now
                guard let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let pid = info["pid"] as? Int32, let id = info["sessionId"] as? String else { return }   // mid-write, try next time
                // A crashed chat leaves its file behind. shortcut: a reused pid looks open, compare procStart if that ever shows.
                if kill(pid, 0) == 0 || errno == EPERM { ids!.insert(id) }
            }
        }
        guard !sentOpen || ids != openChats else { return }
        sentOpen = true; openChats = ids
        onOpen?(ids.map(Array.init))
    }

    private func readUsage() {
        guard let data = try? Data(contentsOf: usageFile), data != lastUsage,
              let when = try? usageFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return }
        lastUsage = data
        usageFile.removeAllCachedResourceValues()
        onUsage?(String(decoding: data, as: UTF8.self), when.timeIntervalSince1970 * 1000)
    }

    private func scan() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        var found: [(URL, Date)] = []
        for case let u as URL in e where u.pathExtension == "jsonl" {
            if let m = try? u.resourceValues(forKeys: keys).contentModificationDate { found.append((u, m)) }
        }
        found.sort { $0.1 < $1.1 }
        let live = found.filter { $0.1.timeIntervalSinceNow > -600 || openChats?.contains($0.0.deletingPathExtension().lastPathComponent) == true }
        let follow = live.isEmpty ? found.suffix(1) : live[...]
        for (u, _) in follow where offsets[u] == nil {
            let size = (try? FileHandle(forReadingFrom: u).seekToEnd()) ?? 0
            // Far enough back to get past screenshots, which are single lines of 1 MB or more.
            offsets[u] = size > 8_000_000 ? size - 8_000_000 : 0
            read(u, backfill: true)
        }
        let keep = Set(follow.map { $0.0 })
        offsets = offsets.filter { keep.contains($0.key) }
        helperInfo = helperInfo.filter { keep.contains($0.key) }
        for u in keep where u.path.contains("/subagents/") { readHelperInfo(u) }
    }

    /// A helper's name and whether it is done live in a small file beside its log.
    private func readHelperInfo(_ log: URL) {
        guard let data = try? Data(contentsOf: log.deletingPathExtension().appendingPathExtension("meta.json")),
              data != helperInfo[log], let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        helperInfo[log] = data
        var events: [[String: String]] = []
        if let name = info["description"] as? String { events.append(["type": "ai-title", "aiTitle": name]) }
        if info["finished"] as? Bool == true { events.append(["type": "finished"]) }
        onLines?(log.path, true, events.compactMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) })
    }

    private func read(_ url: URL, backfill: Bool) {
        guard let h = try? FileHandle(forReadingFrom: url), let size = try? h.seekToEnd(), let from = offsets[url] else { return }
        defer { try? h.close() }
        if size < from { offsets[url] = size; return }
        guard size > from, (try? h.seek(toOffset: from)) != nil, let data = try? h.readToEnd(),
              let end = data.lastIndex(of: 10) else { return }   // wait for a whole line
        offsets[url] = from + UInt64(end) + 1
        // A backfill that starts mid-line yields one broken line; the page skips it.
        let lines = data[..<end].split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
        onLines?(url.path, backfill, lines)
    }
}

/// Reads the text in the Claude app's window, for chats that run in the cloud and leave no log here. Needs the Accessibility permission.
final class ClaudeWindow {
    private let queue = DispatchQueue(label: "claude window", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var target: (pid: pid_t, app: AXUIElement)?
    private var unfolded: Set<String> = []
    var onText: ((String, [[String]]?) -> Void)?

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 3, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
    }

    func stop() {
        timer?.cancel(); timer = nil
        queue.sync { if let target { AXUIElementSetAttributeValue(target.app, "AXManualAccessibility" as CFString, kCFBooleanFalse) }; target = nil }
        onText?("", nil)
    }

    private func get(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }

    private func tick() {
        guard AXIsProcessTrusted(), let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first?.processIdentifier else { onText?("", nil); return }
        if target?.pid != pid {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)   // Electron keeps its text to itself until asked
            target = (pid, app)
        }
        guard let app = target?.app, let window = get(app, "AXMainWindow") ?? get(app, "AXFocusedWindow"), CFGetTypeID(window) == AXUIElementGetTypeID() else { onText?("", nil); return }
        var items: [[String]] = [], count = 0, inTasks = false, more: AXUIElement?
        func walk(_ e: AXUIElement, _ depth: Int) {
            count += 1
            guard count < 8000, depth < 90 else { return }   // shortcut: a longer window is cut off, raise if one ever is
            let role = get(e, "AXRole") as? String ?? ""
            for key in role == "AXStaticText" ? ["AXValue"] : role == "AXTextArea" ? [] : ["AXTitle", "AXDescription"] {   // never what you are typing
                if let s = get(e, key) as? String, !s.isEmpty { items.append([role, s]); break }
            }
            if role == "AXTextArea" { items.append([role, ""]); return }
            if role == "AXGroup", let name = items.last, name[0] == role { inTasks = name[1] == "Background tasks" }
            if inTasks, role == "AXButton", items.last == [role, "Show more"] { more = e }
            for c in get(e, "AXChildren") as? [AXUIElement] ?? [] { walk(c, depth + 1) }
        }
        walk(window as! AXUIElement, 0)
        let title = get(window as! AXUIElement, "AXTitle") as? String ?? ""
        // The list of helpers is folded after a few. Unfold it once per chat, so it stays folded if you fold it again.
        if let more, unfolded.insert(title).inserted { AXUIElementPerformAction(more, "AXPress" as CFString) }
        onText?(title, items)
    }
}

/// Brings the window a chat runs in to the front: its terminal, or the Claude desktop app.
enum ChatWindow {
    private static let scripts = [
        "com.apple.Terminal": """
            on run argv
              tell application id "com.apple.Terminal"
                repeat with w in windows
                  try
                    repeat with t in tabs of w
                      if tty of t is item 1 of argv then
                        set selected of t to true
                        set miniaturized of w to false
                        set frontmost of w to true
                        return
                      end if
                    end repeat
                  end try
                end repeat
              end tell
            end run
            """,
        "com.googlecode.iterm2": """
            on run argv
              tell application id "com.googlecode.iterm2"
                repeat with w in windows
                  repeat with t in tabs of w
                    repeat with s in sessions of t
                      if tty of s is item 1 of argv then
                        select w
                        select t
                        select s
                        return
                      end if
                    end repeat
                  end repeat
                end repeat
              end tell
            end run
            """]

    private static func process(_ pid: pid_t) -> (parent: pid_t, tty: String?)? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return (info.kp_eproc.e_ppid, devname(info.kp_eproc.e_tdev, S_IFCHR).map { "/dev/" + String(cString: $0) })
    }

    /// The desktop app has its own id for each chat, saved in a file that also names ours.
    private static func desktopLink(_ id: String) -> URL? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        for case let f as URL in FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) ?? .init() where f.lastPathComponent.hasPrefix("local_") {
            guard let data = try? Data(contentsOf: f), let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  info["cliSessionId"] as? String == id, let own = info["sessionId"] as? String else { continue }
            return URL(string: "claude://code/continue?session=\(own)")
        }
        return nil
    }

    static func show(_ id: String) {
        if id.hasPrefix("screen:") { NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first?.activate(options: []); return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var desktop = false
        let pids = files.compactMap { f -> pid_t? in
            guard let data = try? Data(contentsOf: f), let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  info["sessionId"] as? String == id else { return nil }
            if info["entrypoint"] as? String == "claude-desktop" { desktop = true }
            return info["pid"] as? Int32
        }
        if desktop {
            if let link = desktopLink(id), NSWorkspace.shared.open(link) { return }
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first?.activate(options: [])
            return
        }
        guard let chat = pids.first(where: { process($0) != nil }), let tty = process(chat)?.tty else { NSSound.beep(); return }
        var pid = chat, owner: NSRunningApplication?
        while owner == nil, pid > 1, let p = process(pid) {
            pid = p.parent
            if let a = NSRunningApplication(processIdentifier: pid), a.activationPolicy == .regular { owner = a }
        }
        guard let owner else { NSSound.beep(); return }   // for example inside tmux, which no window owns
        // shortcut: other terminals only come forward as an app, add a script above to pick the exact window.
        guard let script = scripts[owner.bundleIdentifier ?? ""] else { owner.activate(options: []); return }
        let run = Process()
        run.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        run.arguments = ["-e", script, tty]
        run.terminationHandler = { _ in DispatchQueue.main.async { owner.activate(options: []) } }   // even if macOS was told not to allow the script
        do { try run.run() } catch { owner.activate(options: []) }
    }
}

/// The page covers the title bar, so a drag anywhere moves the window. A click on a chat's text opens that chat.
final class DragWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 && event.locationInWindow.y > bounds.height - 30 { window?.performZoom(nil) }
        else if window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged])?.type == .leftMouseDragged { window?.performDrag(with: event) }
        else {
            let p = convert(event.locationInWindow, from: nil)
            callAsyncJavaScript("return chatAt(x, y)", arguments: ["x": p.x, "y": isFlipped ? p.y : bounds.height - p.y], in: nil, in: .page) {
                if case .success(let id as String) = $0 { ChatWindow.show(id) }
            }
        }
    }
}

final class App: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var web: WKWebView!
    let follower = LogFollower()
    let claudeWindow = ClaudeWindow()
    let queue = DispatchQueue(label: "logs", qos: .utility)
    var timer: DispatchSourceTimer?
    let themeButton = NSButton(frame: NSRect(x: 0, y: 0, width: 40, height: 28))

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "The Eye Of Claude"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 640, height: 460)
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        web = DragWebView(frame: .zero)
        web.navigationDelegate = self
        web.isHidden = true   // until the page knows its colours
        window.contentView = web
        themeButton.isBordered = false
        themeButton.target = self
        themeButton.action = #selector(toggleLight)
        let corner = NSTitlebarAccessoryViewController()
        corner.view = themeButton
        corner.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(corner)
        applyTheme()
        window.center()
        window.setFrameAutosaveName("main")
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let page = Bundle.main.url(forResource: "index", withExtension: "html")!
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        checkForUpdate()
    }

    /// Asks GitHub once per launch for the newest release. Offline or no answer: stays quiet until next time.
    func checkForUpdate() {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, _, _ in
            guard let data, let release = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = release["tag_name"] as? String,
                  let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return }
            let newest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard newest.compare(mine, options: .numeric) == .orderedDescending else { return }
            DispatchQueue.main.async { self.offerUpdate(newest) }
        }.resume()
    }

    func offerUpdate(_ version: String) {
        let button = NSButton(title: "", target: self, action: #selector(openRelease))
        button.attributedTitle = NSAttributedString(string: "Update to \(version)", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
        button.toolTip = "Open the download page on GitHub"
        button.isBordered = false
        button.wantsLayer = true   // solid, so it reads over the moving code
        button.layer?.backgroundColor = NSColor(srgbRed: 0.72, green: 0.09, blue: 0.05, alpha: 1).cgColor
        button.layer?.cornerRadius = 4
        let width = button.attributedTitle.size().width + 18
        button.frame = NSRect(x: 0, y: 5, width: width, height: 18)
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 28))
        holder.addSubview(button)
        let corner = NSTitlebarAccessoryViewController()
        corner.view = holder
        corner.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(corner)
    }

    @objc func openRelease() { NSWorkspace.shared.open(URL(string: "https://github.com/\(repo)/releases/latest")!) }

    @objc func toggleLogin() {
        let login = SMAppService.mainApp
        do {
            if login.status == .enabled { try login.unregister() } else { try login.register() }
        } catch {
            if login.status != .requiresApproval { NSAlert(error: error).runModal() }
        }
        if login.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }   // turned off there by the user
    }

    @objc func toggleLight() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "light"), forKey: "light")
        applyTheme()
    }

    @objc func toggleDesktop() {
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "terminalOnly"), forKey: "terminalOnly")
        applyDesktop()
    }

    @objc func toggleCloud() {
        let on = !UserDefaults.standard.bool(forKey: "cloudChats")
        UserDefaults.standard.set(on, forKey: "cloudChats")
        if on { askToRead(); claudeWindow.start() } else { claudeWindow.stop() }
    }

    /// macOS shows its own question, and only if the permission is missing.
    func askToRead() {
        guard !AXIsProcessTrusted() else { return }
        // After an update the old permission still looks switched on but no longer counts, so clear this app's entry before asking.
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "local.claudewatcher"]
        if (try? reset.run()) != nil { reset.waitUntilExit() }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func applicationWillTerminate(_ n: Notification) { claudeWindow.onText = nil; claudeWindow.stop() }

    func applyDesktop() { web.evaluateJavaScript("terminalOnly = \(UserDefaults.standard.bool(forKey: "terminalOnly")); show()") }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleLight) { item.state = UserDefaults.standard.bool(forKey: "light") ? .on : .off }
        if item.action == #selector(toggleDesktop) { item.state = UserDefaults.standard.bool(forKey: "terminalOnly") ? .off : .on }
        if item.action == #selector(toggleCloud) { item.state = UserDefaults.standard.bool(forKey: "cloudChats") ? .on : .off }
        if item.action == #selector(toggleLogin) { item.state = SMAppService.mainApp.status == .enabled ? .on : .off }
        return true
    }

    func applyTheme() {
        let light = UserDefaults.standard.bool(forKey: "light")
        let paper = light ? NSColor(srgbRed: 0.937, green: 0.902, blue: 0.847, alpha: 1) : .black
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.backgroundColor = paper
        web.underPageBackgroundColor = paper
        let label = light ? "Switch to dark mode" : "Switch to light mode"
        themeButton.image = NSImage(systemSymbolName: light ? "moon.fill" : "sun.max.fill", accessibilityDescription: label)
        themeButton.contentTintColor = light ? NSColor(srgbRed: 0.48, green: 0.27, blue: 0.22, alpha: 1) : NSColor(srgbRed: 0.91, green: 0.86, blue: 0.80, alpha: 1)
        themeButton.toolTip = label
        web.evaluateJavaScript("document.documentElement.dataset.theme = '\(light ? "light" : "dark")'")
    }

    func webView(_ w: WKWebView, didFinish nav: WKNavigation!) {
        applyTheme()
        applyDesktop()
        w.isHidden = false
        guard timer == nil else { return }
        follower.onLines = { path, backfill, lines in
            DispatchQueue.main.async {
                w.callAsyncJavaScript("feed(path, backfill, lines)",
                                      arguments: ["path": path, "backfill": backfill, "lines": lines],
                                      in: nil, in: .page) { if case .failure(let e) = $0 { NSLog("feed: \(e)") } }
            }
        }
        follower.onOpen = { ids in
            DispatchQueue.main.async {
                w.callAsyncJavaScript("openChats(ids)", arguments: ["ids": ids ?? NSNull()], in: nil, in: .page) { if case .failure(let e) = $0 { NSLog("open: \(e)") } }
            }
        }
        follower.onUsage = { json, when in
            DispatchQueue.main.async {
                w.callAsyncJavaScript("usage(json, when)", arguments: ["json": json, "when": when], in: nil, in: .page) { if case .failure(let e) = $0 { NSLog("usage: \(e)") } }
            }
        }
        claudeWindow.onText = { title, items in
            DispatchQueue.main.async {
                w.callAsyncJavaScript("claudeWindow(title, items)", arguments: ["title": title, "items": items ?? NSNull()], in: nil, in: .page) { if case .failure(let e) = $0 { NSLog("window: \(e)") } }
            }
        }
        if UserDefaults.standard.bool(forKey: "cloudChats") { askToRead(); claudeWindow.start() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.25, leeway: .milliseconds(50))
        t.setEventHandler { [follower] in follower.tick() }
        t.resume()
        timer = t
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.regular)
let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
sub.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
sub.addItem(withTitle: "Light Mode", action: #selector(App.toggleLight), keyEquivalent: "l")
sub.addItem(withTitle: "Show Desktop App Chats", action: #selector(App.toggleDesktop), keyEquivalent: "")
sub.addItem(withTitle: "Show Cloud Chats Open in the Claude App", action: #selector(App.toggleCloud), keyEquivalent: "")
sub.addItem(withTitle: "Start at Login", action: #selector(App.toggleLogin), keyEquivalent: "")
sub.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
sub.addItem(withTitle: "Quit The Eye Of Claude", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
item.submenu = sub
menu.addItem(item)
app.mainMenu = menu
app.run()
