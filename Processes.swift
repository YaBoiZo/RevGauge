// RevGauge: click a gauge to see what's eating CPU / RAM / SSD, and stop it.
import Cocoa
import Darwin

enum Category: Int { case cpu = 0, ram = 1, ssd = 2 }

/// One row: an app (all its helper processes summed) or a lone background process.
struct ProcRow {
    let key: String
    let name: String
    let iconPath: String
    var pids: [pid_t]
    var value: Double        // CPU %, RAM bytes, or SSD bytes/sec
    let appPath: String?
    var killable: Bool
}

final class ProcessSampler {
    private struct Raw { let pid: pid_t; let uid: uid_t; let cpu: Double; let rss: UInt64; let path: String }

    private var lastDisk: [pid_t: UInt64] = [:]
    private var lastDiskTime: Date?
    private let myUID = getuid()
    private let myPID = getpid()

    /// Killing these logs you out or blanks the screen; they never get an ✕.
    static let protected: Set<String> = ["loginwindow", "WindowServer", "launchd", "kernel_task", "SystemUIServer",
                                         "ControlCenter", "Dock", "Finder", "NotificationCenter", "RevGauge"]

    private func psList() -> [Raw] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Ao", "pid=,uid=,pcpu=,rss=,comm="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var rows: [Raw] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let uid = UInt32(f[1]),
                  let cpu = Double(f[2]), let rss = UInt64(f[3]) else { continue }
            rows.append(Raw(pid: pid, uid: uid, cpu: cpu, rss: rss * 1024, path: String(f[4])))
        }
        return rows
    }

    /// Memory footprint (what Activity Monitor calls "Memory") and disk bytes. Own processes only.
    private func usage(_ pid: pid_t) -> rusage_info_v4? {
        var ri = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &ri) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return r == 0 ? ri : nil
    }

    /// macOS's own background services: killing them is pointless (launchd restarts them) and can glitch the system.
    static func isSystem(_ path: String) -> Bool {
        if path.hasPrefix("/System/Applications/") { return false } // TextEdit, Music, etc. are normal apps
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// Outermost .app in an executable path, so Chrome's helpers count as Chrome.
    static func appPath(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    func sample(_ cat: Category, limit: Int = 8) -> [ProcRow] {
        let raws = psList()
        let now = Date()
        let dt = lastDiskTime.map { now.timeIntervalSince($0) } ?? 0
        var newDisk: [pid_t: UInt64] = [:]
        var groups: [String: ProcRow] = [:]

        for r in raws where r.pid > 0 {
            let value: Double
            switch cat {
            case .cpu:
                value = r.cpu
            case .ram:
                value = Double(usage(r.pid)?.ri_phys_footprint ?? r.rss)
            case .ssd:
                guard let u = usage(r.pid) else { continue }
                let total = u.ri_diskio_bytesread &+ u.ri_diskio_byteswritten
                newDisk[r.pid] = total
                if let prev = lastDisk[r.pid], dt > 0, total >= prev {
                    value = Double(total - prev) / dt
                } else { value = 0 }
            }

            let app = Self.appPath(r.path)
            let key = app ?? "pid:\(r.pid)"
            let mine = r.uid == myUID && r.pid != myPID
            if var g = groups[key] {
                g.value += value
                g.pids.append(r.pid)
                g.killable = g.killable && (mine || r.pid == myPID)
                groups[key] = g
            } else {
                let name = app.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                    ?? (r.path as NSString).lastPathComponent
                groups[key] = ProcRow(key: key, name: name, iconPath: app ?? r.path, pids: [r.pid], value: value,
                                      appPath: app, killable: mine && !Self.protected.contains(name) && !Self.isSystem(r.path))
            }
        }
        if cat == .ssd { lastDisk = newDisk; lastDiskTime = now }

        let minimum: Double = cat == .ssd ? 1024 : (cat == .cpu ? 0.1 : 1)
        return Array(groups.values.filter { $0.value >= minimum }.sorted { $0.value > $1.value }.prefix(limit))
    }

    /// Apps get a normal Quit (they can still ask to save). Background processes get
    /// SIGTERM, then SIGKILL if still alive after 2s. `force` skips the polite step.
    static func stop(_ row: ProcRow, force: Bool) {
        if let appPath = row.appPath,
           let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == appPath }) {
            if force ? app.forceTerminate() : app.terminate() { return }
        }
        for pid in row.pids { Darwin.kill(pid, force ? SIGKILL : SIGTERM) }
        guard !force else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            for pid in row.pids where Darwin.kill(pid, 0) == 0 { Darwin.kill(pid, SIGKILL) }
        }
    }
}

// MARK: - Formatting and colors (same cyan -> amber -> red as the gauges)

enum Fmt {
    static func value(_ v: Double, _ cat: Category) -> String {
        switch cat {
        case .cpu: return v < 10 ? String(format: "%.1f%%", v) : String(format: "%.0f%%", v)
        case .ram: return bytes(v)
        case .ssd: return bytes(v) + "/s"
        }
    }
    static func bytes(_ v: Double) -> String {
        if v >= 1_073_741_824 { return String(format: "%.1f GB", v / 1_073_741_824) }
        if v >= 1_048_576 { return String(format: "%.0f MB", v / 1_048_576) }
        return String(format: "%.0f KB", v / 1024)
    }
    /// 0...1 "how bad is this one process".
    static func heat(_ v: Double, _ cat: Category) -> Double {
        switch cat {
        case .cpu: return min(1, v / 100)
        case .ram: return min(1, v / (Double(ProcessInfo.processInfo.physicalMemory) * 0.25))
        case .ssd: return min(1, v / 200_000_000)
        }
    }
    static func color(_ k: Double) -> NSColor {
        let cyan: [CGFloat] = [34, 211, 238], amber: [CGFloat] = [251, 191, 36], red: [CGFloat] = [244, 63, 94]
        let (a, b, t) = k < 0.6 ? (cyan, amber, CGFloat(k / 0.6)) : (amber, red, CGFloat((k - 0.6) / 0.4))
        return NSColor(srgbRed: (a[0] + (b[0] - a[0]) * t) / 255, green: (a[1] + (b[1] - a[1]) * t) / 255,
                       blue: (a[2] + (b[2] - a[2]) * t) / 255, alpha: 1)
    }
}

// MARK: - Views

class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Solid dark panel: no glass see-through, no vibrancy washing out the colored numbers.
final class PanelRoot: FlippedView {
    override var allowsVibrancy: Bool { false }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.085, green: 0.09, blue: 0.105, alpha: 1).cgColor
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class HoverButton: NSButton {
    var normalTint: NSColor = .tertiaryLabelColor
    private var area: NSTrackingArea?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area!)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { contentTintColor = .systemRed }
    override func mouseExited(with event: NSEvent) { contentTintColor = normalTint }
}

final class ProcRowView: FlippedView {
    static let height: CGFloat = 36
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let value = NSTextField(labelWithString: "")
    private let track = NSView()
    private let bar = NSView()
    private let killButton = HoverButton()
    private var area: NSTrackingArea?
    private(set) var row: ProcRow?
    var onKill: ((ProcRow, Bool) -> Void)?

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        wantsLayer = true
        layer?.cornerRadius = 8

        icon.frame = NSRect(x: 10, y: 8, width: 20, height: 20)
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)

        let textW = width - 40 - 112
        name.frame = NSRect(x: 40, y: 6, width: textW, height: 16)
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        addSubview(name)

        track.frame = NSRect(x: 40, y: 25, width: textW, height: 3)
        track.wantsLayer = true
        track.layer?.cornerRadius = 1.5
        track.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        addSubview(track)
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 1.5
        track.addSubview(bar)

        value.frame = NSRect(x: width - 108, y: 10, width: 72, height: 16)
        value.alignment = .right
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        addSubview(value)

        killButton.frame = NSRect(x: width - 31, y: 8, width: 20, height: 20)
        killButton.isBordered = false
        killButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Quit")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        killButton.contentTintColor = killButton.normalTint
        killButton.target = self
        killButton.action = #selector(killClicked)
        killButton.toolTip = "Quit  (⌥-click to force quit)"
        addSubview(killButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        if let area { removeTrackingArea(area) }
        area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area!)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }

    func show(_ row: ProcRow, _ cat: Category, maxValue: Double) {
        if self.row?.key != row.key {
            icon.image = NSWorkspace.shared.icon(forFile: row.iconPath)
        }
        self.row = row
        name.stringValue = row.pids.count > 1 ? "\(row.name)  ·  \(row.pids.count)" : row.name
        name.toolTip = row.appPath ?? row.iconPath
        value.stringValue = Fmt.value(row.value, cat)
        let c = Fmt.color(Fmt.heat(row.value, cat))
        value.textColor = c
        bar.layer?.backgroundColor = c.cgColor
        let f = maxValue > 0 ? CGFloat(row.value / maxValue) : 0
        bar.frame = NSRect(x: 0, y: 0, width: max(3, track.bounds.width * f), height: 3)
        killButton.isHidden = !row.killable
        isHidden = false
    }

    @objc private func killClicked() {
        guard let row else { return }
        let force = NSEvent.modifierFlags.contains(.option)
        onKill?(row, force)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; animator().alphaValue = 0.25 }
    }
}

final class ProcessPanel: NSViewController {
    static let width: CGFloat = 330
    private let sampler = ProcessSampler()
    private let metrics: Metrics
    private(set) var category: Category = .ram
    private let tabs = NSSegmentedControl(labels: ["CPU", "RAM", "SSD"], trackingMode: .selectOne, target: nil, action: nil)
    private let summary = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "Measuring…")
    private var rows: [ProcRowView] = []
    private let footerButton = NSButton(title: "", target: nil, action: nil)
    private var timer: Timer?

    init(metrics: Metrics) {
        self.metrics = metrics
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let w = Self.width, pad: CGFloat = 12
        let root = PanelRoot(frame: .zero)

        tabs.frame = NSRect(x: pad, y: 12, width: w - pad * 2, height: 24)
        tabs.segmentStyle = .automatic
        for i in 0..<3 { tabs.setWidth((w - pad * 2 - 4) / 3, forSegment: i) }
        tabs.target = self
        tabs.action = #selector(tabChanged)
        root.addSubview(tabs)

        summary.frame = NSRect(x: pad + 2, y: 46, width: w - pad * 2, height: 20)
        summary.font = .systemFont(ofSize: 15, weight: .semibold)
        root.addSubview(summary)
        subtitle.frame = NSRect(x: pad + 2, y: 67, width: w - pad * 2, height: 15)
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        root.addSubview(subtitle)

        var y: CGFloat = 90
        for _ in 0..<8 {
            let r = ProcRowView(width: w - 12)
            r.frame.origin = NSPoint(x: 6, y: y)
            r.onKill = { [weak self] row, force in self?.stop(row, force: force) }
            r.isHidden = true
            root.addSubview(r)
            rows.append(r)
            y += ProcRowView.height
        }
        empty.frame = NSRect(x: 0, y: 150, width: w, height: 18)
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        root.addSubview(empty)

        let line = NSBox(frame: NSRect(x: pad, y: y + 6, width: w - pad * 2, height: 1))
        line.boxType = .separator
        root.addSubview(line)

        let hint = NSTextField(labelWithString: "✕ quits   ⌥✕ force quits")
        hint.frame = NSRect(x: pad + 2, y: y + 17, width: 170, height: 15)
        hint.font = .systemFont(ofSize: 10.5)
        hint.textColor = .tertiaryLabelColor
        root.addSubview(hint)

        footerButton.frame = NSRect(x: w - pad - 140, y: y + 11, width: 140, height: 24)
        footerButton.bezelStyle = .rounded
        footerButton.controlSize = .small
        footerButton.target = self
        footerButton.action = #selector(footerClicked)
        root.addSubview(footerButton)

        root.frame = NSRect(x: 0, y: 0, width: w, height: y + 44)
        view = root
    }

    func show(_ cat: Category) {
        category = cat
        tabs.selectedSegment = cat.rawValue
        rows.forEach { $0.isHidden = true; $0.alphaValue = 1 }
        refresh()
        // SSD needs two samples for a rate, so take the second one quickly.
        if cat == .ssd { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.refresh() } }
    }

    func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stopTimer() { timer?.invalidate(); timer = nil }

    @objc private func tabChanged() { show(Category(rawValue: tabs.selectedSegment) ?? .ram) }

    private func refresh() {
        let cat = category
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        switch cat {
        case .cpu:
            summary.stringValue = String(format: "CPU  %.0f%%", metrics.cpuNow)
            subtitle.stringValue = "Top by CPU right now"
            footerButton.title = "Activity Monitor"
        case .ram:
            let pct = metrics.ram()
            summary.stringValue = String(format: "RAM  %.0f%%   ·   %@ of %@", pct,
                                         Fmt.bytes(total * pct / 100), Fmt.bytes(total))
            subtitle.stringValue = "Top by memory (apps include their helpers)"
            footerButton.title = "Activity Monitor"
        case .ssd:
            let free = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            summary.stringValue = String(format: "SSD  %.0f%% full   ·   %@ free", metrics.ssd(), Fmt.bytes(Double(free)))
            subtitle.stringValue = "Top by disk reads + writes right now"
            footerButton.title = "Storage Settings"
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let list = self.sampler.sample(cat)
            DispatchQueue.main.async {
                guard self.category == cat else { return }
                let maxV = list.first?.value ?? 1
                for (i, r) in self.rows.enumerated() {
                    if i < list.count {
                        if r.row?.key != list[i].key { r.alphaValue = 1 }
                        r.show(list[i], cat, maxValue: maxV)
                    } else { r.isHidden = true }
                }
                self.empty.isHidden = !list.isEmpty
                self.empty.stringValue = cat == .ssd ? "No disk activity right now" : "Measuring…"
            }
        }
    }

    private func stop(_ row: ProcRow, force: Bool) {
        ProcessSampler.stop(row, force: force)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.refresh() }
    }

    @objc private func footerClicked() {
        if category == .ssd {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }
    }
}
