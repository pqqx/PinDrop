import MapKit
import SwiftUI

struct MapScreen: View {
    @ObservedObject var simulator: LocationSimulator
    @ObservedObject var route: RouteEngine
    @ObservedObject var pro: ProManager
    @ObservedObject var toast: ToastCenter
    @Binding var tab: Int
    let onRequestSupporter: (ProFeature?) -> Void

    @AppStorage("mapStyleMode") private var mapStyleMode = 0
    @AppStorage("mapTapAction") private var mapTapAction = 0
    @AppStorage("mph") private var mph = false
    @AppStorage("accent") private var accent = 0

    @State private var search = ""
    @State private var results: [MKMapItem] = []
    @State private var camera = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var locator = CLLocationManager()
    @State private var building = false
    @State private var planningID = 0
    @State private var followPuck = false
    @State private var showJoystick = false
    @State private var pulse = false
    @State private var isSearching = false
    @State private var showSavePrompt = false
    @State private var saveName = ""

    private var accentColor: Color { Theme.color(for: accent) }

    private var mapStyle: MapStyle {
        switch mapStyleMode {
        case 1: return .hybrid(elevation: .realistic)
        case 2: return .imagery(elevation: .realistic)
        default: return .standard(elevation: .realistic)
        }
    }

    private var mapStyleIcon: String {
        switch mapStyleMode {
        case 1: return "globe.asia.australia.fill"
        case 2: return "camera.metering.center.weighted"
        default: return "map.fill"
        }
    }

    var body: some View {
        ZStack {
            MapReader { proxy in
                Map(position: $camera) {
                    UserAnnotation()

                    ForEach(route.stops.indices, id: \.self) { i in
                        Annotation("Stop \(i + 1)", coordinate: route.stops[i]) {
                            ZStack {
                                Circle()
                                    .fill(accentColor)
                                    .frame(width: 28, height: 28)
                                    .shadow(color: accentColor.opacity(0.45), radius: 5, y: 2)
                                Circle()
                                    .strokeBorder(.white, lineWidth: 2)
                                    .frame(width: 28, height: 28)
                                Text("\(i + 1)")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                            }
                        }
                    }

                    if route.path.count > 1 {
                        MapPolyline(coordinates: route.path)
                            .stroke(
                                LinearGradient(
                                    colors: [accentColor, accentColor.opacity(0.7)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                            )
                    }

                    if let c = simulator.current {
                        Annotation("Simulated", coordinate: c) {
                            SimulatedPuckView(
                                color: simulator.status == "Simulating" || simulator.status == "Joystick" ? .green : .orange,
                                heading: simulator.isJoystick ? simulator.headingDegrees : route.headingNow,
                                pulse: pulse
                            )
                        }
                    }
                }
                .mapStyle(mapStyle)
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .onTapGesture { point in
                    if !results.isEmpty {
                        withAnimation(.easeOut(duration: 0.2)) { results = [] }
                    } else if let c = proxy.convert(point, from: .local) {
                        destinationSelected(c)
                    }
                }
            }

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    mapUtilityRail
                        .padding(.trailing, 12)
                        .padding(.bottom, showJoystick ? 210 : 12)
                }
            }

            if showJoystick && simulator.active {
                VStack {
                    Spacer()
                    VirtualJoystickView(accent: accentColor, speedKMH: $route.kmh, mph: mph) { dx, dy in
                        simulator.setJoystickVector(dx: dx, dy: dy, speedKMH: route.kmh)
                    }
                    .padding(.bottom, 8)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
        }
        .safeAreaInset(edge: .top) { searchCard }
        .safeAreaInset(edge: .bottom) { controlCard }
        .overlay(alignment: .top) {
            if building {
                Label("Planning route…", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 70)
            }
        }
        .onAppear {
            locator.requestWhenInUseAuthorization()
            locator.startUpdatingLocation()
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: simulator.current?.latitude) { _, _ in
            guard followPuck, let c = simulator.current else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                camera = .camera(MapCamera(centerCoordinate: c, distance: 1100))
            }
        }
        .onChange(of: simulator.active) { _, isActive in
            if !isActive {
                showJoystick = false
                cancelPlanning()
            }
        }
        .onChange(of: simulator.stopping) { _, stopping in
            if stopping { cancelPlanning() }
        }
        .sensoryFeedback(.success, trigger: simulator.current != nil)
        .sensoryFeedback(.impact, trigger: route.stops.count)
        .alert("Save to Library", isPresented: $showSavePrompt) {
            TextField("e.g. Morning walk", text: $saveName)
            Button("Save") {
                route.save(saveName)
                toast.show("Saved \"\(saveName)\"", icon: "bookmark.fill")
                saveName = ""
            }
            .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) { saveName = "" }
        } message: {
            Text("Save \(route.stops.count) pin\(route.stops.count == 1 ? "" : "s") for quick access later.")
        }
    }

    private var searchCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: isSearching ? "hourglass" : "magnifyingglass")
                    .foregroundStyle(accentColor)
                TextField("Search places, coords, or Maps link", text: $search)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await find() } }
                if !search.isEmpty {
                    Button { search = ""; results = [] } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
                Button {
                    if let clip = UIPasteboard.general.string,
                       let coord = GPXTools.parseCoordinateText(clip) {
                        show(coord)
                        toast.show("Pasted coordinate", icon: "doc.on.clipboard")
                    } else {
                        toast.show("No coordinates on clipboard", icon: "exclamationmark.triangle.fill")
                    }
                } label: {
                    Image(systemName: "doc.on.clipboard").font(.subheadline)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            if !results.isEmpty {
                Divider().padding(.horizontal, 12)
                ForEach(results, id: \.self) { item in
                    Button { show(item.placemark.coordinate) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "mappin.circle.fill")
                                .foregroundStyle(accentColor)
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Place")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(item.placemark.title ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    if item != results.last { Divider().padding(.leading, 44) }
                }
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.24), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var mapUtilityRail: some View {
        VStack(spacing: 10) {
            railButton(icon: mapStyleIcon, active: false) {
                mapStyleMode = (mapStyleMode + 1) % 3
                toast.show(["Standard map", "Hybrid map", "Satellite imagery"][mapStyleMode], icon: mapStyleIcon, duration: 1.2)
            }
            railButton(icon: followPuck ? "location.fill" : "location", active: followPuck) {
                followPuck.toggle()
                if followPuck, let c = simulator.current {
                    withAnimation { camera = .camera(MapCamera(centerCoordinate: c, distance: 1100)) }
                } else if !followPuck {
                    withAnimation { camera = .userLocation(fallback: .automatic) }
                }
            }
            if !route.stops.isEmpty {
                railButton(icon: "scope", active: false) {
                    withAnimation { camera = .automatic }
                }
            }
            if simulator.active && !simulator.isRoute {
                railButton(icon: pro.isUnlocked(.joystick) ? "gamecontroller.fill" : "sparkles", active: showJoystick) {
                    guard pro.isUnlocked(.joystick) else {
                        onRequestSupporter(.joystick)
                        return
                    }
                    cancelPlanning()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        showJoystick.toggle()
                        if showJoystick, let c = simulator.current ?? route.stops.first {
                            simulator.startJoystick(from: c, speedKMH: route.kmh)
                        } else {
                            simulator.stopJoystick()
                        }
                    }
                }
            }
        }
    }

    private func railButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? .white : .primary)
                .frame(width: 42, height: 42)
                .background(active ? AnyShapeStyle(accentColor) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
        }
    }

    private var badge: (String, Color) {
        if simulator.stopFailed { return ("Stop failed", .red) }
        if simulator.stopping { return ("Stopping…", .orange) }
        if !simulator.useExternalVPN && simulator.active && simulator.vpnState.isError { return ("VPN Error", .red) }
        if !simulator.useExternalVPN && simulator.active && simulator.vpnState != .on { return ("Starting VPN", .orange) }
        if simulator.status.hasPrefix("Disconnected") { return ("Disconnected", .red) }
        if simulator.active {
            if simulator.current == nil { return ("Connecting", .orange) }
            if simulator.isJoystick { return ("Joystick", .green) }
            return (route.paused && simulator.isRoute ? "Paused" : "Simulating", route.paused && simulator.isRoute ? .orange : .green)
        }
        return simulator.hasPairing ? ("Ready", .secondary) : ("Setup Needed", .orange)
    }

    private var controlCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ZStack {
                        if simulator.active && simulator.current != nil {
                            Circle()
                                .fill(badge.1.opacity(0.35))
                                .frame(width: 16, height: 16)
                                .scaleEffect(pulse ? 1.28 : 0.78)
                        }
                        Circle().fill(badge.1).frame(width: 9, height: 9)
                    }
                    Text(badge.0).font(.subheadline.bold())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(badge.1.opacity(0.14), in: Capsule())

                if simulator.active {
                    Text(simulator.uptimeText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let c = simulator.current ?? route.stops.last {
                    Button {
                        UIPasteboard.general.string = String(format: "%.6f, %.6f", c.latitude, c.longitude)
                        toast.show("Copied coordinates", icon: "doc.on.doc.fill")
                    } label: {
                        HStack(spacing: 4) {
                            Text(String(format: "%.4f, %.4f", c.latitude, c.longitude))
                                .font(.caption.monospacedDigit())
                            Image(systemName: "doc.on.doc").font(.caption2)
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Picker("Map tap", selection: $mapTapAction) {
                Text("Teleport").tag(0)
                Text("Move here").tag(1)
            }
            .pickerStyle(.segmented)

            if simulator.status.hasPrefix("Disconnected") || simulator.stopFailed {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(simulator.status).lineLimit(2)
                }
                .font(.caption)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }

            if !route.stops.isEmpty || simulator.active {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(TravelPreset.allCases) { preset in
                            let selected = abs(route.kmh - preset.kmh) < 1.5
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    route.applyPreset(preset)
                                }
                            } label: {
                                Label(preset.label, systemImage: preset.icon)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(selected ? AnyShapeStyle(accentColor) : AnyShapeStyle(Color.secondary.opacity(0.14)), in: Capsule())
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                        }
                    }
                }
            }

            if route.total > 0 {
                VStack(spacing: 8) {
                    ProgressView(value: route.progress).tint(accentColor)
                    HStack(spacing: 8) {
                        tile("Speed", String(format: "%.0f %@", route.speedNow * (mph ? 2.237 : 3.6), mph ? "mph" : "km/h"), icon: "speedometer")
                        tile("Left", String(format: "%.1f %@", route.left / (mph ? 1609.34 : 1000.0), mph ? "mi" : "km"), icon: "point.topleft.down.to.point.bottomright.curvepath")
                        tile("ETA", "\(Int((route.eta / 60).rounded(.up))) min", icon: "clock")
                    }
                }
            }

            if !route.info.isEmpty && (route.total == 0 || route.info.hasPrefix("Waiting") || route.info == "Arrived" || route.info.hasPrefix("Imported")) {
                Text(route.info).font(.caption).foregroundStyle(.secondary)
            }

            if simulator.active { activeButtons } else { idleButtons }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.24), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private func tile(_ title: String, _ value: String, icon: String) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.caption2).foregroundStyle(accentColor)
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            Text(value).font(.headline.bold().monospacedDigit()).minimumScaleFactor(0.7).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }

    private func big(_ title: String, _ icon: String, tint: Color? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint ?? accentColor)
        .controlSize(.large)
    }

    @ViewBuilder private var activeButtons: some View {
        if simulator.stopping {
            Button {} label: {
                Label("Stopping…", systemImage: "hourglass").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(true)
        } else if simulator.stopFailed {
            big("Retry stop", "stop.fill", tint: .red) { simulator.stop() }
        } else if !simulator.useExternalVPN && simulator.vpnState.isError {
            HStack(spacing: 10) {
                big("Retry VPN", "wifi.exclamationmark", tint: .orange) { simulator.vpn.start() }
                big("Stop", "stop.fill", tint: .red) { simulator.stop(); route.resetComputed() }
            }
        } else {
            HStack(spacing: 10) {
                if simulator.isRoute {
                    big(route.paused ? "Resume" : "Pause", route.paused ? "play.fill" : "pause.fill") {
                        route.paused.toggle()
                    }
                } else {
                    big(
                        pro.isUnlocked(.joystick) ? (showJoystick ? "Hide Stick" : "Joystick") : "Joystick ✨",
                        "gamecontroller.fill",
                        tint: showJoystick ? .green : accentColor
                    ) {
                        guard pro.isUnlocked(.joystick) else {
                            onRequestSupporter(.joystick)
                            return
                        }
                        cancelPlanning()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            showJoystick.toggle()
                            if showJoystick, let c = simulator.current ?? route.stops.first {
                                simulator.startJoystick(from: c, speedKMH: route.kmh)
                            } else {
                                simulator.stopJoystick()
                            }
                        }
                    }
                }
                big("Stop", "stop.fill", tint: .red) {
                    showJoystick = false
                    cancelPlanning()
                    simulator.stop()
                    route.resetComputed()
                }
            }
        }
    }

    @ViewBuilder private var idleButtons: some View {
        if !simulator.hasPairing {
            big("Finish setup", "wrench.and.screwdriver.fill", tint: .orange) { tab = 2 }
        } else if route.stops.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "hand.tap.fill").foregroundStyle(accentColor)
                Text(mapTapAction == 1 ? "Tap a destination to move there using the current speed and route settings." : "Tap anywhere on the map or search to drop a pin.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else {
            if route.stops.count == 1 {
                if mapTapAction == 1 {
                    big("Move here", "location.north.line") {
                        guard let destination = route.stops.first else { return }
                        move(to: destination)
                    }
                    .disabled(building)
                } else {
                    big("Teleport here", "location.fill") {
                        History.add(route.stops)
                        simulator.start(route.stops[0])
                        toast.show("Teleporting…", icon: "location.fill")
                    }
                }
            } else {
                big(building ? "Planning…" : "Start route (\(route.stops.count))", "play.fill") {
                    plan(start: true)
                }
                .disabled(building)
            }
            HStack(spacing: 16) {
                Button {
                    cancelPlanning()
                    _ = route.stops.popLast()
                    route.resetComputed()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                Button {
                    if pro.canSaveMore(currentCount: route.stops.count == 1 ? route.saved.count : route.saved.count) {
                        showSavePrompt = true
                    } else {
                        onRequestSupporter(.unlimitedSaved)
                    }
                } label: {
                    Label("Save", systemImage: "bookmark")
                }
                if route.stops.count > 1 {
                    Button { plan(start: false) } label: {
                        Label("Preview", systemImage: "eye")
                    }
                }
                Spacer()
                Button(role: .destructive) {
                    route.stops = []
                    route.resetComputed()
                } label: {
                    Image(systemName: "trash")
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 4)
        }
    }

    private func cancelPlanning() {
        planningID += 1
        building = false
        route.cancelBuild()
    }

    private func plan(start: Bool) {
        guard !building else { return }
        planningID += 1
        let request = planningID
        building = true
        Task {
            defer {
                if request == planningID { building = false }
            }
            let built = await route.build()
            guard request == planningID, built else { return }
            if start {
                History.add(route.stops)
                simulator.startRoute(from: route.path[0]) { route.advance($0) }
                toast.show("Route started", icon: "play.fill")
            } else {
                withAnimation { camera = .automatic }
            }
        }
    }

    private func destinationSelected(_ c: CLLocationCoordinate2D) {
        guard !building else { return }
        if mapTapAction == 1 {
            move(to: c)
        } else if simulator.active {
            showJoystick = false
            if simulator.isJoystick { simulator.stopJoystick() }
            simulator.moveTo(c)
            route.resetComputed()
            toast.show("Teleported!", icon: "location.fill")
        } else {
            route.stops.append(c)
            route.resetComputed()
        }
    }

    private func move(to destination: CLLocationCoordinate2D) {
        guard !building, !simulator.stopping else { return }
        guard simulator.hasPairing else {
            tab = 2
            toast.show("Finish connection setup before starting a route", icon: "wrench.and.screwdriver.fill")
            return
        }
        guard let start = simulator.currentOrTarget ?? locator.location?.coordinate else {
            toast.show("Current location unavailable. Enable location access or drop a start pin first.", icon: "exclamationmark.triangle.fill")
            return
        }
        showJoystick = false
        if simulator.isJoystick { simulator.stopJoystick() }
        route.stops = [start, destination]
        route.resetComputed()
        planningID += 1
        let request = planningID
        building = true
        if simulator.isRoute { route.paused = true }
        Task {
            defer {
                if request == planningID { building = false }
            }
            let built = await route.build()
            guard request == planningID else { return }
            guard built else {
                guard !route.info.isEmpty else { return }
                simulator.holdPosition()
                toast.show(route.info, icon: "exclamationmark.triangle.fill")
                return
            }
            History.add(route.stops)
            simulator.startRoute(from: route.path[0]) { route.advance($0) }
            toast.show("Moving to destination", icon: "location.north.line")
        }
    }

    private func show(_ c: CLLocationCoordinate2D) {
        destinationSelected(c)
        results = []
        search = ""
        withAnimation {
            camera = .region(.init(center: c, latitudinalMeters: 1800, longitudinalMeters: 1800))
        }
    }

    private func find() async {
        if let parsed = GPXTools.parseCoordinateText(search) {
            show(parsed)
            return
        }
        isSearching = true
        defer { isSearching = false }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = search
        let found = try? await MKLocalSearch(request: request).start().mapItems
        withAnimation(.easeOut(duration: 0.2)) {
            results = Array((found ?? []).prefix(5))
        }
        route.info = results.isEmpty ? "No places found" : ""
    }
}

private struct SimulatedPuckView: View {
    let color: Color
    let heading: Double
    let pulse: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.22))
                .frame(width: 50, height: 50)
                .scaleEffect(pulse ? 1.2 : 0.84)
            Image(systemName: "location.north.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(color.opacity(0.9))
                .offset(y: -18)
                .rotationEffect(.degrees(heading))
            Circle()
                .fill(.white)
                .frame(width: 22, height: 22)
                .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
            Circle().fill(color).frame(width: 14, height: 14)
        }
    }
}

private struct VirtualJoystickView: View {
    let accent: Color
    @Binding var speedKMH: Double
    let mph: Bool
    let onVector: (Double, Double) -> Void

    @State private var knob: CGSize = .zero
    private let baseRadius: CGFloat = 62
    private let knobRadius: CGFloat = 24

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { speedKMH = max(2, speedKMH - 5) } label: {
                    Image(systemName: "minus.circle.fill").font(.title3)
                }
                Text(String(format: "%.0f %@", mph ? speedKMH / 1.609 : speedKMH, mph ? "mph" : "km/h"))
                    .font(.caption.bold().monospacedDigit())
                    .frame(minWidth: 64)
                Button { speedKMH = min(200, speedKMH + 5) } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())

            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: baseRadius * 2, height: baseRadius * 2)
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: .black.opacity(0.2), radius: 10, y: 5)
                VStack {
                    Text("N").font(.caption2.bold()).foregroundStyle(.secondary)
                    Spacer()
                    Text("S").font(.caption2.bold()).foregroundStyle(.secondary)
                }
                .frame(height: baseRadius * 2 - 14)
                HStack {
                    Text("W").font(.caption2.bold()).foregroundStyle(.secondary)
                    Spacer()
                    Text("E").font(.caption2.bold()).foregroundStyle(.secondary)
                }
                .frame(width: baseRadius * 2 - 14)
                Circle()
                    .fill(LinearGradient(colors: [accent, accent.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: knobRadius * 2, height: knobRadius * 2)
                    .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1.5))
                    .shadow(color: accent.opacity(0.5), radius: 6, y: 3)
                    .offset(knob)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let maxDist = baseRadius - knobRadius * 0.4
                        let dx = value.translation.width
                        let dy = value.translation.height
                        let dist = hypot(dx, dy)
                        if dist <= maxDist { knob = value.translation }
                        else { let s = maxDist / max(dist, 0.001); knob = CGSize(width: dx * s, height: dy * s) }
                        onVector(Double(knob.width / maxDist), Double(-knob.height / maxDist))
                    }
                    .onEnded { _ in
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) { knob = .zero }
                        onVector(0, 0)
                    }
            )
        }
    }
}
