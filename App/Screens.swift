import MapKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum History {
    static var all: [[[Double]]] { UserDefaults.standard.array(forKey: "history") as? [[[Double]]] ?? [] }
    static func add(_ stops: [CLLocationCoordinate2D]) {
        guard !stops.isEmpty else { return }
        let entry = stops.map { [$0.latitude, $0.longitude] }
        UserDefaults.standard.set(Array(([entry] + all.filter { $0 != entry }).prefix(20)), forKey: "history")
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: "history") }
}

// MARK: - Library View

struct LibraryView: View {
    @ObservedObject var route: RouteEngine
    @ObservedObject var simulator: LocationSimulator
    @ObservedObject var pro: ProManager
    @ObservedObject var toast: ToastCenter
    @Binding var tab: Int
    let onRequestSupporter: (ProFeature?) -> Void

    @State private var section = 0
    @State private var name = ""
    @State private var filterText = ""
    @State private var importingGPX = false
    @State private var renamingKey: String?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            List {
                Picker("Section", selection: $section) {
                    Text("Saved").tag(0)
                    Text("Recent").tag(1)
                    Text("Pins").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                if section == 0 { saved }
                else if section == 1 { recent }
                else { pins }
            }
            .navigationTitle("Library")
            .searchable(text: $filterText, prompt: "Filter saved places")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if pro.isUnlocked(.gpx) {
                            importingGPX = true
                        } else {
                            onRequestSupporter(.gpx)
                        }
                    } label: {
                        Label(pro.isUnlocked(.gpx) ? "Import GPX" : "GPX ✨", systemImage: "square.and.arrow.down")
                    }
                }
                if section == 2 {
                    ToolbarItem(placement: .topBarTrailing) { EditButton() }
                }
            }
            .fileImporter(
                isPresented: $importingGPX,
                allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml, .data]
            ) { result in
                guard let url = try? result.get() else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    toast.show("Could not read file", icon: "exclamationmark.triangle.fill")
                    return
                }
                let coords = GPXTools.parseCoordinates(from: data)
                guard !coords.isEmpty else {
                    toast.show("No GPX coordinates found", icon: "exclamationmark.triangle.fill")
                    return
                }
                let baseName = url.deletingPathExtension().lastPathComponent
                route.loadImportedPath(coords)
                route.saveCoordinates(baseName.isEmpty ? "Imported GPX" : baseName, coordinates: route.stops)
                toast.show("Imported \(coords.count) points", icon: "checkmark.circle.fill")
                tab = 0
            }
            .alert("Rename Saved Item", isPresented: Binding(
                get: { renamingKey != nil },
                set: { if !$0 { renamingKey = nil } }
            )) {
                TextField("New name", text: $renameText)
                Button("Save") {
                    if let old = renamingKey {
                        route.rename(old, to: renameText)
                        toast.show("Renamed", icon: "pencil")
                    }
                    renamingKey = nil
                }
                Button("Cancel", role: .cancel) { renamingKey = nil }
            }
        }
    }

    @ViewBuilder private var saved: some View {
        let allKeys = route.saved.keys.sorted()
        let keys = filterText.isEmpty ? allKeys : allKeys.filter { $0.localizedCaseInsensitiveContains(filterText) }
        if keys.isEmpty {
            ContentUnavailableView(
                allKeys.isEmpty ? "No Saved Places" : "No Matches",
                systemImage: allKeys.isEmpty ? "bookmark" : "magnifyingglass",
                description: Text(allKeys.isEmpty ? "Save pins from the Map or import a GPX file." : "Try a different search term.")
            )
            .listRowBackground(Color.clear)
        } else {
            ForEach(keys, id: \.self) { key in
                let raw = route.saved[key] ?? []
                let coords = raw.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 40, height: 40)
                        Image(systemName: coords.count > 1 ? "point.topleft.down.to.point.bottomright.curvepath" : "mappin.circle.fill")
                            .foregroundStyle(.tint)
                    }
                    Button {
                        route.load(key)
                        tab = 0
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key).font(.headline).foregroundStyle(.primary)
                            if let first = coords.first {
                                Text(coords.count > 1
                                     ? "\(coords.count) stops · \(String(format: "%.3f, %.3f", first.latitude, first.longitude))"
                                     : String(format: "%.5f, %.5f", first.latitude, first.longitude))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    if coords.count == 1, let first = coords.first {
                        Button {
                            simulator.moveTo(first)
                            History.add([first])
                            toast.show("Teleported to \(key)", icon: "location.fill")
                            tab = 0
                        } label: {
                            Image(systemName: "location.fill")
                                .font(.subheadline)
                                .padding(8)
                                .background(Color.accentColor.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 2)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) { route.delete(key); toast.show("Deleted", icon: "trash") } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .contextMenu {
                    Button { renamingKey = key; renameText = key } label: { Label("Rename", systemImage: "pencil") }
                    Button { route.duplicate(key); toast.show("Duplicated", icon: "plus.square.on.square") } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                    if let gpxURL = GPXTools.exportTemporaryURL(name: key, coordinates: coords) {
                        ShareLink(item: gpxURL) { Label("Export GPX", systemImage: "square.and.arrow.up") }
                    }
                    Button(role: .destructive) { route.delete(key) } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let items = History.all
        if items.isEmpty {
            ContentUnavailableView("No Recent Trips", systemImage: "clock", description: Text("Places and routes you simulate appear here."))
                .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(items.indices, id: \.self) { i in
                    if let first = items[i].first, first.count == 2 {
                        let coord = CLLocationCoordinate2D(latitude: first[0], longitude: first[1])
                        HStack {
                            Button {
                                route.stops = items[i].compactMap { $0.count == 2 ? .init(latitude: $0[0], longitude: $0[1]) : nil }
                                route.resetComputed()
                                tab = 0
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(items[i].count > 1 ? "Route · \(items[i].count) stops" : "Single place").font(.headline).foregroundStyle(.primary)
                                    Text(String(format: "%.5f, %.5f", first[0], first[1])).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if items[i].count == 1 {
                                Button {
                                    simulator.moveTo(coord)
                                    toast.show("Teleported!", icon: "location.fill")
                                    tab = 0
                                } label: {
                                    Image(systemName: "location.fill").font(.subheadline).padding(8).background(Color.accentColor.opacity(0.14), in: Circle())
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            } footer: {
                Button("Clear History", role: .destructive) { History.clear(); toast.show("History cleared", icon: "trash") }
            }
        }
    }

    @ViewBuilder private var pins: some View {
        Section("Save Current Pins") {
            TextField("Name, e.g. Morning walk", text: $name)
            Button("Save to Library", systemImage: "bookmark.fill") {
                guard pro.canSaveMore(currentCount: route.saved.count) else {
                    onRequestSupporter(.unlimitedSaved)
                    return
                }
                route.save(name)
                toast.show("Saved \"\(name)\"", icon: "bookmark.fill")
                name = ""
                section = 0
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || route.stops.isEmpty || route.saved[name] != nil)
            if !route.stops.isEmpty {
                if pro.isUnlocked(.gpx), let gpxURL = GPXTools.exportTemporaryURL(name: name.isEmpty ? "PinDrop-Route" : name, coordinates: route.stops) {
                    ShareLink(item: gpxURL) { Label("Export Current Pins as GPX", systemImage: "square.and.arrow.up") }
                } else if !pro.isUnlocked(.gpx) {
                    Button("Export Current Pins as GPX ✨", systemImage: "square.and.arrow.up") {
                        onRequestSupporter(.gpx)
                    }
                }
            }
        }
        Section("Stops (\(route.stops.count))") {
            if route.stops.isEmpty {
                Text("Drop pins on the Map tab to build a route.").foregroundStyle(.secondary)
            } else {
                ForEach(Array(route.stops.enumerated()), id: \.offset) { i, c in
                    Label(String(format: "%.5f, %.5f", c.latitude, c.longitude), systemImage: "\(min(i + 1, 50)).circle.fill")
                        .font(.subheadline.monospacedDigit())
                }
                .onMove { route.stops.move(fromOffsets: $0, toOffset: $1); route.resetComputed() }
                .onDelete { route.stops.remove(atOffsets: $0); route.resetComputed() }
                Button("Reverse Order", systemImage: "arrow.up.arrow.down") {
                    route.stops.reverse()
                    route.resetComputed()
                    toast.show("Reversed route", icon: "arrow.up.arrow.down")
                }
            }
        }
    }
}

// MARK: - Connect View (External Loopback / LocalDevVPN Only)

struct ConnectView: View {
    @ObservedObject var simulator: LocationSimulator
    @ObservedObject var pairing: OnDevicePairing
    @ObservedObject var toast: ToastCenter

    @State private var importing = false
    @State private var alerts = false

    private var readinessMax: Int { simulator.useExternalVPN ? 2 : 3 }
    private var readinessScore: Int {
        var score = 0
        if simulator.hasPairing { score += 1 }
        if !simulator.useExternalVPN && simulator.vpnState == .on { score += 1 }
        if alerts { score += 1 }
        return score
    }

    private var diagnosticsReport: String {
        """
        PinDrop 1.1 (MIT / upstream jkcoxson/idevice)
        iOS \(UIDevice.current.systemVersion)
        Pairing file: \(simulator.hasPairing)
        Notifications: \(alerts)
        Mobile data only: \(simulator.onMobileData)
        Status: \(simulator.status)
        Active: \(simulator.active)
        Uptime: \(simulator.uptimeText)
        Ticks: \(simulator.ticksSent) sent / \(simulator.ticksFailed) failed / \(simulator.reconnectCount) reconnects
        Last ACK: \(simulator.lastAckText)
        Last error: \(simulator.lastError ?? "none")
        """
    }

    private func checkRow(_ title: String, _ ok: Bool, _ subtitle: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        ZStack {
                            Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 6)
                            Circle()
                                .trim(from: 0, to: CGFloat(readinessScore) / CGFloat(readinessMax))
                                .stroke(readinessScore == readinessMax ? Color.green : Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text("\(readinessScore)/\(readinessMax)").font(.headline.bold().monospacedDigit())
                        }
                        .frame(width: 56, height: 56)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(readinessScore == readinessMax ? "Ready to Simulate" : "Setup Needed")
                                .font(.headline)
                            Text(simulator.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("Loopback Connection") {
                    checkRow("Pairing file", simulator.hasPairing, simulator.hasPairing ? "Ready" : "Pair or import your RPPairing plist below")
                    if !simulator.useExternalVPN {
                        checkRow("Built-in VPN", simulator.vpnState == .on, simulator.vpnState.text)
                    }
                    checkRow("Notifications", alerts, "Alerts if simulation disconnects")

                    VStack(spacing: 10) {
                        Button {
                            simulator.checkConnection()
                        } label: {
                            Label("Test Connection", systemImage: "bolt.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(!simulator.hasPairing || simulator.active)

                        if !simulator.useExternalVPN {
                            Button {
                                simulator.toggleVPN()
                            } label: {
                                Label(simulator.vpnState == .on ? "Turn Off Built-in VPN" : "Turn On Built-in VPN", systemImage: "lock.shield")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                    .padding(.vertical, 4)

                    if simulator.active {
                        Button("Reset Session", systemImage: "arrow.clockwise") {
                            simulator.forceResetSession()
                            toast.show("Reconnecting…", icon: "arrow.clockwise")
                        }
                    }
                }

                Section("Pairing") {
                    Button {
                        pairing.start {
                            simulator.hasPairing = true
                            toast.show("Paired successfully!", icon: "checkmark.circle.fill")
                        }
                    } label: {
                        Label("Pair This iPhone (On-Device)", systemImage: "link")
                    }
                    .disabled(pairing.running)

                    if pairing.running {
                        if let pin = pairing.pinCode {
                            HStack {
                                Text("Pairing PIN").foregroundStyle(.secondary)
                                Spacer()
                                Text(pin)
                                    .font(.title2.bold().monospacedDigit())
                                    .foregroundStyle(.tint)
                            }
                        }
                        Button("Cancel Pairing", role: .destructive) { pairing.cancel() }
                    }

                    if !pairing.status.isEmpty {
                        Text(pairing.status).font(.caption).foregroundStyle(.secondary)
                    }

                    Button("Import Pairing File", systemImage: "square.and.arrow.down") { importing = true }
                    if simulator.hasPairing {
                        Button("Remove Pairing File", systemImage: "trash", role: .destructive) {
                            simulator.removePairingFile()
                            toast.show("Pairing file removed", icon: "trash")
                        }
                    }
                }

                Section("Location Shield (.mobileconfig)") {
                    Text("Optional DNS profile that routes `gs-loc.apple.com` and `gs-loc-cn.apple.com` to a non-resolving loopback endpoint to reduce Wi-Fi snap-back during simulation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let profileURL = LocationShieldProfile.exportURL() {
                        ShareLink(item: profileURL) {
                            Label("Export Location Shield Profile", systemImage: "shield.lefthalf.filled")
                        }
                    }
                }

                Section("Telemetry") {
                    LabeledContent("Uptime", value: simulator.uptimeText)
                    LabeledContent("Ticks sent", value: "\(simulator.ticksSent)")
                    LabeledContent("Ticks failed", value: "\(simulator.ticksFailed)")
                    LabeledContent("Reconnects", value: "\(simulator.reconnectCount)")
                    LabeledContent("Last confirmation", value: simulator.lastAckText)
                    HStack {
                        ShareLink("Share Diagnostics", item: diagnosticsReport)
                        Spacer()
                        Button("Copy") {
                            UIPasteboard.general.string = diagnosticsReport
                            toast.show("Diagnostics copied", icon: "doc.on.doc.fill")
                        }
                    }
                }

                Section("Quick Guide") {
                    Text("1. Enable Developer Mode in Settings › Privacy & Security.")
                    Text("2. Install and turn on LocalDevVPN from the App Store.")
                    Text("3. Import your device's RPPairing file above, then tap Test Connection.")
                    Text("4. On cellular-only data, toggle Airplane Mode on briefly to open the loopback listener.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Connect")
            .task {
                let s = await UNUserNotificationCenter.current().notificationSettings()
                alerts = s.authorizationStatus == .authorized
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .data]) { result in
                guard let url = try? result.get() else { return }
                if simulator.importPairingFile(from: url) {
                    toast.show("Pairing file imported", icon: "checkmark.circle.fill")
                } else {
                    toast.show("Could not import file", icon: "exclamationmark.triangle.fill")
                }
            }
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var route: RouteEngine
    @ObservedObject var simulator: LocationSimulator
    @ObservedObject var pro: ProManager
    @ObservedObject var toast: ToastCenter
    let replayOnboarding: () -> Void
    let onRequestSupporter: (ProFeature?) -> Void

    @AppStorage("alerts") private var alerts = true
    @AppStorage("awake") private var awake = false
    @AppStorage("mph") private var mph = false
    @AppStorage("loopbackIP") private var loopbackIP = "10.7.0.1"
    @AppStorage("theme") private var theme = 0
    @AppStorage("accent") private var accent = 0
    @State private var erasing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        onRequestSupporter(nil)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 42, height: 42)
                                Image(systemName: pro.isSupporter ? "heart.fill" : "sparkles")
                                    .foregroundStyle(.white)
                                    .font(.headline)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pro.isSupporter ? "PinDrop Supporter Active" : "Support PinDrop")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(pro.isSupporter ? "Thank you for supporting development." : "Donate via UPI or Crypto to unlock bonus perks.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Speed: \(Int(mph ? route.kmh / 1.609 : route.kmh)) \(mph ? "mph" : "km/h")") {
                    Slider(value: $route.kmh, in: 2...200, step: 1)
                    HStack(spacing: 8) {
                        ForEach(TravelPreset.allCases) { preset in
                            let selected = abs(route.kmh - preset.kmh) < 1.5
                            Button {
                                route.applyPreset(preset)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: preset.icon)
                                    Text(preset.label).font(.caption2)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(selected ? AnyShapeStyle(Theme.color(for: accent)) : AnyShapeStyle(Color.secondary.opacity(0.12)), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Toggle("Use miles (mph / mi)", isOn: $mph)
                }

                Section("Route Behaviour") {
                    Stepper("Wait at stops: \(Int(route.dwell)) s", value: $route.dwell, in: 0...600, step: 10)
                    Toggle("Follow roads", isOn: $route.roads)
                    Toggle("Walking paths", isOn: $route.walking)
                    Toggle(pro.isUnlocked(.realisticDriving) ? "Stop-and-go traffic" : "Stop-and-go traffic ✨", isOn: Binding(
                        get: { pro.isUnlocked(.realisticDriving) && route.traffic },
                        set: { if pro.isUnlocked(.realisticDriving) { route.traffic = $0 } else { onRequestSupporter(.realisticDriving) } }
                    ))
                    Toggle(pro.isUnlocked(.realisticDriving) ? "Loop route" : "Loop route ✨", isOn: Binding(
                        get: { pro.isUnlocked(.realisticDriving) && route.loop },
                        set: { if pro.isUnlocked(.realisticDriving) { route.loop = $0 } else { onRequestSupporter(.realisticDriving) } }
                    ))
                    Toggle(pro.isUnlocked(.realisticDriving) ? "Back and forth" : "Back and forth ✨", isOn: Binding(
                        get: { pro.isUnlocked(.realisticDriving) && route.bounce },
                        set: { if pro.isUnlocked(.realisticDriving) { route.bounce = $0 } else { onRequestSupporter(.realisticDriving) } }
                    ))
                    Toggle(pro.isUnlocked(.realisticDriving) ? "Natural GPS drift" : "Natural GPS drift ✨", isOn: Binding(
                        get: { pro.isUnlocked(.realisticDriving) && route.jitter },
                        set: { if pro.isUnlocked(.realisticDriving) { route.jitter = $0 } else { onRequestSupporter(.realisticDriving) } }
                    ))
                }

                Section("Random Stop Wait") {
                    Toggle("Randomize wait time", isOn: $route.randomDwell)
                    if route.randomDwell {
                        Stepper("Minimum: \(Int(route.randomDwellMin))%", value: $route.randomDwellMin, in: 0...200, step: 5)
                        Stepper("Maximum: \(Int(route.randomDwellMax))%", value: $route.randomDwellMax, in: 0...200, step: 5)
                        LabeledContent("Base wait") {
                            Text("\(Int(route.dwell)) s")
                        }
                        Text("Each stop chooses a new wait between the minimum and maximum percentages of the base wait. A base wait of 0 disables waiting. Changes apply at the next stop; ETA is approximate.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Random Speed") {
                    Toggle("Randomize movement speed", isOn: $route.randomSpeed)
                    if route.randomSpeed {
                        Stepper("Minimum: \(Int(route.randomSpeedMin))%", value: $route.randomSpeedMin, in: 10...200, step: 5)
                        Stepper("Maximum: \(Int(route.randomSpeedMax))%", value: $route.randomSpeedMax, in: 10...200, step: 5)
                        Stepper("Change every: \(Int(route.randomSpeedInterval)) s", value: $route.randomSpeedInterval, in: 1...300, step: 1)
                        Text("A new target-speed multiplier is selected at the configured interval and held until the next change. The base speed is \(Int(route.kmh)) km/h. Traffic is applied separately, and acceleration remains smooth. ETA is approximate.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Appearance") {
                    Picker("Theme", selection: $theme) {
                        Text("System").tag(0)
                        Text("Light").tag(1)
                        Text("Dark").tag(2)
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Accent Colour").font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            ForEach(Theme.colors.indices, id: \.self) { i in
                                let unlocked = pro.canUseAccent(index: i)
                                Button {
                                    if unlocked { accent = i } else { onRequestSupporter(.extraThemes) }
                                } label: {
                                    ZStack {
                                        Circle().fill(Theme.colors[i]).frame(width: 30, height: 30)
                                            .opacity(unlocked ? 1.0 : 0.45)
                                        if accent == i {
                                            Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 24, height: 24)
                                        } else if !unlocked {
                                            Image(systemName: "lock.fill")
                                                .font(.caption2.bold())
                                                .foregroundStyle(.white)
                                        }
                                    }
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Theme.names[i])
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("App") {
                    Toggle("Use External VPN (LocalDevVPN)", isOn: $simulator.useExternalVPN)
                    Toggle("Disconnect alerts", isOn: $alerts)
                    Toggle("Keep screen on", isOn: $awake)
                        .onChange(of: awake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
                    LabeledContent("Loopback host IP") {
                        TextField("10.7.0.1", text: $loopbackIP)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                    }
                    Button("Replay Onboarding", systemImage: "sparkles") {
                        replayOnboarding()
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: "1.1")
                    LabeledContent("License", value: "MIT")
                    Link("Join Discord Community", destination: URL(string: "https://discord.gg/aYRRA5cNsg")!)
                    Link("Powered by jkcoxson/idevice (MIT)", destination: URL(string: "https://github.com/jkcoxson/idevice")!)
                    NavigationLink("Open Source & Privacy") {
                        List {
                            Text("PinDrop 1.1 is a clean-room SwiftUI app licensed under the MIT License.")
                            Text("Device communication uses upstream jkcoxson/idevice (Copyright 2026 Jackson Coxson, MIT License).")
                            Text("No accounts, no analytics, and no tracking. Your pairing file and routes stay on this iPhone.")
                        }
                        .navigationTitle("Open Source & Privacy")
                    }
                    Button("Delete All My Data", role: .destructive) { erasing = true }
                }
            }
            .navigationTitle("Settings")
            .onAppear { UIApplication.shared.isIdleTimerDisabled = awake }
            .confirmationDialog("Delete routes, history, settings and pairing file?", isPresented: $erasing, titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) {
                    simulator.stop()
                    route.stops = []
                    route.resetComputed()
                    simulator.removePairingFile()
                    if let id = Bundle.main.bundleIdentifier {
                        UserDefaults.standard.removePersistentDomain(forName: id)
                    }
                    toast.show("All data cleared", icon: "trash")
                }
            }
        }
    }
}
