// A local, count-only inbox indicator. The publisher replaces the JSON file
// atomically and gives a new revision only to new or changed requests.
import AppKit
import Darwin

private struct Snapshot: Codable, Equatable {
    let questions: Int
    let permissions: Int
    let reviews: Int
    let revision: String
    var total: Int { questions + permissions + reviews }
    var detail: String {
        [(questions, "question"), (permissions, "permission"), (reviews, "review")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" + ($0.0 == 1 ? "" : "s") }
            .joined(separator: " · ")
    }

    enum Change { case show, update, stop }
    func change(from previous: Snapshot?) -> Change {
        if total == 0 { return .stop }
        return revision == previous?.revision ? .update : .show
    }
}

private enum Failure: Error { case invalid, duplicate, test }

// Hold the lock separately from the state. A rename replaces the latter's inode.
// Use the same opened directory for reads and notifications, including on update.
private final class Inbox {
    private let directory: Int32
    private let lock: Int32
    private let name: String
    private var source: DispatchSourceFileSystemObject?

    init(_ path: String) throws {
        guard path.hasPrefix("/") else { throw Failure.invalid }
        let url = URL(fileURLWithPath: path)
        name = url.lastPathComponent
        let dir = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        var info = stat()
        guard dir >= 0 else { throw Failure.invalid }
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            close(dir)
            throw Failure.invalid
        }
        let fd = openat(dir, ".\(name).lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0, Self.isPrivateFile(fd, &info) else {
            if fd >= 0 { close(fd) }
            close(dir)
            throw Failure.invalid
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let reason = errno
            close(fd)
            close(dir)
            throw reason == EWOULDBLOCK ? Failure.duplicate : Failure.invalid
        }
        directory = dir
        lock = fd
    }

    private static func isPrivateFile(_ fd: Int32, _ info: inout stat) -> Bool {
        fstat(fd, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            && info.st_nlink == 1 && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    func snapshot() -> Snapshot? {
        let fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard Self.isPrivateFile(fd, &info), (1...16384).contains(info.st_size) else { return nil }
        var bytes = Data(count: Int(info.st_size))
        let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard n == bytes.count, let s = try? JSONDecoder().decode(Snapshot.self, from: bytes),
              [s.questions, s.permissions, s.reviews].allSatisfy({ (0...999999).contains($0) }),
              s.total == 0 || !s.revision.isEmpty else { return nil }
        return s
    }

    // A publisher may already have replaced a zero-count file and attempted
    // another launch while this process was winding down. Drop the lock first,
    // then either claim the new request or leave it to its new owner.
    func current() -> Snapshot? {
        let state = snapshot()
        if let state, state.total > 0 { return state }
        guard flock(lock, LOCK_UN) == 0, let latest = snapshot(), latest.total > 0,
              flock(lock, LOCK_EX | LOCK_NB) == 0 else { return state }
        return latest
    }

    func observe(_ refresh: @escaping (Snapshot?) -> Void) {
        let flags: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: directory,
            eventMask: flags.union(.write), queue: .main)
        source = watcher
        // Re-read once registered, so a replacement during launch cannot be lost.
        watcher.setRegistrationHandler { [weak self] in refresh(self?.current()) }
        watcher.setEventHandler { [weak self] in
            guard let self, let source = self.source else { return }
            refresh(source.data.intersection(flags).isEmpty ? self.current() : nil)
        }
        watcher.setCancelHandler { [directory] in close(directory) }
        watcher.resume()
    }

    deinit {
        if let source { source.cancel() } else { close(directory) }
        close(lock)
    }
}

private final class Banner: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor private final class Indicator: NSObject, NSApplicationDelegate {
    private let inbox: Inbox
    private var current: Snapshot?
    private var dismiss: Timer?
    private var pendingOnWake = false
    private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let detail = NSTextField(labelWithString: "")
    private let banner = Banner(contentRect: NSRect(x: 0, y: 0, width: 378, height: 104),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

    init(_ inbox: Inbox) { self.inbox = inbox }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let button = item.button
        button?.target = self
        button?.action = #selector(toggle)
        button?.image = NSImage(systemSymbolName: "tray.full", accessibilityDescription: "Compos inbox")
        button?.imagePosition = .imageLeading
        banner.hidesOnDeactivate = false
        banner.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        banner.level = .floating
        banner.isOpaque = false
        banner.backgroundColor = .clear
        banner.hasShadow = true

        let view = NSVisualEffectView(frame: banner.contentRect(forFrameRect: banner.frame))
        view.material = .popover
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 16
        view.layer?.masksToBounds = true
        banner.contentView = view
        let title = NSTextField(labelWithString: "Compos inbox")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 17, y: 69, width: 300, height: 20)
        detail.frame = NSRect(x: 17, y: 43, width: 344, height: 20)
        detail.lineBreakMode = .byTruncatingTail
        let hint = NSTextField(labelWithString: ":ComposInbox  in Neovim")
        hint.frame = NSRect(x: 17, y: 15, width: 344, height: 19)
        hint.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        hint.textColor = .secondaryLabelColor
        let close = NSButton(title: "×", target: self, action: #selector(hide(_:)))
        close.frame = NSRect(x: 338, y: 63, width: 30, height: 30)
        close.font = .systemFont(ofSize: 21)
        close.isBordered = false
        close.refusesFirstResponder = true
        close.setAccessibilityLabel("Dismiss Compos inbox banner")
        for v in [title, detail, hint, close] { view.addSubview(v) }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(awake(_:)), name: name, object: nil)
        }
        inbox.observe { [weak self] in self?.display($0) }
    }

    private func display(_ state: Snapshot?) {
        guard let state, state.total > 0 else {
            hide(nil)
            NSStatusBar.system.removeStatusItem(item)
            NSApp.terminate(nil)
            return
        }
        guard state != current else { return }
        let change = state.change(from: current)
        current = state
        item.button?.title = " \(state.total)"
        item.button?.toolTip = "Compos · \(state.detail)\n:ComposInbox in Neovim"
        detail.stringValue = state.detail
        if change == .show {
            pendingOnWake = true
            show(autoHide: true)
        }
    }

    private func show(autoHide: Bool) {
        dismiss?.invalidate()
        guard let screen = item.button?.window?.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        banner.setFrameTopLeftPoint(NSPoint(x: bounds.maxX - banner.frame.width - 16, y: bounds.maxY - 12))
        banner.orderFrontRegardless()
        if autoHide {
            dismiss = Timer.scheduledTimer(timeInterval: 9, target: self, selector: #selector(hide(_:)), userInfo: nil, repeats: false)
        }
    }

    // If the user was away, show one reminder when the screen wakes.
    // A deliberate dismissal or menu click acknowledges this batch.
    @objc private func awake(_ event: Notification) {
        guard pendingOnWake, let current, current.total > 0 else { return }
        pendingOnWake = false
        show(autoHide: true)
    }

    @objc private func hide(_ sender: Any?) {
        if sender is NSButton { pendingOnWake = false }
        dismiss?.invalidate()
        dismiss = nil
        banner.orderOut(nil)
    }
    @objc private func toggle() {
        pendingOnWake = false
        if banner.isVisible { hide(nil) } else { show(autoHide: false) }
    }
}

private func selfTest() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("attention.json")
    let inbox = try Inbox(file.path)
    do { _ = try Inbox(file.path); throw Failure.test } catch Failure.duplicate {}
    let sequence = [
        Snapshot(questions: 1, permissions: 1, reviews: 1, revision: "private"),
        Snapshot(questions: 1, permissions: 0, reviews: 1, revision: "private"),
        Snapshot(questions: 1, permissions: 0, reviews: 1, revision: "replaced"),
        Snapshot(questions: 0, permissions: 0, reviews: 1, revision: "new"),
        Snapshot(questions: 0, permissions: 0, reviews: 0, revision: "new"),
    ]
    func publish(_ s: Snapshot) throws { try JSONEncoder().encode(s).write(to: file, options: .atomic) }
    try publish(sequence[0])
    guard inbox.snapshot()?.detail == "1 question · 1 permission · 1 review" else { throw Failure.test }
    var previous: Snapshot?
    var changes: [Snapshot.Change] = []
    inbox.observe { next in
        guard let next, next != previous else { return }
        changes.append(next.change(from: previous))
        previous = next
        if changes.count < sequence.count { try? publish(sequence[changes.count]) }
    }
    let end = Date().addingTimeInterval(3)
    while changes.count < sequence.count && Date() < end {
        _ = RunLoop.current.run(mode: .default, before: end)
    }
    guard changes == [.show, .update, .show, .show, .stop] else { throw Failure.test }
    _ = try Inbox(file.path) // the resolved monitor has yielded its lock
    print("Inbox count, revision, private file lock and atomic update checks passed")
}

umask(0o077)
do {
    let args = CommandLine.arguments
    // Finish starting the watcher before the Compos shell port closes.
    // An asynchronous shell job can otherwise die before it has detached.
    if args.count == 3, args[1] == "--launch", args[2].hasPrefix("/") {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: args[0])
        child.arguments = [args[2]]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        print("started")
        exit(0)
    }
    guard args.count == 2 else { throw Failure.invalid }
    if args[1] == "--self-test" { try selfTest(); exit(0) }
    let inbox = try Inbox(args[1])
    guard let initial = inbox.current() else { throw Failure.invalid }
    if initial.total == 0 { exit(0) }
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let indicator = Indicator(inbox)
        app.delegate = indicator
        withExtendedLifetime(indicator) { app.run() }
    }
} catch Failure.duplicate {
    exit(0)
} catch {
    fputs("Compos inbox: invalid private state or failed check\n", stderr)
    exit(2)
}
