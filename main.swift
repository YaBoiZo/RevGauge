// RevGauge: menu bar CPU / RAM / SSD gauges in the "Tach x Sweep hybrid" style.
import Cocoa

// MARK: - Live system numbers

final class Metrics {
    private var prev: host_cpu_load_info?
    /// Last CPU reading, so the process panel can show it without disturbing the deltas.
    private(set) var cpuNow: Double = 0

    /// CPU load in % across all cores, since the last call.
    func cpu() -> Double {
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        var info = host_cpu_load_info()
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        defer { prev = info }
        guard let p = prev else { return 0 }
        let t = info.cpu_ticks, q = p.cpu_ticks
        let user = Double(t.0 &- q.0), sys = Double(t.1 &- q.1)
        let idle = Double(t.2 &- q.2), nice = Double(t.3 &- q.3)
        let total = user + sys + idle + nice
        cpuNow = total > 0 ? (user + sys + nice) / total * 100 : 0
        return cpuNow
    }

    /// Memory used in %, same idea as Activity Monitor's "Memory Used" (app + wired + compressed).
    func ram() -> Double {
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        var s = vm_statistics64()
        let kr = withUnsafeMutablePointer(to: &s) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let pages = Double(s.internal_page_count) - Double(s.purgeable_count)
            + Double(s.wire_count) + Double(s.compressor_page_count)
        let used = pages * Double(pageSize)
        return min(100, max(0, used / Double(ProcessInfo.processInfo.physicalMemory) * 100))
    }

    /// Startup disk space used in %.
    func ssd() -> Double {
        let url = URL(fileURLWithPath: "/")
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity, total > 0
        else { return 0 }
        return Double(total - free) / Double(total) * 100
    }
}

extension Metrics {
    /// Bytes per second down / up across Wi-Fi and Ethernet (en*) since the last call.
    func net() -> (down: Double, up: Double) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return (0, 0) }
        defer { freeifaddrs(list) }
        var i: UInt64 = 0, o: UInt64 = 0
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let a = p.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_LINK),
                  let d = p.pointee.ifa_data, String(cString: p.pointee.ifa_name).hasPrefix("en") else { continue }
            let data = d.assumingMemoryBound(to: if_data.self).pointee
            i += UInt64(data.ifi_ibytes); o += UInt64(data.ifi_obytes)
        }
        let now = Date()
        defer { NetState.prev = (i, o, now) }
        guard let p = NetState.prev else { return (0, 0) }
        let dt = now.timeIntervalSince(p.2)
        guard dt > 0 else { return (0, 0) }
        return (i >= p.0 ? Double(i - p.0) / dt : 0, o >= p.1 ? Double(o - p.1) / dt : 0)
    }
}
enum NetState { nonisolated(unsafe) static var prev: (UInt64, UInt64, Date)? }

/// 1 KB/s = 0%, `cap` = 100% (your measured top speed, else 1 Gbit), log scale so everyday speeds still move the ring.
func netPercent(_ bps: Double, cap: Double = 125_000_000) -> Double {
    guard bps > 1000 else { return 0 }
    return min(100, log10(bps / 1000) / log10(max(cap, 10_000) / 1000) * 100)
}

/// Runs macOS's built-in speed test. Returns (download, upload) in bytes per second.
func runNetworkQuality() -> (down: Double, up: Double)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
    p.arguments = ["-c", "-M", "25"]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dl = j["dl_throughput"] as? Double, let ul = j["ul_throughput"] as? Double else { return nil }
    return (dl / 8, ul / 8)
}

func mbps(_ bytesPerSec: Double) -> String { String(format: "%.0f Mbps", bytesPerSec * 8 / 1_000_000) }

/// Launch at login via a LaunchAgent in ~/Library/LaunchAgents (survives rebuilds of this unsigned app).
enum LoginAgent {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/local.revgauge.plist")
    static var isOn: Bool { FileManager.default.fileExists(atPath: url.path) }
    static func on() {
        let plist: [String: Any] = [
            "Label": "local.revgauge",
            "ProgramArguments": ["/usr/bin/open", "-g", Bundle.main.bundlePath],
            "RunAtLoad": true,
        ]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? d.write(to: url)
        }
    }
    static func off() { try? FileManager.default.removeItem(at: url) }
}

enum SpeedStore {
    static var down: Double { UserDefaults.standard.double(forKey: "capDown") }
    static var up: Double { UserDefaults.standard.double(forKey: "capUp") }
    static var date: Date? { UserDefaults.standard.object(forKey: "capDate") as? Date }
    static func save(_ r: (down: Double, up: Double)) {
        UserDefaults.standard.set(r.down, forKey: "capDown")
        UserDefaults.standard.set(r.up, forKey: "capUp")
        UserDefaults.standard.set(Date(), forKey: "capDate")
    }
    static var summary: String {
        guard down > 0, let d = date else { return "Internet speed: not tested yet" }
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short
        return "Internet speed: ↓ \(mbps(down))   ↑ \(mbps(up))   (\(f.string(from: d)))"
    }
}

func speedText(_ bps: Double) -> String {
    if bps < 1000 { return "\(Int(bps))B" }
    if bps < 1_000_000 { return "\(Int(bps / 1000))K" }
    if bps < 10_000_000 { return String(format: "%.1fM", bps / 1_000_000) }
    return "\(Int(bps / 1_000_000))M"
}

// MARK: - The gauge strip

final class GaugeView: NSView {
    // 0 CPU, 1 RAM, 2 SSD, 3 download %, 4 upload % (log scale)
    var target: [Double] = [0, 0, 0, 0, 0]
    var shown: [Double] = [0, 0, 0, 0, 0]
    var downText = "0B", upText = "0B"
    var redline: Double = 90
    var phase: Double = 0
    let labels = ["CPU", "RAM", "SSD"]

    static let ring: CGFloat = 20, textW: CGFloat = 19, netTextW: CGFloat = 23, inner: CGFloat = 3, gap: CGFloat = 9, pad: CGFloat = 3
    static var unitW: CGFloat { ring + inner + textW }
    static let dividerGap: CGFloat = 20
    static var width: CGFloat { pad + unitW * 3 + gap * 3 + ring + inner + netTextW + dividerGap + 1 }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // let clicks reach the status button

    /// Advance one animation frame. Returns true while there is still motion to draw.
    func step() -> Bool {
        var moving = false
        for i in 0..<shown.count {
            let d = target[i] - shown[i]
            if abs(d) > 0.8 { shown[i] += d * 0.55; moving = true } else { shown[i] = target[i] }
        }
        let hit = shown[0...3].contains { $0 >= redline }
        if hit { phase += 0.65 }
        // Only redraw when something visible changed. Every redraw is expensive on macOS 27
        // (the status item is re-snapshotted for each display), so use whole-percent steps.
        let key = shown.map { Int($0.rounded()) } + [hit ? Int(phase * 10) : -1, downText.hashValue, upText.hashValue]
        if key != lastKey { lastKey = key; needsDisplay = true }
        return moving || hit
    }
    private var lastKey: [Int] = []

    /// Skip tiny wiggles so the gauge isn't animating nonstop.
    func setTarget(_ vals: [Double]) {
        for i in 0..<shown.count {
            // Network rings move in 4% steps so constant small traffic doesn't keep them animating.
            let v = i >= 3 ? (vals[i] / 4).rounded() * 4 : vals[i]
            if abs(v - target[i]) >= 1 || v >= redline || target[i] >= redline { target[i] = v }
        }
    }

    private static let red = NSColor(srgbRed: 244/255, green: 63/255, blue: 94/255, alpha: 1)
    private static let labelFont = NSFont.monospacedSystemFont(ofSize: 6, weight: .bold)
    private static let numFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
    private static let netFont = NSFont.monospacedSystemFont(ofSize: 7.5, weight: .semibold)
    private func gray(_ w: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: w, green: w, blue: w, alpha: a) }

    private func sweepColor(_ v: Double) -> NSColor {
        let k = CGFloat(max(0, min(1, (v - 40) / 45)))
        let a: [CGFloat] = [34, 211, 238], b: [CGFloat] = [251, 191, 36]
        return NSColor(srgbRed: (a[0] + (b[0] - a[0]) * k) / 255,
                       green: (a[1] + (b[1] - a[1]) * k) / 255,
                       blue: (a[2] + (b[2] - a[2]) * k) / 255, alpha: 1)
    }

    private func arc(_ ctx: CGContext, _ c: CGPoint, from p0: Double, to p1: Double, _ color: NSColor,
                     round: Bool, r: CGFloat = 8, w: CGFloat = 2.2) {
        // 270 degree sweep starting bottom-left (135 deg, y-down), like the design's SVG.
        let a0 = (135 + 270 * p0 / 100) * .pi / 180
        let a1 = (135 + 270 * p1 / 100) * .pi / 180
        ctx.beginPath()
        ctx.addArc(center: c, radius: r, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.setLineWidth(w)
        ctx.setLineCap(round ? .round : .butt)
        ctx.setStrokeColor(color.cgColor)
        ctx.strokePath()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let midY = bounds.midY
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let textC = dark ? gray(0.93) : gray(0.1)
        let labelC = dark ? gray(0.62) : gray(0.38)
        let trackC = dark ? gray(1, 0.16) : gray(0, 0.16)
        let redText = dark ? NSColor(srgbRed: 1, green: 122/255, blue: 143/255, alpha: 1)
                           : NSColor(srgbRed: 200/255, green: 20/255, blue: 60/255, alpha: 1)
        let pulse = 0.5 + 0.5 * sin(phase)

        func ring(_ c: CGPoint, _ v: Double) {
            let hit = v >= redline
            ctx.saveGState()
            if hit { ctx.setShadow(offset: .zero, blur: CGFloat(2 + pulse * 6), color: Self.red.cgColor) }
            arc(ctx, c, from: 0, to: 100, trackC, round: false)
            arc(ctx, c, from: redline, to: 100, Self.red.withAlphaComponent(0.55), round: false)
            arc(ctx, c, from: 0, to: max(v, 1), hit ? Self.red : sweepColor(v), round: true)
            ctx.restoreGState()
        }

        for i in 0..<3 {
            let v = shown[i]
            let x = Self.pad + CGFloat(i) * (Self.unitW + Self.gap)
            ring(CGPoint(x: x + Self.ring / 2, y: midY), v)
            let tx = x + Self.ring + Self.inner
            NSAttributedString(string: labels[i], attributes: [
                .font: Self.labelFont, .foregroundColor: labelC, .kern: 0.3,
            ]).draw(at: NSPoint(x: tx, y: midY - 10))
            NSAttributedString(string: "\(Int(v.rounded()))", attributes: [
                .font: Self.numFont, .foregroundColor: v >= redline ? redText : textC,
            ]).draw(at: NSPoint(x: tx - 0.5, y: midY - 3.5))
        }

        // Network: outer ring = download (cyan), thin inner ring = upload (violet). Fixed colors so they never mix up.
        let downC = dark ? NSColor(srgbRed: 34/255, green: 211/255, blue: 238/255, alpha: 1)
                         : NSColor(srgbRed: 8/255, green: 145/255, blue: 178/255, alpha: 1)
        let upC = dark ? NSColor(srgbRed: 196/255, green: 140/255, blue: 255/255, alpha: 1)
                       : NSColor(srgbRed: 124/255, green: 58/255, blue: 237/255, alpha: 1)
        let x = Self.pad + 3 * (Self.unitW + Self.gap)
        let c = CGPoint(x: x + Self.ring / 2, y: midY)
        let downHit = shown[3] >= redline
        ctx.saveGState()
        if downHit { ctx.setShadow(offset: .zero, blur: CGFloat(2 + pulse * 6), color: Self.red.cgColor) }
        arc(ctx, c, from: 0, to: 100, trackC, round: false)
        arc(ctx, c, from: redline, to: 100, Self.red.withAlphaComponent(0.55), round: false)
        arc(ctx, c, from: 0, to: max(shown[3], 1), downHit ? Self.red : downC, round: true)
        ctx.restoreGState()
        arc(ctx, c, from: 0, to: 100, trackC, round: false, r: 4.6, w: 1.6)
        arc(ctx, c, from: 0, to: max(shown[4], 1), upC, round: true, r: 4.6, w: 1.6)
        let tx = x + Self.ring + Self.inner
        let down = NSMutableAttributedString(string: "↓", attributes: [.font: Self.netFont, .foregroundColor: downC])
        down.append(NSAttributedString(string: downText, attributes: [
            .font: Self.netFont, .foregroundColor: downHit ? redText : downC]))
        let textRight = tx + Self.netTextW
        down.draw(at: NSPoint(x: textRight - down.size().width, y: midY - 10))
        let up = NSMutableAttributedString(string: "↑", attributes: [.font: Self.netFont, .foregroundColor: upC])
        up.append(NSAttributedString(string: upText, attributes: [.font: Self.netFont, .foregroundColor: upC]))
        up.draw(at: NSPoint(x: textRight - up.size().width, y: midY - 0.5))

        // Subtle divider on the right edge, toward the next menu bar item.
        let dx = bounds.width - 0.75
        ctx.setStrokeColor((dark ? gray(1, 0.22) : gray(0, 0.2)).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: dx, y: midY - 6))
        ctx.addLine(to: CGPoint(x: dx, y: midY + 6))
        ctx.strokePath()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    var item: NSStatusItem!
    var menu: NSMenu!
    lazy var panel = ProcessPanel(metrics: metrics)
    lazy var popover: NSPopover = {
        let p = NSPopover()
        p.behavior = .transient
        p.appearance = NSAppearance(named: .darkAqua)
        p.animates = true
        p.contentViewController = panel
        p.delegate = self
        return p
    }()
    let gauge = GaugeView(frame: .zero)
    let metrics = Metrics()
    var sampleTimer: Timer?
    var animTimer: Timer?
    var testUntil = Date.distantPast
    let redlineChoices: [Double] = [75, 80, 85, 90, 95]
    let detail = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let speedItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let runSpeed = NSMenuItem(title: "Run speed test (uses data)", action: #selector(runSpeedTest), keyEquivalent: "")
    var speedRunning = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let saved = UserDefaults.standard.double(forKey: "redline")
        gauge.redline = saved > 0 ? saved : 90

        item = NSStatusBar.system.statusItem(withLength: GaugeView.width)
        if let b = item.button {
            gauge.frame = b.bounds
            gauge.autoresizingMask = [.width, .height]
            b.addSubview(gauge)
            // Left-click a gauge -> what's eating it. Right-click or the network gauge -> settings menu.
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        menu = buildMenu()

        _ = metrics.cpu(); _ = metrics.net() // prime the deltas
        sample()
        sampleTimer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(sampleTimer!, forMode: .common)
    }

    @objc func statusClicked() {
        guard let b = item.button, let event = NSApp.currentEvent else { return }
        let isMenuClick = event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        // event.locationInWindow is offset for status items on macOS 27; use the real cursor position.
        guard let win = b.window else { return }
        let x = b.convert(win.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil).x
        let unit = GaugeView.unitW + GaugeView.gap
        let idx = Int(floor((x - GaugeView.pad + GaugeView.gap / 2) / unit))
        guard !isMenuClick, (0...2).contains(idx), let cat = Category(rawValue: idx) else {
            popover.performClose(nil)
            item.menu = menu
            b.performClick(nil)
            item.menu = nil
            return
        }
        if popover.isShown {
            if panel.category == cat { popover.performClose(nil) } else { panel.show(cat) }
            return
        }
        let anchor = NSRect(x: GaugeView.pad + CGFloat(idx) * unit, y: 0, width: GaugeView.ring, height: b.bounds.height)
        _ = panel.view
        panel.show(cat)
        popover.show(relativeTo: anchor, of: b, preferredEdge: .minY)
        panel.start()
    }

    func popoverDidClose(_ notification: Notification) { panel.stopTimer() }

    func sample() {
        let n = metrics.net()
        let capD = SpeedStore.down > 0 ? SpeedStore.down : 125_000_000
        let capU = SpeedStore.up > 0 ? SpeedStore.up : 125_000_000
        var vals = [metrics.cpu(), metrics.ram(), metrics.ssd(),
                    netPercent(n.down, cap: capD), netPercent(n.up, cap: capU)]
        if Date() < testUntil { vals[0] = 100 }
        gauge.downText = speedText(n.down)
        gauge.upText = speedText(n.up)
        gauge.setTarget(vals)
        detail.title = String(format: "CPU %.0f%%   RAM %.0f%%   SSD %.0f%%   ", vals[0], vals[1], vals[2])
            + "↓ \(speedText(n.down))/s   ↑ \(speedText(n.up))/s"
        startAnimating()
    }

    func startAnimating() {
        guard animTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] t in
            guard let s = self else { t.invalidate(); return }
            if !s.gauge.step() { t.invalidate(); s.animTimer = nil }
        }
        RunLoop.main.add(t, forMode: .common)
        animTimer = t
    }

    func buildMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        detail.isEnabled = false
        m.addItem(detail)
        m.addItem(.separator())
        let red = NSMenuItem(title: "Redline", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for r in redlineChoices {
            let it = NSMenuItem(title: "\(Int(r))%", action: #selector(setRedline(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = r
            sub.addItem(it)
        }
        red.submenu = sub
        m.addItem(red)
        let test = NSMenuItem(title: "Test the limiter", action: #selector(testLimiter), keyEquivalent: "")
        test.target = self
        m.addItem(test)
        speedItem.isEnabled = false
        speedItem.title = SpeedStore.summary
        m.addItem(speedItem)
        runSpeed.target = self
        m.addItem(runSpeed)
        m.addItem(.separator())
        let am = NSMenuItem(title: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        am.target = self
        m.addItem(am)
        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        m.addItem(login)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit RevGauge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return m
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.items.first(where: { $0.title == "Launch at login" })?.state =
            LoginAgent.isOn ? .on : .off
        for it in menu.items.first(where: { $0.title == "Redline" })?.submenu?.items ?? [] {
            it.state = (it.representedObject as? Double) == gauge.redline ? .on : .off
        }
    }

    @objc func setRedline(_ sender: NSMenuItem) {
        guard let r = sender.representedObject as? Double else { return }
        gauge.redline = r
        UserDefaults.standard.set(r, forKey: "redline")
        startAnimating()
    }

    @objc func toggleLogin(_ sender: NSMenuItem) {
        if LoginAgent.isOn { LoginAgent.off() } else { LoginAgent.on() }
    }

    @objc func runSpeedTest() {
        guard !speedRunning else { return }
        speedRunning = true
        runSpeed.title = "Speed test running… (about 20s)"
        runSpeed.isEnabled = false
        DispatchQueue.global(qos: .utility).async {
            let r = runNetworkQuality()
            DispatchQueue.main.async {
                if let r { SpeedStore.save(r); self.speedItem.title = SpeedStore.summary }
                else { self.speedItem.title = "Internet speed: test failed (offline?)" }
                self.runSpeed.title = "Run speed test (uses data)"
                self.runSpeed.isEnabled = true
                self.speedRunning = false
            }
        }
    }

    @objc func testLimiter() {
        testUntil = Date().addingTimeInterval(3)
        sample()
    }

    @objc func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }
}

// MARK: - Snapshot mode (renders a test PNG instead of running)

func snapshot(to dir: String) {
    let w = GaugeView.width, h: CGFloat = 22, scale: CGFloat = 6
    let looks: [(NSAppearance.Name, NSColor, String)] = [
        (.darkAqua, NSColor(srgbRed: 0.165, green: 0.176, blue: 0.2, alpha: 1), "dark"),
        (.aqua, NSColor(srgbRed: 0.93, green: 0.93, blue: 0.93, alpha: 1), "light"),
    ]
    for (name, bg, tag) in looks {
        let v = GaugeView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        v.appearance = NSAppearance(named: name)
        v.shown = [34, 71, 96, netPercent(3_200_000), netPercent(15_000)]; v.target = v.shown; v.phase = .pi / 2
        v.downText = speedText(3_200_000); v.upText = speedText(15_000)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        let g = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = g
        NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
            bg.setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
            g.cgContext.translateBy(x: 0, y: h)
            g.cgContext.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: g.cgContext, flipped: true)
            v.draw(v.bounds)
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/snapshot-\(tag).png"))
    }
}

let args = CommandLine.arguments
if args.contains("--speedtest") {
    if let r = runNetworkQuality() { SpeedStore.save(r); print(SpeedStore.summary) } else { print("speed test failed") }
    exit(0)
}
if args.contains("--login-on") {
    LoginAgent.on()
    print("launch at login: \(LoginAgent.isOn)")
    exit(0)
}
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    snapshot(to: args[i + 1])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
