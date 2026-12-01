import Cocoa
import CryptoKit
import Network
import Security
import ServiceManagement
import UserNotifications



// MARK: - Models

struct Device: Codable {
    var id: String
    var name: String
    var host: String
    var pin: String?
}

struct Settings: Codable {
    var devices: [Device]?
    var selected: String?
    var showIcon: Bool?
    var showPercent: Bool?
    var showTime: Bool?
    var devMode: Bool?
}

struct HMSCode {
    var attr: UInt32
    var code: UInt32

    var dashed: String {
        String(format: "%04X-%04X-%04X-%04X", attr >> 16, attr & 0xFFFF, code >> 16, code & 0xFFFF)
    }

    var module: String {
        switch attr >> 24 {
        case 0x03: return "Motion controller"
        case 0x05: return "Main board"
        case 0x07: return "AMS"
        case 0x08: return "Tool head"
        case 0x0C: return "Micro LiDAR"
        default: return "Printer"
        }
    }
}

struct Printer {
    var state = "UNKNOWN"
    var percent: Int?
    var remainingMin: Int?
    var job: String?
    var layer: Int?
    var totalLayers: Int?
    var nozzle: Double?
    var nozzleTarget: Double?
    var bed: Double?
    var bedTarget: Double?
    var error: Int?
    var hms: [HMSCode] = []
    var lastSeen: Date?

    static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    mutating func merge(_ p: [String: Any]) {
        if let s = p["gcode_state"] as? String, !s.isEmpty { state = s }
        if let v = Printer.num(p["mc_percent"]) { percent = Int(v) }
        if let v = Printer.num(p["mc_remaining_time"]) { remainingMin = Int(v) }
        if let s = p["subtask_name"] as? String, !s.isEmpty { job = s }
        else if job == nil, let s = p["gcode_file"] as? String, !s.isEmpty { job = s }
        if let v = Printer.num(p["layer_num"]) { layer = Int(v) }
        if let v = Printer.num(p["total_layer_num"]) { totalLayers = Int(v) }
        if let v = Printer.num(p["nozzle_temper"]) { nozzle = v }
        if let v = Printer.num(p["nozzle_target_temper"]) { nozzleTarget = v }
        if let v = Printer.num(p["bed_temper"]) { bed = v }
        if let v = Printer.num(p["bed_target_temper"]) { bedTarget = v }
        if let v = Printer.num(p["print_error"]) { error = Int(v) }
        if let arr = p["hms"] as? [[String: Any]] {
            hms = arr.compactMap { d in
                guard let a = Printer.num(d["attr"]), let c = Printer.num(d["code"]), a >= 0, c >= 0 else { return nil }
                return HMSCode(attr: UInt32(a), code: UInt32(c))
            }
        }
    }

    static func errDash(_ e: Int) -> String {
        String(format: "%04X-%04X", (e >> 16) & 0xFFFF, e & 0xFFFF)
    }

    var errorKeys: [String] {
        var k = hms.map { $0.dashed }
        if let e = error, e != 0 { k.append(Printer.errDash(e)) }
        return k
    }

    var firstErrorCode: String? {
        if let e = error, e != 0 { return Printer.errDash(e) }
        return hms.first?.dashed
    }

    var errorLine: String? {
        var parts: [String] = []
        if let e = error, e != 0 { parts.append("Error \(Printer.errDash(e))") }
        for h in hms.prefix(2) { parts.append("\(h.module) \(h.dashed)") }
        if hms.count > 2 { parts.append("+\(hms.count - 2) more") }
        return parts.isEmpty ? nil : "⚠︎ " + parts.joined(separator: "  ·  ")
    }

    var isActive: Bool { ["RUNNING", "PAUSE", "PREPARE", "SLICING"].contains(state) }

    var stateLabel: String {
        switch state {
        case "RUNNING": return "Printing"
        case "PAUSE": return "Paused"
        case "FINISH": return "Finished"
        case "FAILED": return "Failed"
        case "IDLE": return "Idle"
        case "PREPARE": return "Preparing"
        case "SLICING": return "Slicing"
        case "INIT": return "Starting"
        default: return "Waiting for data…"
        }
    }
}

func fmtMinutes(_ m: Int) -> String {
    m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

// MARK: - Persistence

final class Store {
    let url: URL
    var s: Settings

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PrintPeek")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("settings.json")
        if let d = try? Data(contentsOf: url), let x = try? JSONDecoder().decode(Settings.self, from: d) {
            s = x
        } else {
            s = Settings()
        }
    }

    func save() {
        let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
        if let d = try? enc.encode(s) { try? d.write(to: url) }
    }
}

// MARK: - Keychain

enum Keychain {
    static let service = "PrintPeek"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func set(_ value: String, account: String) {
        SecItemDelete(base(account) as CFDictionary)
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    static func get(account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }
}

// MARK: - Debug log

enum DebugLog {
    static let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PrintPeek/debug.log")
    }()
    private static let q = DispatchQueue(label: "printpeek.log")

    static func reset() {
        q.async { try? Data().write(to: url) }
    }

    static func write(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        q.async {
            if let a = try? FileManager.default.attributesOfItem(atPath: url.path),
               let n = a[.size] as? Int, n > 400_000 { try? Data().write(to: url) }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    static func read() -> String {
        q.sync { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    }
}

// MARK: - Minimal MQTT client

final class MQTT {
    enum Event {
        case connected
        case refused(Int)           // CONNACK return code (4/5 = bad access code)
        case disconnected(String)
        case stage(String)
    }

    let host: String
    let port: UInt16
    let username: String
    let password: String
    let topics: [String]
    let pinned: String?
    var onPin: ((String) -> Void)?
    private var mismatch = false
    private var acked = false
    private var stage = "starting"
    let clientId = "printpeek-" + String(UInt32.random(in: 0...UInt32.max), radix: 16)

    var onEvent: ((Event) -> Void)?
    var onMessage: ((String, Data) -> Void)?

    private let q = DispatchQueue(label: "printpeek.mqtt")
    private var conn: NWConnection?
    private var buf: [UInt8] = []
    private var ping: DispatchSourceTimer?
    private var nextID: UInt16 = 1

    init(host: String, port: UInt16, username: String, password: String, topics: [String], pinned: String?) {
        self.pinned = pinned
        self.host = host; self.port = port
        self.username = username; self.password = password
        self.topics = topics
    }

    func start() {
        q.async { [weak self] in
            guard let self = self, self.conn == nil else { return }
            // Self-signed certificate: pin its fingerprint on first connect and require it afterwards.
            let tls = NWProtocolTLS.Options()
            let expected = self.pinned
            self.mismatch = false
            self.acked = false
            self.stage = "connecting"
            DebugLog.write("start \(self.host):\(self.port), pinned=\(self.pinned != nil)")
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, trust, complete in
                let t = sec_trust_copy_ref(trust).takeRetainedValue()
                guard let chain = SecTrustCopyCertificateChain(t) as? [SecCertificate],
                      let leaf = chain.first else { complete(false); return }
                let fp = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
                    .map { String(format: "%02x", $0) }.joined()
                DebugLog.write("TLS certificate received, sha256=\(fp.prefix(16))…, \(expected == nil ? "first connection, will pin" : (fp == expected ? "matches pin" : "DOES NOT match pin"))")
                if let e = expected {
                    if fp == e { complete(true) } else { self?.mismatch = true; complete(false) }
                } else {
                    complete(true)
                    DispatchQueue.main.async { self?.onPin?(fp) }
                }
            }, self.q)
            let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            let c = NWConnection(host: NWEndpoint.Host(self.host),
                                 port: NWEndpoint.Port(rawValue: self.port)!,
                                 using: params)
            self.conn = c
            c.stateUpdateHandler = { [weak self] state in
                guard let self = self, self.conn === c else { return }
                DebugLog.write("connection state: \(state)")
                switch state {
                case .preparing:
                    self.stage = "connecting"
                    DispatchQueue.main.async { self.onEvent?(.stage("Connecting to \(self.host)…")) }
                case .ready:
                    self.stage = "logging in"
                    DispatchQueue.main.async { self.onEvent?(.stage("Connected, logging in…")) }
                    self.sendConnect(); self.receive(c)
                case .failed(let e): self.close(.disconnected(self.mismatch ? "certificate changed" : e.localizedDescription))
                case .waiting(let e): self.close(.disconnected(self.mismatch ? "certificate changed" : e.localizedDescription))
                default: break
                }
            }
            c.start(queue: self.q)
            self.q.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self = self, self.conn === c, !self.acked else { return }
                let why = self.stage == "logging in"
                    ? "no response after 12 s: the secure connection worked but the printer ignored the login"
                    : "no response after 12 s: the secure connection never finished"
                self.close(.disconnected(why))
            }
        }
    }

    func stop() {
        q.async { self.close(nil) }
    }

    func publish(topic: String, payload: Data) {
        q.async {
            self.send(self.packet(0x30, Self.str(topic) + [UInt8](payload)))
        }
    }

    private static func str(_ s: String) -> [UInt8] {
        let u = Array(s.utf8)
        return [UInt8(u.count >> 8), UInt8(u.count & 0xFF)] + u
    }

    private static func lengthBytes(_ n: Int) -> [UInt8] {
        var n = n
        var out: [UInt8] = []
        repeat {
            var d = UInt8(n % 128)
            n /= 128
            if n > 0 { d |= 0x80 }
            out.append(d)
        } while n > 0
        return out
    }

    private func packet(_ header: UInt8, _ body: [UInt8]) -> [UInt8] {
        [header] + Self.lengthBytes(body.count) + body
    }

    private func send(_ bytes: [UInt8]) {
        conn?.send(content: Data(bytes), completion: .contentProcessed({ [weak self] err in
            if err != nil { self?.close(.disconnected("Send failed")) }
        }))
    }

    private func sendConnect() {
        // protocol "MQTT" v4, flags: username + password + clean session, keepalive 60 s
        let body = Self.str("MQTT") + [4, 0xC2, 0, 60]
            + Self.str(clientId) + Self.str(username) + Self.str(password)
        send(packet(0x10, body))
        DebugLog.write("sent CONNECT (\(body.count) bytes) as user \(username)")
    }

    private func subscribeAll() {
        var body: [UInt8] = [UInt8(nextID >> 8), UInt8(nextID & 0xFF)]
        nextID &+= 1
        for t in topics { body += Self.str(t) + [0] }   // QoS 0
        send(packet(0x82, body))
    }

    private func startPing() {
        ping?.cancel()
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 30, repeating: 30)
        t.setEventHandler { [weak self] in self?.send([0xC0, 0x00]) }
        t.resume()
        ping = t
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self = self, self.conn === c else { return }
            if let d = data, !d.isEmpty {
                DebugLog.write("received \(d.count) bytes: " + d.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " "))
                self.buf.append(contentsOf: d); self.drain()
            }
            if err != nil || done { self.close(.disconnected("Disconnected")); return }
            self.receive(c)
        }
    }

    private func drain() {
        while buf.count >= 2 {
            var len = 0, mult = 1, i = 1
            var complete = false
            while i < buf.count && i <= 4 {
                let b = Int(buf[i])
                len += (b & 0x7F) * mult
                mult *= 128
                i += 1
                if b & 0x80 == 0 { complete = true; break }
            }
            if !complete {
                if i > 4 { close(.disconnected("Protocol error")) }
                return
            }
            guard buf.count >= i + len else { return }
            let b0 = buf[0]
            let body = Array(buf[i ..< i + len])
            buf.removeFirst(i + len)
            handle(type: b0 >> 4, flags: b0 & 0x0F, body: body)
            if conn == nil { return }
        }
    }

    private func handle(type: UInt8, flags: UInt8, body: [UInt8]) {
        switch type {
        case 2: // CONNACK
            let rc = body.count >= 2 ? Int(body[1]) : 255
            DebugLog.write("CONNACK return code \(rc)")
            if rc == 0 {
                acked = true
                subscribeAll()
                startPing()
                DispatchQueue.main.async { self.onEvent?(.connected) }
            } else {
                close(.refused(rc))
            }
        case 3: // PUBLISH
            guard body.count >= 2 else { return }
            let tl = Int(body[0]) << 8 | Int(body[1])
            guard body.count >= 2 + tl else { return }
            let topic = String(decoding: body[2 ..< 2 + tl], as: UTF8.self)
            var p = 2 + tl
            let qos = (flags >> 1) & 3
            if qos > 0 {
                guard body.count >= p + 2 else { return }
                let id = Array(body[p ..< p + 2])
                p += 2
                if qos == 1 { send([0x40, 0x02] + id) }   // PUBACK
            }
            let payload = Data(body[p...])
            DispatchQueue.main.async { self.onMessage?(topic, payload) }
        default:
            break   // SUBACK, PINGRESP: nothing to do
        }
    }

    private func close(_ ev: Event?) {
        let wasOpen = conn != nil
        DebugLog.write("closing: \(String(describing: ev))")
        ping?.cancel(); ping = nil
        conn?.cancel(); conn = nil
        buf.removeAll()
        if wasOpen, let ev = ev {
            DispatchQueue.main.async { self.onEvent?(ev) }
        }
    }
}

// MARK: - Local Network permission
// Browsing for a Bonjour service (declared in Info.plist) makes macOS show the Local Network prompt.

final class LocalNetworkCheck {
    private var browser: NWBrowser?

    func run(granted: @escaping () -> Void, denied: @escaping () -> Void) {
        stop()
        let b = NWBrowser(for: .bonjour(type: "_printpeek._tcp", domain: nil), using: .tcp)
        browser = b
        var done = false
        b.stateUpdateHandler = { [weak self] st in
            DispatchQueue.main.async {
                guard !done else { return }
                switch st {
                case .ready:
                    DebugLog.write("Local Network check: allowed")
                    done = true; self?.stop(); granted()
                case .waiting(let e):
                    // A refusal appears as DNS error -65570; otherwise keep waiting, the prompt may be showing.
                    if case .dns(let code) = e, code == -65570 {
                        DebugLog.write("Local Network check: DENIED (-65570)")
                        done = true; self?.stop(); denied()
                    } else {
                        DebugLog.write("Local Network check: waiting (\(e))")
                    }
                case .failed(let e):
                    DebugLog.write("Local Network check: failed (\(e))")
                    done = true; self?.stop(); denied()
                default:
                    break
                }
            }
        }
        b.browseResultsChangedHandler = { _, _ in }
        b.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard !done else { return }
            DebugLog.write("Local Network check: no clear answer after 8 s, continuing")
            done = true; self?.stop(); granted()
        }
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    let lan = LocalNetworkCheck()
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    var clients: [String: MQTT] = [:]
    var links: [String: String] = [:]
    var backoffs: [String: Double] = [:]
    var retries: [String: DispatchWorkItem] = [:]
    var printers: [String: Printer] = [:]
    var devLogged: [String: Int] = [:]
    var staleTimer: Timer?
    var pushTimer: Timer?

    var rows: [String: [NSMenuItem]] = [:]

    let barIcon: NSImage? = {
        if let url = Bundle.main.url(forResource: "MenuIcon", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            img.size = NSSize(width: 18, height: 18)
            img.isTemplate = true
            return img
        }
        return NSImage(systemSymbolName: "printer", accessibilityDescription: "Print status")
    }()

    var devices: [Device] { store.s.devices ?? [] }
    var showIcon: Bool { store.s.showIcon ?? true }
    var showPercent: Bool { store.s.showPercent ?? true }
    var showTime: Bool { store.s.showTime ?? true }
    var devMode: Bool { store.s.devMode ?? false }
    var selectedID: String? {
        if let s = store.s.selected, devices.contains(where: { $0.id == s }) { return s }
        return devices.first?.id
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        DebugLog.reset()
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        rebuild()

        // Request Local Network access first (shows the Allow prompt), then connect.
        NSApp.activate(ignoringOtherApps: true)
        lan.run(granted: { [weak self] in
            guard let self = self else { return }
            self.connectAll()
            if self.devices.isEmpty { self.addPrinter() }
        }, denied: { [weak self] in
            self?.localNetworkDenied()
        })

        staleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.updateUI() }
        pushTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.requestFullStatus() }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc func didWake() {
        for d in devices { backoffs[d.id] = 5 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.connectAll() }
    }

    func disconnect(_ id: String) {
        retries[id]?.cancel(); retries[id] = nil
        clients[id]?.stop()
        clients[id] = nil
    }

    func connectAll() {
        for d in devices { connect(d) }
        updateUI()
    }

    func connect(_ d: Device) {
        disconnect(d.id)
        guard let code = Keychain.get(account: "code-\(d.id)"), !code.isEmpty else {
            links[d.id] = "Access code missing, re-add this printer"
            return
        }
        let m = MQTT(host: d.host, port: 8883, username: "bblp", password: code,
                     topics: ["device/\(d.id)/report"], pinned: d.pin)
        m.onPin = { [weak self, weak m] fp in
            guard let self = self, let m = m, m === self.clients[d.id] else { return }
            if let i = self.store.s.devices?.firstIndex(where: { $0.id == d.id }) {
                self.store.s.devices?[i].pin = fp
                self.store.save()
            }
        }
        m.onEvent = { [weak self, weak m] ev in
            guard let self = self, let m = m, m === self.clients[d.id] else { return }
            self.handle(ev, for: d)
        }
        m.onMessage = { [weak self, weak m] topic, data in
            guard let self = self, let m = m, m === self.clients[d.id] else { return }
            self.received(topic, data)
        }
        clients[d.id] = m
        links[d.id] = "Connecting…"
        m.start()
    }

    func handle(_ ev: MQTT.Event, for d: Device) {
        switch ev {
        case .connected:
            backoffs[d.id] = 5
            links[d.id] = "Connected"
            request(d)
        case .refused(let code):
            clients[d.id] = nil
            if code == 4 || code == 5 {
                links[d.id] = "Wrong access code"
            } else {
                links[d.id] = "Printer refused the connection (\(code))"
                scheduleRetry(d)
            }
        case .stage(let text):
            if links[d.id] != "Connected" { links[d.id] = text }
        case .disconnected(let why):
            if why == "certificate changed" {
                // Don't keep retrying: this could be a different device, or the printer was reset.
                clients[d.id] = nil
                links[d.id] = "Printer's certificate changed. Remove and re-add it if you trust it"
            } else {
                links[d.id] = "Can't reach \(d.host) (\(why))"
                scheduleRetry(d)
            }
        }
        updateUI()
    }

    func scheduleRetry(_ d: Device) {
        retries[d.id]?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.connect(d) }
        retries[d.id] = w
        let b = backoffs[d.id] ?? 5
        DispatchQueue.main.asyncAfter(deadline: .now() + b, execute: w)
        backoffs[d.id] = min(b * 2, 120)
    }

    /// Some printers only send changes, so ask for a full status dump.
    func request(_ d: Device) {
        guard links[d.id] == "Connected", let m = clients[d.id] else { return }
        let payload = Data(#"{"pushing":{"sequence_id":"0","command":"pushall"}}"#.utf8)
        m.publish(topic: "device/\(d.id)/request", payload: payload)
    }

    func requestFullStatus() {
        for d in devices { request(d) }
    }

    func received(_ topic: String, _ data: Data) {
        let parts = topic.split(separator: "/")
        guard parts.count == 3, parts[0] == "device", parts[2] == "report",
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let p = j["print"] as? [String: Any] else { return }
        let id = String(parts[1])
        if devMode, (devLogged[id] ?? 0) < 25 {
            devLogged[id, default: 0] += 1
            DebugLog.write("dev: report \(id): " + String(decoding: data.prefix(1500), as: UTF8.self))
        }
        let old = printers[id]
        var pr = old ?? Printer()
        pr.merge(p)
        pr.lastSeen = Date()
        printers[id] = pr

        // Notify on new alerts, but not for the first message so existing ones don't pop up at launch.
        if let old = old {
            let name = devices.first(where: { $0.id == id })?.name ?? id
            let fresh = Set(pr.errorKeys).subtracting(old.errorKeys)
            if !fresh.isEmpty {
                var body = pr.errorLine ?? fresh.sorted().joined(separator: ", ")
                body = body.replacingOccurrences(of: "⚠︎ ", with: "")
                notify("\(name) needs attention", body + ". Open PrintPeek's menu to look the code up on Bambu's wiki.")
            } else if old.state != "FAILED" && pr.state == "FAILED" {
                notify("\(name): print failed", pr.job ?? "")
            }
        }
        updateUI()
    }

    func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    @objc func openError(_ s: NSMenuItem) {
        if let code = s.representedObject as? String {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
        }
        if let url = URL(string: "https://wiki.bambulab.com/en/hms/home") { NSWorkspace.shared.open(url) }
    }

    func showError(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    @objc func addPrinter() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Add a printer"
        alert.informativeText = "On the printer's screen, open Settings → Network (or WLAN) for the IP address and access code. The serial number is under Settings → Device."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")

        func field(_ y: CGFloat, _ placeholder: String, secure: Bool = false) -> NSTextField {
            let f: NSTextField = secure
                ? NSSecureTextField(frame: NSRect(x: 0, y: y, width: 280, height: 24))
                : NSTextField(frame: NSRect(x: 0, y: y, width: 280, height: 24))
            f.placeholderString = placeholder
            return f
        }
        let name = field(90, "Name (e.g. A1 Mini)")
        let host = field(60, "IP address (e.g. 192.168.1.50)")
        let serial = field(30, "Serial number")
        let code = field(0, "Access code", secure: true)
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 114))
        for f in [name, host, serial, code] { v.addSubview(f) }
        alert.accessoryView = v
        alert.window.initialFirstResponder = name

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let h = host.stringValue.trimmingCharacters(in: .whitespaces)
        let sn = serial.stringValue.trimmingCharacters(in: .whitespaces)
        let ac = code.stringValue.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, !sn.isEmpty, !ac.isEmpty else {
            showError("Missing details", "IP address, serial number and access code are all required.")
            return
        }
        let nm = name.stringValue.trimmingCharacters(in: .whitespaces)
        let d = Device(id: sn, name: nm.isEmpty ? sn : nm, host: h)

        var list = devices.filter { $0.id != sn }
        list.append(d)
        store.s.devices = list
        if store.s.selected == nil { store.s.selected = sn }
        store.save()
        Keychain.set(ac, account: "code-\(sn)")
        backoffs[sn] = 5
        rebuild()
        connect(d)
        updateUI()
    }

    @objc func removePrinter(_ s: NSMenuItem) {
        guard s.tag < devices.count else { return }
        let d = devices[s.tag]
        disconnect(d.id)
        Keychain.delete(account: "code-\(d.id)")
        printers[d.id] = nil
        links[d.id] = nil
        store.s.devices = devices.filter { $0.id != d.id }
        if store.s.selected == d.id { store.s.selected = nil }
        store.save()
        rebuild()
    }

    func barText(for p: Printer?) -> String {
        guard !devices.isEmpty else { return "Add printer" }
        guard let p = p else { return "" }
        let stale = p.lastSeen.map { Date().timeIntervalSince($0) > 180 } ?? false
        switch p.state {
        case "RUNNING":
            var parts: [String] = []
            if showPercent, let pc = p.percent { parts.append("\(pc)%") }
            if showTime, let r = p.remainingMin { parts.append(fmtMinutes(r)) }
            let t = parts.joined(separator: " · ")
            return (stale && !t.isEmpty) ? "⚠︎ " + t : t
        case "PAUSE": return (p.errorLine != nil ? "⚠︎ " : "") + "Paused" + (p.percent.map { " \($0)%" } ?? "")
        case "PREPARE", "SLICING", "INIT": return "Preparing"
        case "FINISH": return "Done"
        case "FAILED": return "Failed"
        case "IDLE": return "Idle"
        default: return ""
        }
    }

    func updateUI() {
        let sel = selectedID.flatMap { printers[$0] }
        let text = barText(for: sel)
        let iconOn = showIcon || text.isEmpty
        statusItem.button?.image = iconOn ? barIcon : nil
        statusItem.button?.title = (iconOn && !text.isEmpty) ? " " + text : text

        for d in devices {
            guard let r = rows[d.id], r.count == 6 else { continue }
            let p = printers[d.id]
            let link = links[d.id] ?? "Connecting…"
            r[0].title = link == "Connected"
                ? "\(d.name): \(p?.stateLabel ?? "Waiting for data…")"
                : "\(d.name): \(link)"
            r[0].state = (d.id == selectedID) ? .on : .off

            let showJob = (p?.job != nil) && (p?.isActive == true || p?.state == "FINISH" || p?.state == "FAILED")
            r[1].isHidden = !showJob
            r[1].title = "Job: \(p?.job ?? "—")"

            r[2].isHidden = !(p?.isActive ?? false)
            var prog = "Progress: \(p?.percent.map { "\($0)%" } ?? "—")"
            if let l = p?.layer, let t = p?.totalLayers, t > 0 { prog += "  (layer \(l)/\(t))" }
            r[2].title = prog

            r[3].isHidden = !(p?.isActive ?? false) || p?.remainingMin == nil
            if let m = p?.remainingMin {
                let eta = Date().addingTimeInterval(Double(m) * 60)
                let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short
                r[3].title = "Time left: \(fmtMinutes(m))  (done ≈ \(f.string(from: eta)))"
            }

            r[4].isHidden = p?.nozzle == nil && p?.bed == nil
            func t(_ a: Double?, _ b: Double?) -> String {
                guard let a = a else { return "—" }
                if let b = b, b > 0 { return "\(Int(a.rounded()))° / \(Int(b.rounded()))°" }
                return "\(Int(a.rounded()))°"
            }
            r[5].isHidden = p?.errorLine == nil
            r[5].title = p?.errorLine ?? ""
            r[5].representedObject = p?.firstErrorCode
            r[4].title = "Nozzle \(t(p?.nozzle, p?.nozzleTarget))   Bed \(t(p?.bed, p?.bedTarget))"
        }
    }

    func statusLines() -> [String] {
        var out: [String] = []
        for d in devices {
            let p = printers[d.id]
            var l = "\(d.name): \(p?.stateLabel ?? links[d.id] ?? "no data")"
            if let p = p, p.isActive {
                if let pc = p.percent { l += ", \(pc)%" }
                if let m = p.remainingMin { l += ", \(fmtMinutes(m)) left" }
                if let j = p.job { l += ", \(j)" }
            }
            if let el = p?.errorLine { l += ", " + el }
            out.append(l)
        }
        return out
    }

    func menuWillOpen(_ menu: NSMenu) { updateUI() }

    func rebuild() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        rows = [:]

        for (i, d) in devices.enumerated() {
            let title = NSMenuItem(title: d.name, action: #selector(selectPrinter(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
            title.target = self
            title.tag = i
            menu.addItem(title)
            var items = [title]
            for n in 0..<5 {
                let it = NSMenuItem(title: "", action: n == 4 ? #selector(openError(_:)) : nil, keyEquivalent: "")
                it.target = self
                it.isEnabled = (n == 4)
                it.indentationLevel = 1
                items.append(it)
                menu.addItem(it)
            }
            rows[d.id] = items
            menu.addItem(.separator())
        }

        let add = NSMenuItem(title: "Add Printer…", action: #selector(addPrinter), keyEquivalent: "n")
        add.target = self
        menu.addItem(add)

        if !devices.isEmpty {
            let rem = NSMenuItem(title: "Remove Printer", action: nil, keyEquivalent: "")
            let rsub = NSMenu()
            for (i, d) in devices.enumerated() {
                let it = NSMenuItem(title: d.name, action: #selector(removePrinter(_:)), keyEquivalent: "")
                it.target = self; it.tag = i
                rsub.addItem(it)
            }
            rem.submenu = rsub
            menu.addItem(rem)
            menu.addItem(.separator())

            let ref = NSMenuItem(title: "Refresh", action: #selector(refreshAll), keyEquivalent: "r")
            ref.target = self
            menu.addItem(ref)
            let copy = NSMenuItem(title: "Copy status", action: #selector(copyStatus), keyEquivalent: "")
            copy.target = self
            menu.addItem(copy)
            let ln = NSMenuItem(title: "Local Network Settings…", action: #selector(openLocalNetworkSettings), keyEquivalent: "")
            ln.target = self
            menu.addItem(ln)
        }
        menu.addItem(.separator())

        let disp = NSMenuItem(title: "Menu Bar Shows", action: nil, keyEquivalent: "")
        let dsub = NSMenu()
        for (tag, title, on) in [(0, "Printer icon", showIcon), (1, "Progress %", showPercent), (2, "Time left", showTime)] {
            let it = NSMenuItem(title: title, action: #selector(toggleDisplay(_:)), keyEquivalent: "")
            it.target = self; it.tag = tag
            it.state = on ? .on : .off
            dsub.addItem(it)
        }
        disp.submenu = dsub
        menu.addItem(disp)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let diag = NSMenuItem(title: "Copy Diagnostic Report…", action: #selector(copyDiagnostics), keyEquivalent: "d")
        diag.target = self
        menu.addItem(diag)
        let dev = NSMenuItem(title: "Extra Logging", action: #selector(toggleDevMode), keyEquivalent: "")
        dev.target = self
        dev.state = devMode ? .on : .off
        menu.addItem(dev)
        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem.menu = menu
        updateUI()
    }

    @objc func selectPrinter(_ s: NSMenuItem) {
        guard s.tag < devices.count else { return }
        store.s.selected = devices[s.tag].id
        store.save()
        updateUI()
    }

    func localNetworkDenied() {
        for d in devices { links[d.id] = "Local Network access is off for PrintPeek" }
        updateUI()
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "PrintPeek needs Local Network access"
        a.informativeText = "macOS is blocking PrintPeek from reaching your printer. Switch PrintPeek on under System Settings → Privacy & Security → Local Network, then choose Refresh in the PrintPeek menu."
        a.addButton(withTitle: "Open Settings")
        a.addButton(withTitle: "Not Now")
        if a.runModal() == .alertFirstButtonReturn { openLocalNetworkSettings() }
    }

    @objc func toggleDevMode() {
        store.s.devMode = !devMode
        store.save()
        devLogged = [:]
        DebugLog.write("Extra logging \(devMode ? "ON" : "OFF")")
        rebuild()
    }

    func macModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var m = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &m, &size, nil, 0)
        return String(cString: m)
    }

    func tcpProbe(host: String, completion: @escaping (String) -> Void) {
        let start = Date()
        let c = NWConnection(host: NWEndpoint.Host(host), port: 8883, using: .tcp)
        var finished = false
        func finish(_ msg: String) {
            guard !finished else { return }
            finished = true
            c.cancel()
            completion(msg)
        }
        c.stateUpdateHandler = { st in
            DispatchQueue.main.async {
                switch st {
                case .ready:
                    finish(String(format: "TCP to %@:8883 OK in %.0f ms", host, Date().timeIntervalSince(start) * 1000))
                case .failed(let e), .waiting(let e):
                    finish("TCP to \(host):8883 FAILED: \(e)")
                default:
                    break
                }
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { finish("TCP to \(host):8883 TIMED OUT after 6 s") }
    }

    func buildReport(selfTests: [String]) -> String {
        var r: [String] = ["=== PrintPeek diagnostic report ==="]
        r.append("Time: \(ISO8601DateFormatter().string(from: Date()))")
        r.append("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        r.append("Mac: \(macModel())")
        r.append("Extra logging: \(devMode ? "on" : "off")")
        r.append("Printers added: \(devices.count)")
        for d in devices {
            let p = printers[d.id]
            let seen = p?.lastSeen.map { "\(Int(Date().timeIntervalSince($0))) s ago" } ?? "never"
            r.append("- \(d.name) | host \(d.host) | serial \(d.id) | certificate pinned: \(d.pin != nil ? "yes" : "no")")
            r.append("    access code in Keychain: \(Keychain.get(account: "code-\(d.id)").map { "yes, \($0.count) characters" } ?? "NO")")
            r.append("    connection: \(links[d.id] ?? "unknown")")
            r.append("    last data: \(seen), state \(p?.state ?? "none"), percent \(p?.percent.map(String.init) ?? "-"), alerts \(p?.errorKeys.count ?? 0)")
        }
        r.append("Self-tests:")
        r.append(contentsOf: selfTests.isEmpty ? ["  (no printers to test)"] : selfTests.map { "  " + $0 })
        r.append("(access codes are never included in this report)")
        r.append("")
        r.append("=== debug log ===")
        r.append(DebugLog.read())
        return r.joined(separator: "\n")
    }

    @objc func copyDiagnostics() {
        DebugLog.write("--- diagnostic report requested ---")
        var tests: [String] = []
        let group = DispatchGroup()
        for d in devices {
            group.enter()
            tcpProbe(host: d.host) { msg in
                tests.append("\(d.name): \(msg)")
                DebugLog.write("self-test: \(msg)")
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(self.buildReport(selfTests: tests), forType: .string)
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Report copied"
            a.informativeText = "Paste it into a bug report or message (Cmd+V). It contains no access codes, but it does include your printer's IP address and serial number."
            a.runModal()
        }
    }

    @objc func copyDebugLog() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(DebugLog.read(), forType: .string)
    }

    @objc func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func refreshAll() {
        lan.run(granted: { [weak self] in self?.refreshNow() },
                denied: { [weak self] in self?.localNetworkDenied() })
    }

    func refreshNow() {
        for d in devices {
            backoffs[d.id] = 5
            if links[d.id] == "Connected" { request(d) } else { connect(d) }
        }
        updateUI()
    }

    @objc func copyStatus() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(statusLines().joined(separator: "\n"), forType: .string)
    }

    @objc func toggleDisplay(_ s: NSMenuItem) {
        switch s.tag {
        case 0: store.s.showIcon = !showIcon
        case 1: store.s.showPercent = !showPercent
        default: store.s.showTime = !showTime
        }
        if !showIcon && !showPercent && !showTime { store.s.showIcon = true }
        store.save()
        rebuild()
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("Login item error: \(error)") }
        rebuild()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
