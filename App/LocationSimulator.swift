import AVFAudio
import CoreLocation
import IDevice
import Network
import UserNotifications

struct SimError: LocalizedError {
    let errorDescription: String?
}

private func checkFFI(_ err: UnsafeMutablePointer<IdeviceFfiError>?) throws {
    guard let err else { return }
    let msg = err.pointee.message.map { String(cString: $0) } ?? "Error code \(err.pointee.code)"
    idevice_error_free(err)
    throw SimError(errorDescription: msg)
}

/// Manages a single RPPairing + RSD + LocationSimulation handle from upstream jkcoxson/idevice (MIT).
/// Accessed strictly on one serial queue.
final class IDeviceSession {
    private var adapter: OpaquePointer?
    private var handshake: OpaquePointer?
    private var server: OpaquePointer?
    private var sim: OpaquePointer?

    func setLocation(_ coord: CLLocationCoordinate2D, pairingPath: String) throws {
        if sim == nil { try connect(pairingPath) }
        do {
            try checkFFI(location_simulation_set(sim, coord.latitude, coord.longitude))
        } catch {
            close()
            throw error
        }
    }

    func testConnection(pairingPath: String) throws {
        try connect(pairingPath)
        close()
    }

    func stopSimulation(pairingPath: String, attempts: Int = 3) -> Result<Void, Error> {
        var lastError: Error = SimError(errorDescription: "Not connected to loopback tunnel.")
        for attempt in 1...attempts {
            do {
                if sim == nil { try connect(pairingPath) }
                defer { close() }
                if let sim {
                    try checkFFI(location_simulation_clear(sim))
                }
                return .success(())
            } catch {
                lastError = error
                close()
                if attempt < attempts {
                    Thread.sleep(forTimeInterval: Double(attempt) * 0.6)
                }
            }
        }
        return .failure(lastError)
    }

    func drop() { close() }

    private func connect(_ path: String) throws {
        close()
        do {
            var pairing: OpaquePointer?
            try checkFFI(rp_pairing_file_read(path, &pairing))
            defer { rp_pairing_file_free(pairing) }

            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(49152).bigEndian
            let host = UserDefaults.standard.string(forKey: "loopbackIP") ?? "10.7.0.1"
            inet_pton(AF_INET, host, &addr.sin_addr)

            try withUnsafePointer(to: &addr) { ptr in
                try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    try checkFFI(
                        tunnel_create_rppairing(
                            sa,
                            socklen_t(MemoryLayout<sockaddr_in>.stride),
                            "PinDrop",
                            pairing,
                            nil,
                            nil,
                            &adapter,
                            &handshake
                        )
                    )
                }
            }
            try checkFFI(remote_server_connect_rsd(adapter, handshake, &server))
            try checkFFI(location_simulation_new(server, &sim))
        } catch {
            close()
            throw error
        }
    }

    private func close() {
        if let sim { location_simulation_free(sim) }
        if let server { remote_server_free(server) }
        if let handshake { rsd_handshake_free(handshake) }
        if let adapter { adapter_free(adapter) }
        sim = nil
        server = nil
        handshake = nil
        adapter = nil
    }
}

@MainActor
final class LocationSimulator: ObservableObject {
    @Published var status = "Ready"
    @Published var current: CLLocationCoordinate2D?
    @Published var active = false
    @Published var isRoute = false
    @Published var isJoystick = false
    @Published var stopping = false
    @Published var stopFailed = false
    @Published var hasPairing = FileManager.default.fileExists(atPath: LocationSimulator.pairingURL.path)

    /// Defaults to `true` (LocalDevVPN / external loopback) so free Apple certs
    /// show zero built-in VPN errors or controls. Turn off on a paid cert to use `TunnelProv`.
    @Published var useExternalVPN: Bool = UserDefaults.standard.object(forKey: "useExternalVPN") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(useExternalVPN, forKey: "useExternalVPN")
            if useExternalVPN { vpn.stop() }
        }
    }
    let vpn = VPNManager()
    @Published private(set) var vpnState: VPNManager.State = .off

    // Telemetry
    @Published private(set) var lastAck: Date?
    @Published private(set) var ticksSent = 0
    @Published private(set) var ticksFailed = 0
    @Published private(set) var reconnectCount = 0
    @Published private(set) var sessionStartedAt: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var headingDegrees = 0.0
    @Published private(set) var onMobileData = false
    @Published private(set) var inAirplaneMode = false
    @Published var mobileDataStep: MobileDataStep = .none

    enum MobileDataStep: Equatable {
        case none
        case prompt
        case waitingForAirplaneOn
        case connectingInAirplane
        case readyTurnAirplaneOff
    }

    private var pendingStartCoord: CLLocationCoordinate2D?
    private var pendingStartStep: ((TimeInterval) -> CLLocationCoordinate2D)?
    private var pendingCheckOnly = false

    // Joystick vector (-1...1)
    private var joyX = 0.0
    private var joyY = 0.0
    private var joySpeedMPS = 1.4

    private let session = IDeviceSession()
    private let worker = DispatchQueue(label: "com.pindrop.idevice.worker")
    private var target: CLLocationCoordinate2D?
    private var step: ((TimeInterval) -> CLLocationCoordinate2D)?
    private var lastTick = Date()
    private var timer: Timer?
    private var busy = false
    private var lost = false
    private var stopRun = 0
    private let keepAlive = AudioKeepAlive()
    private let notifications = UNUserNotificationCenter.current()
    private let pathMonitor = NWPathMonitor()

    nonisolated static let pairingURL = URL.documentsDirectory.appending(path: "pairing.plist")

    var currentOrTarget: CLLocationCoordinate2D? { current ?? target }

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let cellularOnly = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            let airplane = !path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in
                guard let self else { return }
                self.onMobileData = cellularOnly
                self.inAirplaneMode = airplane
                if airplane && self.mobileDataStep == .waitingForAirplaneOn {
                    self.mobileDataStep = .connectingInAirplane
                    self.resumePendingAfterAirplane()
                } else if !airplane && self.mobileDataStep == .readyTurnAirplaneOff {
                    self.mobileDataStep = .none
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.pindrop.netpath"))
        vpn.onChange = { [weak self] state in self?.vpnState = state }
    }

    func toggleVPN() {
        guard !useExternalVPN else { return }
        if vpn.state == .on || vpn.state == .starting { vpn.stop() } else { vpn.start() }
    }

    var lastAckText: String {
        guard let lastAck else { return "none" }
        return lastAck.formatted(date: .omitted, time: .standard)
    }

    var uptimeText: String {
        guard let start = sessionStartedAt, active else { return "—" }
        let secs = max(0, Int(Date().timeIntervalSince(start)))
        let h = secs / 3600
        let m = (secs % 3600) / 60
        let s = secs % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    func importPairingFile(from url: URL) -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              (try? data.write(to: Self.pairingURL, options: .atomic)) != nil else {
            return false
        }
        hasPairing = true
        lastError = nil
        return true
    }

    func removePairingFile() {
        try? FileManager.default.removeItem(at: Self.pairingURL)
        hasPairing = false
    }

    func start(_ coord: CLLocationCoordinate2D, step: ((TimeInterval) -> CLLocationCoordinate2D)? = nil) {
        if onMobileData && !active {
            pendingStartCoord = coord
            pendingStartStep = step
            pendingCheckOnly = false
            mobileDataStep = .prompt
            return
        }
        beginStart(coord, step: step)
    }

    private func beginStart(_ coord: CLLocationCoordinate2D, step: ((TimeInterval) -> CLLocationCoordinate2D)? = nil) {
        stopRun += 1
        stopping = false
        stopFailed = false
        lastError = nil
        ticksSent = 0
        ticksFailed = 0
        reconnectCount = 0
        sessionStartedAt = Date()
        self.step = step
        active = true
        isRoute = step != nil
        isJoystick = false
        joyX = 0
        joyY = 0
        lastTick = Date()
        target = coord
        status = "Connecting…"
        notifications.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        keepAlive.start()
        scheduleTimer(interval: 1.0)
        tick()
    }

    func startRoute(from coord: CLLocationCoordinate2D, step: @escaping (TimeInterval) -> CLLocationCoordinate2D) {
        guard active else {
            start(coord, step: step)
            return
        }
        stopRun += 1
        stopping = false
        stopFailed = false
        lastError = nil
        self.step = step
        isRoute = true
        isJoystick = false
        joyX = 0
        joyY = 0
        lastTick = Date()
        target = coord
        status = "Simulating"
        keepAlive.start()
        scheduleTimer(interval: 1.0)
        tick()
    }

    func holdPosition() {
        step = nil
        isRoute = false
        isJoystick = false
        joyX = 0
        joyY = 0
        if let coord = current ?? target { target = coord }
        lastTick = Date()
        if active {
            status = "Simulating"
            scheduleTimer(interval: 1.0)
        }
    }

    func startJoystick(from coord: CLLocationCoordinate2D, speedKMH: Double) {
        stopRun += 1
        stopping = false
        stopFailed = false
        if !active {
            ticksSent = 0
            ticksFailed = 0
            reconnectCount = 0
            sessionStartedAt = Date()
        }
        step = nil
        active = true
        isRoute = false
        isJoystick = true
        joySpeedMPS = max(0.5, speedKMH / 3.6)
        lastTick = Date()
        target = coord
        status = "Joystick"
        keepAlive.start()
        scheduleTimer(interval: 0.5)
        tick()
    }

    func setJoystickVector(dx: Double, dy: Double, speedKMH: Double) {
        joyX = max(-1, min(1, dx))
        joyY = max(-1, min(1, dy))
        joySpeedMPS = max(0.5, speedKMH / 3.6)
        if hypot(joyX, joyY) > 0.08 {
            headingDegrees = (atan2(joyX, joyY) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        }
    }

    func stopJoystick() {
        joyX = 0
        joyY = 0
        isJoystick = false
        if active { scheduleTimer(interval: 1.0) }
    }

    func moveTo(_ coord: CLLocationCoordinate2D) {
        guard active else { start(coord); return }
        isRoute = false
        step = nil
        joyX = 0
        joyY = 0
        target = coord
        lastTick = Date()
        if !busy { tick() }
    }

    func forceResetSession() {
        reconnectCount += 1
        worker.async { [session] in session.drop() }
        status = active ? "Reconnecting…" : "Ready"
    }

    func stop() {
        guard active, !stopping else { return }
        target = nil
        joyX = 0
        joyY = 0
        isJoystick = false
        timer?.invalidate()
        timer = nil
        stopping = true
        stopFailed = false
        status = "Stopping…"
        notifications.removePendingNotificationRequests(withIdentifiers: ["dead", "lost"])
        stopRun += 1
        let run = stopRun
        let path = Self.pairingURL.path
        worker.async { [session] in
            let res = session.stopSimulation(pairingPath: path)
            Task { @MainActor in self.finishStop(res, run: run) }
        }
    }

    private func finishStop(_ result: Result<Void, Error>, run: Int) {
        guard run == stopRun else { return }
        stopping = false
        switch result {
        case .success:
            active = false
            isRoute = false
            isJoystick = false
            current = nil
            sessionStartedAt = nil
            stopFailed = false
            lastError = nil
            lastAck = Date()
            keepAlive.stop()
            if !useExternalVPN { vpn.stop() }
            status = "Ready"
        case .failure(let err):
            stopFailed = true
            lastError = err.localizedDescription
            let hint = onMobileData && err.localizedDescription.contains("Connection refused")
                ? " Toggle Airplane Mode briefly, then retry." : ""
            status = "Stop not confirmed: \(err.localizedDescription)\(hint)"
        }
    }

    func checkConnection() {
        guard target == nil, !stopping else { return }
        if onMobileData {
            pendingCheckOnly = true
            pendingStartCoord = nil
            pendingStartStep = nil
            mobileDataStep = .prompt
            return
        }
        beginCheckConnection()
    }

    private func beginCheckConnection() {
        status = "Testing connection…"
        let path = Self.pairingURL.path
        let mobile = onMobileData
        Task { @MainActor in
            if !useExternalVPN && vpn.state != .on {
                status = "Starting VPN…"
                vpn.start()
                for _ in 0..<40 where vpn.state != .on {
                    if vpn.state.isError { break }
                    try? await Task.sleep(for: .seconds(0.25))
                }
                guard vpn.state == .on else {
                    status = "Test failed: Built-in VPN did not connect."
                    lastError = vpn.state.text
                    if mobileDataStep == .connectingInAirplane {
                        mobileDataStep = .none
                    }
                    return
                }
                status = "Testing connection…"
            }
            worker.async { [session] in
                let message: String
                let errText: String?
                do {
                    try session.testConnection(pairingPath: path)
                    message = "Connected to loopback tunnel."
                    errText = nil
                    Task { @MainActor in
                        self.lastAck = Date()
                        if self.mobileDataStep == .connectingInAirplane {
                            self.mobileDataStep = .readyTurnAirplaneOff
                        }
                    }
                } catch {
                    errText = error.localizedDescription
                    let refused = error.localizedDescription.contains("Connection refused")
                    message = mobile && refused
                        ? "Connection refused — turn Airplane Mode on briefly, test again, then turn it off."
                        : "Test failed: \(error.localizedDescription)"
                }
                Task { @MainActor in
                    self.status = message
                    self.lastError = errText
                    if errText != nil && self.mobileDataStep == .connectingInAirplane {
                        self.mobileDataStep = .none
                    }
                }
            }
        }
    }

    private func scheduleTimer(interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        keepAlive.start()
        guard var coord = target, !busy else { return }
        if !useExternalVPN {
            switch vpn.state {
            case .on:
                break
            case .off:
                status = "Starting VPN…"
                vpn.start()
                return
            case .starting:
                status = "Starting VPN…"
                return
            case .error(let msg):
                status = "VPN failed: \(msg)"
                lastError = msg
                return
            }
        }
        let dt = min(Date().timeIntervalSince(lastTick), 3.0)

        if let step {
            coord = step(lost ? 0 : dt)
            target = coord
        } else if isJoystick && !lost {
            let mag = hypot(joyX, joyY)
            if mag > 0.08 {
                let distM = joySpeedMPS * mag * dt
                let dLat = (joyY / mag) * distM / 111_320.0
                let cosLat = max(0.15, cos(coord.latitude * .pi / 180.0))
                let dLon = (joyX / mag) * distM / (111_320.0 * cosLat)
                coord = CLLocationCoordinate2D(
                    latitude: max(-89.9, min(89.9, coord.latitude + dLat)),
                    longitude: ((coord.longitude + dLon + 540).truncatingRemainder(dividingBy: 360)) - 180
                )
                target = coord
            }
        }

        lastTick = Date()
        busy = true
        let path = Self.pairingURL.path
        worker.async { [session] in
            let res = Result { try session.setLocation(coord, pairingPath: path) }
            Task { @MainActor in self.finishTick(res) }
        }
    }

    private func finishTick(_ result: Result<Void, Error>) {
        busy = false
        guard target != nil else { return }
        switch result {
        case .success:
            ticksSent += 1
            if lost { reconnectCount += 1 }
            current = target
            lost = false
            lastError = nil
            lastAck = Date()
            status = isJoystick ? "Joystick" : "Simulating"
            if mobileDataStep == .connectingInAirplane {
                mobileDataStep = .readyTurnAirplaneOff
                notify("airplane-off", "Connected! You can turn Airplane Mode off now.", after: 0.2)
            }
            notify("dead", "PinDrop stopped responding. Simulation may have ended.", after: 30)
        case .failure(let err):
            ticksFailed += 1
            lastError = err.localizedDescription
            if onMobileData && err.localizedDescription.contains("Connection refused") {
                status = "Disconnected: toggle Airplane Mode briefly to reopen loopback."
            } else {
                status = "Disconnected: \(err.localizedDescription)"
            }
            if mobileDataStep == .connectingInAirplane {
                mobileDataStep = .none
            }
            if !lost {
                lost = true
                notifications.removePendingNotificationRequests(withIdentifiers: ["dead"])
                notify("lost", "Location simulation disconnected.", after: 1)
            }
        }
    }

    func confirmMobileDataMode() {
        if inAirplaneMode {
            mobileDataStep = .connectingInAirplane
            resumePendingAfterAirplane()
        } else {
            mobileDataStep = .waitingForAirplaneOn
        }
    }

    func cancelMobileDataMode() {
        mobileDataStep = .none
        pendingStartCoord = nil
        pendingStartStep = nil
        pendingCheckOnly = false
    }

    private func resumePendingAfterAirplane() {
        if pendingCheckOnly {
            pendingCheckOnly = false
            beginCheckConnection()
        } else if let coord = pendingStartCoord {
            let s = pendingStartStep
            pendingStartCoord = nil
            pendingStartStep = nil
            beginStart(coord, step: s)
        }
    }

    private func notify(_ id: String, _ body: String, after: TimeInterval) {
        if UserDefaults.standard.object(forKey: "alerts") as? Bool == false { return }
        let content = UNMutableNotificationContent()
        content.body = body
        content.sound = .default
        notifications.add(UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: after, repeats: false)
        ))
    }
}

/// Keeps the app alive in the background with a silent audio loop.
final class AudioKeepAlive {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()

    func start() {
        guard !engine.isRunning else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: .mixWithOthers)
        try? session.setActive(true)
        let format = engine.outputNode.inputFormat(forBus: 0)
        guard format.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100) else { return }
        buffer.frameLength = 44100
        if player.engine == nil { engine.attach(player) }
        engine.connect(player, to: engine.mainMixerNode, format: format)
        guard (try? engine.start()) != nil else { return }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
    }

    func stop() {
        player.stop()
        engine.stop()
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
