import Foundation
import Combine

/// Live data hub: owns the USB connection to the ECU, the latest values, short history
/// for sparklines, recording to CSV, and fans frames out to connected iPhones.
final class LiveEngine: ObservableObject {
    enum Source: String, CaseIterable, Identifiable { case off = "Off", usb = "Link USB"; var id: String { rawValue } }

    @Published var source: Source = .off
    @Published var status = "Not connected"
    @Published var connected = false
    @Published var latest: [Int: Double] = [:]
    @Published var recording = false
    @Published var recordStart: Date?
    @Published var console: [String] = []
    @Published var rate: Double = 0                 // frames per second
    @Published private(set) var channels: [PhoneLink.Channel] = LiveEngine.defaultChannels

    private(set) var history: [Int: [Double]] = [:] // last N values per channel
    private let historyLen = 240
    weak var app: AppModel?
    var transportFactory: () throws -> LinkTransport = { try FTDI() }
    let logs = LogStore()
    private(set) var copilotTelemetry = CopilotTelemetry()
    var onFrame: ((PhoneLink.Frame) -> Void)?
    var onStateChange: (() -> Void)?

    private var usbThread: Thread?
    private var usbStop = false
    private var usbGen = 0                          // each start gets a new generation; old threads exit
    var onEcuReturned: (() -> Void)?                // ECU answered again after being silent
    private var ecu: LinkECU?
    private var frameTimes: [Date] = []

    static let defaultChannels: [PhoneLink.Channel] = [
        .init(id: 1000, name: "Engine Speed", unit: "RPM", min: 0, max: 8000, warn: 7200),
        .init(id: 1001, name: "MAP", unit: "kPa", min: 0, max: 250, warn: nil),
        .init(id: 1078, name: "Throttle", unit: "%", min: 0, max: 100, warn: nil),
        .init(id: 3040, name: "Lambda 1", unit: "λ", min: 0.6, max: 1.4, warn: nil),
        .init(id: 1004, name: "Coolant Temp", unit: "°C", min: -20, max: 130, warn: 105),
        .init(id: 1011, name: "Intake Air Temp", unit: "°C", min: -20, max: 90, warn: 60),
        .init(id: 1064, name: "Ignition Angle", unit: "°", min: -10, max: 50, warn: nil),
        .init(id: 1007, name: "Injector Duty", unit: "%", min: 0, max: 100, warn: 85),
        .init(id: 1081, name: "Battery", unit: "V", min: 8, max: 16, warn: nil),
        .init(id: 1012, name: "Oil Pressure", unit: "kPa", min: 0, max: 800, warn: nil),
        .init(id: 1014, name: "Oil Temp", unit: "°C", min: 0, max: 150, warn: 125),
        .init(id: 1013, name: "Fuel Pressure", unit: "kPa", min: 0, max: 600, warn: nil),
        // Recorded for auto-tune, boost and idle analysis; not shown as gauges.
        .init(id: 1091, name: "MGP", unit: "kPa", min: -100, max: 200, warn: nil),
        .init(id: 1051, name: "Baro", unit: "kPa", min: 60, max: 110, warn: nil),
        .init(id: 2936, name: "Lambda Target", unit: "λ", min: 0.6, max: 1.4, warn: nil),
        .init(id: 2392, name: "Closed Loop Lambda Fuel Corr", unit: "%", min: -25, max: 25, warn: nil),
        .init(id: 1669, name: "Closed Loop Lambda Long Term Fuel Corr", unit: "%", min: -25, max: 25, warn: nil),
        .init(id: 1099, name: "Knock Count Global", unit: "", min: 0, max: 1000, warn: nil),
        .init(id: 1094, name: "Knock Level Global", unit: "", min: 0, max: 1000, warn: nil),
        .init(id: 1317, name: "Boost Target", unit: "kPa", min: 0, max: 300, warn: nil),
        .init(id: 1316, name: "Wastegate Duty", unit: "%", min: 0, max: 100, warn: nil),
        .init(id: 3008, name: "Warmup Enrichment", unit: "%", min: 0, max: 200, warn: nil),
        .init(id: 3038, name: "Accel Fuel", unit: "ms", min: 0, max: 20, warn: nil),
        .init(id: 1305, name: "Idle Target", unit: "RPM", min: 0, max: 3000, warn: nil),
        .init(id: 1306, name: "Idle Position", unit: "%", min: 0, max: 100, warn: nil),
    ]

    /// Channels recorded but not shown as gauges (here or on the iPhone).
    static let logOnlyIDs: Set<Int> = [1091, 1051, 2936, 2392, 1669, 1099, 1094, 1317, 1316, 3008, 3038, 1305, 1306]
    /// Slow-changing channels, read every fifth cycle so the fast ones keep a high sample rate.
    static let slowIDs: Set<Int> = [1004, 1011, 1081, 1014, 1051, 3008, 1669, 1305]
    var dashboard: [PhoneLink.Channel] { channels.filter { !Self.logOnlyIDs.contains($0.id) } }

    // MARK: live auto-tune

    /// While on, every frame is kept and analysed every two seconds; the result drives the table overlay.
    @Published var liveTune = false { didSet { if liveTune != oldValue { liveTuneChanged() } } }
    @Published private(set) var liveTuneSamples = 0
    private var tuneTime: [Double] = []
    private var tuneData: [[Double?]] = []
    private var tuneStart: Date?
    private var lastTuneRun = Date.distantPast
    private var tuneRunning = false

    private func liveTuneChanged() {
        tuneTime = []; tuneData = Array(repeating: [], count: channels.count); tuneStart = liveTune ? Date() : nil
        liveTuneSamples = 0
        if !liveTune, app?.autoTuneLogs.first?.hasPrefix("Live") == true { app?.autoTuneLogs = ["Live session (stopped)"] }
    }

    private func liveTuneIngest(_ values: [Int: Double], at now: Date) {
        guard liveTune, let start = tuneStart else { return }
        if tuneData.count != channels.count { tuneData = Array(repeating: [], count: channels.count) }
        tuneTime.append(now.timeIntervalSince(start))
        for (i, c) in channels.enumerated() { tuneData[i].append(values[c.id]) }
        if tuneTime.count > 72_000 { tuneTime.removeFirst(12_000); for i in tuneData.indices { tuneData[i].removeFirst(12_000) } }
        liveTuneSamples = tuneTime.count
        guard !tuneRunning, now.timeIntervalSince(lastTuneRun) > 2, let app, let tune = app.tune else { return }
        tuneRunning = true; lastTuneRun = now
        let log = LogTable(columns: channels.map(LogStore.header), time: tuneTime, data: tuneData)
        let catalog = app.catalog
        Task.detached(priority: .utility) { [weak self] in
            let analysis = LogAnalysis(logs: [("Live session", log)], tune: tune, catalog: catalog)
            await MainActor.run {
                guard let self else { return }
                self.tuneRunning = false
                guard self.liveTune, let app = self.app, app.tune === tune else { return }
                app.autoTune = analysis
                app.autoTuneLogs = ["Live session (\(Int(log.time.last ?? 0)) s)"]
                app.autoTuneBase = Dictionary(uniqueKeysWithValues: analysis.tableIDs.compactMap { k in tune.parameter(k).map { (k, $0.rows) } })
            }
        }
    }

    // MARK: control

    func select(_ s: Source) {
        guard s != source else { return }
        stopSource()
        source = s
        switch s {
        case .off: status = "Not connected"
        case .usb: startUSB()
        }
        onStateChange?()
    }

    private func stopSource() {
        usbGen += 1
        copilotTelemetry = CopilotTelemetry()
        usbStop = true; usbThread = nil
        connected = false
        if recording { setRecording(false) }
        latest = [:]; history = [:]; rate = 0
    }

    // MARK: ingest

    private func ingest(_ values: [Int: Double], at now: Date) {
        let readings = channels.compactMap { channel -> (String, Double)? in
            guard let value = values[channel.id] else { return nil }
            return ("\(channel.name) [\(channel.unit)] D\(channel.id)", value)
        }
        copilotTelemetry.record(Dictionary(uniqueKeysWithValues: readings), at: now)
        latest = values
        for (k, v) in values {
            var h = history[k] ?? []
            h.append(v); if h.count > historyLen { h.removeFirst(h.count - historyLen) }
            history[k] = h
        }
        frameTimes.append(now); frameTimes = frameTimes.filter { now.timeIntervalSince($0) < 1 }
        rate = Double(frameTimes.count)
        let frame = PhoneLink.Frame(t: now.timeIntervalSince1970, values: channels.map { values[$0.id] })
        if recording { logs.append(frame) }
        liveTuneIngest(values, at: now)
        onFrame?(PhoneLink.Frame(t: frame.t, values: dashboard.map { values[$0.id] }))
    }

    // MARK: recording

    func setRecording(_ on: Bool) {
        guard on != recording else { return }
        if on {
            guard connected else { return }
            logs.start(channels: channels)
            recordStart = Date(); recording = true
        } else {
            logs.finish(); recording = false; recordStart = nil
        }
        onStateChange?()
    }

    // MARK: USB source (experimental, read-only)

    private func say(_ s: String) {
        DispatchQueue.main.async { self.console.append(s); if self.console.count > 300 { self.console.removeFirst(100) } }
    }

    private func startUSB() {
        status = "Connecting to Link USB…"
        console = []
        usbStop = false
        usbGen += 1
        let gen = usbGen
        let chans = channels
        let th = Thread { [weak self] in
            guard let self else { return }
            func alive() -> Bool { !self.usbStop && self.usbGen == gen }
            var lastState = ""
            func setState(_ connected: Bool, _ text: String) {
                guard text != lastState else { return }
                lastState = text
                DispatchQueue.main.async {
                    guard self.usbGen == gen else { return }
                    self.connected = connected
                    self.status = text
                    if !connected { self.copilotTelemetry = CopilotTelemetry(); self.latest = [:]; self.rate = 0 }
                    self.onStateChange?()
                }
            }

            let ecu: LinkECU
            do { ecu = LinkECU(transport: try self.transportFactory()) }
            catch { self.say("Stopped: \(error)"); setState(false, "USB error: \(error)"); return }
            self.ecu = ecu
            self.say("Raw frame log: \(ecu.rawLogPath)")
            var isOpen = false, everConnected = false

            /// Open the cable if needed, then ping the ECU (read-only capabilities query) until it
            /// answers. Returns true when it answers, and whether we had to wait for it.
            func waitForECU() -> (ok: Bool, waited: Bool) {
                var misses = 0, waited = false
                while alive() {
                    if !isOpen {
                        do {
                            let d = try ecu.reopenTransport()
                            isOpen = true
                            if !everConnected { self.say("Opened \(d)") }
                        } catch {
                            waited = true
                            setState(false, "Can't open the Link cable — retrying (\(error))")
                            Thread.sleep(forTimeInterval: 2)
                            continue
                        }
                    }
                    do {
                        let id = try ecu.identify(timeout: 0.5)
                        if !everConnected { self.say("ECU answered: \(LinkWire.hex(id.payload))") }
                        return (true, waited)
                    } catch {
                        waited = true
                        misses += 1
                        if misses == 1 {
                            self.say("ECU not answering — waiting for it (\(error))")
                            ecu.log("WAITING for ECU")
                        }
                        setState(false, "ECU not responding — waiting for it (ignition off?)")
                        if misses % 5 == 0 { isOpen = false }        // every few tries, reopen the cable too
                        Thread.sleep(forTimeInterval: 1)
                    }
                }
                return (false, waited)
            }

            while alive() {
                ecu.logFrames = !everConnected
                let w = waitForECU()
                guard w.ok else { break }
                if !everConnected {
                    for l in ecu.info().lines { self.say(l) }
                } else {
                    self.say("ECU is back — resuming live data")
                    ecu.log("ECU BACK")
                }
                if w.waited { DispatchQueue.main.async { if self.usbGen == gen { self.onEcuReturned?() } } }
                everConnected = true
                ecu.logFrames = false                      // live polling: log only events and errors
                setState(true, "Connected (read-only)")

                var emptyCycles = 0
                var cycle = 0
                var slowValues: [Int: Double] = [:]
                var misses: [Int: Int] = [:]          // consecutive failed reads per channel
                var unsupported = Set<Int>()           // channels this ECU doesn't answer; retried now and then
                while alive() {
                    let cycleStart = Date()
                    var vals: [Int: Double] = [:]
                    var failsInRow = 0
                    cycle += 1
                    if cycle % 500 == 0 { unsupported = [] }
                    for c in chans where alive() && failsInRow < 4 {
                        if unsupported.contains(c.id) { continue }
                        if Self.slowIDs.contains(c.id) && cycle % 5 != 1 {
                            if let v = slowValues[c.id] { vals[c.id] = v }
                            continue
                        }
                        do {
                            let rec = try ecu.read(c.id, timeout: 0.25)
                            if let v = rec.values.first {                   // display units, as sent
                                vals[c.id] = v
                                if Self.slowIDs.contains(c.id) { slowValues[c.id] = v }
                            }
                            failsInRow = 0; misses[c.id] = 0
                        } catch {
                            failsInRow += 1
                            misses[c.id, default: 0] += 1
                            // A channel that keeps failing while others answer isn't supported by this ECU.
                            if misses[c.id]! >= 3 && !vals.isEmpty { unsupported.insert(c.id); failsInRow = 0 }
                        }
                    }
                    if vals.isEmpty { emptyCycles += 1 } else {
                        emptyCycles = 0
                        let acquired = Date()
                        let readings = vals
                        DispatchQueue.main.async { if self.usbGen == gen { self.ingest(readings, at: acquired) } }
                    }
                    if emptyCycles >= 2 {                   // ECU went quiet (ignition off / power loss)
                        self.say("ECU stopped answering — waiting for it to come back")
                        ecu.log("ECU STOPPED ANSWERING")
                        break
                    }
                    let left = 0.02 - Date().timeIntervalSince(cycleStart)   // at most ~50 polls/s
                    if left > 0 { Thread.sleep(forTimeInterval: left) }
                }
            }
            ecu.close()
            if self.usbGen == gen { self.ecu = nil }
        }
        th.name = "Link USB"
        usbThread = th
        th.start()
    }
}
