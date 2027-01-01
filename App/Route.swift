import CoreLocation
import MapKit

enum TravelPreset: String, CaseIterable, Identifiable {
    case walk, bike, city, highway
    var id: String { rawValue }
    var label: String {
        switch self {
        case .walk: return "Walk"
        case .bike: return "Bike"
        case .city: return "City"
        case .highway: return "Highway"
        }
    }
    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .bike: return "bicycle"
        case .city: return "car.fill"
        case .highway: return "road.lanes"
        }
    }
    var kmh: Double {
        switch self {
        case .walk: return 5
        case .bike: return 16
        case .city: return 45
        case .highway: return 100
        }
    }
}

@MainActor
final class RouteEngine: ObservableObject {
    @Published var stops: [CLLocationCoordinate2D] = []
    @Published var path: [CLLocationCoordinate2D] = []
    @Published var kmh = UserDefaults.standard.object(forKey: "kmh") as? Double ?? 40.0 {
        didSet { UserDefaults.standard.set(kmh, forKey: "kmh") }
    }
    @Published var dwell = UserDefaults.standard.object(forKey: "dwell") as? Double ?? 15.0 {
        didSet { UserDefaults.standard.set(dwell, forKey: "dwell") }
    }
    @Published var randomDwell = UserDefaults.standard.object(forKey: "randomDwell") as? Bool ?? false {
        didSet { UserDefaults.standard.set(randomDwell, forKey: "randomDwell") }
    }
    @Published var randomDwellMin = UserDefaults.standard.object(forKey: "randomDwellMin") as? Double ?? 50.0 {
        didSet {
            let value = min(max(randomDwellMin, 0), 200)
            if value != randomDwellMin { randomDwellMin = value }
            if randomDwellMax < value { randomDwellMax = value }
            UserDefaults.standard.set(value, forKey: "randomDwellMin")
        }
    }
    @Published var randomDwellMax = UserDefaults.standard.object(forKey: "randomDwellMax") as? Double ?? 150.0 {
        didSet {
            let value = min(max(randomDwellMax, 0), 200)
            if value != randomDwellMax { randomDwellMax = value }
            if randomDwellMin > value { randomDwellMin = value }
            UserDefaults.standard.set(value, forKey: "randomDwellMax")
        }
    }
    @Published var randomSpeed = UserDefaults.standard.object(forKey: "randomSpeed") as? Bool ?? false {
        didSet { UserDefaults.standard.set(randomSpeed, forKey: "randomSpeed") }
    }
    @Published var randomSpeedMin = UserDefaults.standard.object(forKey: "randomSpeedMin") as? Double ?? 80.0 {
        didSet {
            let value = min(max(randomSpeedMin, 10), 200)
            if value != randomSpeedMin { randomSpeedMin = value }
            if randomSpeedMax < value { randomSpeedMax = value }
            UserDefaults.standard.set(value, forKey: "randomSpeedMin")
        }
    }
    @Published var randomSpeedMax = UserDefaults.standard.object(forKey: "randomSpeedMax") as? Double ?? 120.0 {
        didSet {
            let value = min(max(randomSpeedMax, 10), 200)
            if value != randomSpeedMax { randomSpeedMax = value }
            if randomSpeedMin > value { randomSpeedMin = value }
            UserDefaults.standard.set(value, forKey: "randomSpeedMax")
        }
    }
    @Published var randomSpeedInterval = UserDefaults.standard.object(forKey: "randomSpeedInterval") as? Double ?? 20.0 {
        didSet {
            let value = min(max(randomSpeedInterval, 1), 300)
            if value != randomSpeedInterval { randomSpeedInterval = value }
            UserDefaults.standard.set(value, forKey: "randomSpeedInterval")
        }
    }
    @Published var traffic = UserDefaults.standard.object(forKey: "traffic") as? Bool ?? false {
        didSet { UserDefaults.standard.set(traffic, forKey: "traffic") }
    }
    @Published var roads = UserDefaults.standard.object(forKey: "roads") as? Bool ?? true {
        didSet { UserDefaults.standard.set(roads, forKey: "roads") }
    }
    @Published var walking = UserDefaults.standard.object(forKey: "walking") as? Bool ?? false {
        didSet { UserDefaults.standard.set(walking, forKey: "walking") }
    }
    @Published var bounce = UserDefaults.standard.object(forKey: "bounce") as? Bool ?? false {
        didSet { UserDefaults.standard.set(bounce, forKey: "bounce") }
    }
    @Published var loop = UserDefaults.standard.object(forKey: "loop") as? Bool ?? false {
        didSet { UserDefaults.standard.set(loop, forKey: "loop") }
    }
    @Published var jitter = UserDefaults.standard.object(forKey: "jitter") as? Bool ?? false {
        didSet { UserDefaults.standard.set(jitter, forKey: "jitter") }
    }
    @Published var paused = false
    @Published var info = ""
    @Published var speedNow = 0.0
    @Published var left = 0.0
    @Published var eta = 0.0
    @Published var total = 0.0
    @Published var headingNow = 0.0
    @Published var progress = 0.0
    @Published var arrived = false

    private var stopAt: Set<Int> = []
    private var next = 1
    private var here = CLLocationCoordinate2D()
    private var speed = 0.0, wait = 0.0, phase = 0.0, factor = 1.0
    private var speedPhase = 0.0, speedFactor = 1.0
    private var buildGeneration = 0

    func applyPreset(_ preset: TravelPreset) {
        kmh = preset.kmh
        walking = (preset == .walk)
    }

    func cancelBuild() {
        buildGeneration += 1
    }

    func resetComputed() {
        cancelBuild()
        path = []
        info = ""
        total = 0
        left = 0
        eta = 0
        progress = 0
        speedNow = 0
        arrived = false
    }

    func loadImportedPath(_ coords: [CLLocationCoordinate2D]) {
        guard !coords.isEmpty else { return }
        cancelBuild()
        if coords.count == 1 {
            stops = coords
            resetComputed()
            return
        }
        if coords.count <= 12 {
            stops = coords
        } else {
            let step = Double(coords.count - 1) / 11.0
            stops = (0..<12).map { coords[Int((Double($0) * step).rounded())] }
        }
        path = coords
        stopAt = [coords.count - 1]
        recomputeTotals()
        restart()
        info = "Imported \(coords.count) points"
    }

    func build() async -> Bool {
        buildGeneration += 1
        let generation = buildGeneration
        let points = stops
        guard points.count > 1 else {
            info = "Add at least 2 stops"
            return false
        }
        if path.count > points.count && !roads {
            recomputeTotals()
            restart()
            return true
        }
        var full = [points[0]]
        var marks: Set<Int> = []
        for (a, b) in zip(points, points.dropFirst()) {
            var leg = [a, b]
            if roads {
                let request = MKDirections.Request()
                request.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
                request.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
                request.transportType = walking ? .walking : .automobile
                guard let line = try? await MKDirections(request: request).calculate().routes.first?.polyline else {
                    guard generation == buildGeneration else { return false }
                    info = "No road route found. Turn off Follow roads for straight lines."
                    return false
                }
                guard generation == buildGeneration else { return false }
                leg = UnsafeBufferPointer(start: line.points(), count: line.pointCount).map(\.coordinate)
            }
            full += leg
            marks.insert(full.count - 1)
        }
        guard generation == buildGeneration else { return false }
        path = full
        stopAt = marks
        recomputeTotals()
        restart()
        return true
    }

    private func recomputeTotals() {
        total = zip(path, path.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
        left = total
        progress = 0
        eta = total / max(kmh / 3.6, 0.1) + Double(max(stopAt.count - 1, 0)) * dwell
    }

    private func restart() {
        guard let first = path.first else { return }
        here = first
        next = 1
        speed = 0
        wait = 0
        phase = 0
        speedPhase = 0
        speedFactor = 1
        paused = false
        arrived = false
        progress = 0
        if path.count > 1 {
            headingNow = Self.bearing(from: path[0], to: path[1])
        }
    }

    private func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        MKMapPoint(a).distance(to: MKMapPoint(b))
    }

    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    func advance(_ dt: TimeInterval) -> CLLocationCoordinate2D {
        if paused || path.isEmpty {
            speed = 0
            speedNow = 0
        } else if wait > 0 {
            wait -= dt
            speed = 0
            speedNow = 0
            info = "Waiting at stop: \(max(0, Int(wait))) s"
        } else if next < path.count {
            drive(dt)
        } else if bounce {
            let end = path.count - 1
            path.reverse()
            stopAt = Set(stopAt.map { end - $0 }.filter { $0 > 0 } + [end])
            restart()
        } else if loop {
            restart()
        } else {
            speed = 0
            speedNow = 0
            left = 0
            eta = 0
            progress = 1
            arrived = true
            info = "Arrived"
        }
        guard jitter else { return here }
        let d = 0.00002
        return .init(
            latitude: here.latitude + .random(in: -d...d),
            longitude: here.longitude + .random(in: -d...d)
        )
    }

    private func drive(_ dt: TimeInterval) {
        if randomSpeed {
            speedPhase -= dt
            if speedPhase <= 0 {
                let lower = min(randomSpeedMin, randomSpeedMax) / 100
                let upper = max(randomSpeedMin, randomSpeedMax) / 100
                speedFactor = .random(in: lower...upper)
                speedPhase = randomSpeedInterval
            }
        } else {
            speedFactor = 1
            speedPhase = 0
        }
        if traffic {
            phase -= dt
            if phase <= 0 {
                switch Int.random(in: 0..<10) {
                case 0, 1: factor = 0; phase = .random(in: 5...25)
                case 2...4: factor = .random(in: 0.15...0.45); phase = .random(in: 8...22)
                default: factor = .random(in: 0.75...1.12); phase = .random(in: 15...50)
                }
            }
        } else {
            factor = 1
        }
        let goal = kmh / 3.6 * factor * speedFactor
        let rate = (walking ? 1.2 : 3.2) * dt
        speed += max(-rate, min(rate, goal - speed))
        var budget = speed * dt

        while budget > 0, next < path.count {
            let gap = distance(here, path[next])
            if gap > 0.1 { headingNow = Self.bearing(from: here, to: path[next]) }
            if gap <= budget {
                budget -= gap
                here = path[next]
                if stopAt.contains(next) {
                    if randomDwell {
                        let lower = min(randomDwellMin, randomDwellMax) / 100
                        let upper = max(randomDwellMin, randomDwellMax) / 100
                        wait = dwell * .random(in: lower...upper)
                    } else {
                        wait = dwell
                    }
                    speed = 0
                    budget = 0
                }
                next += 1
            } else {
                let f = budget / gap
                here.latitude += (path[next].latitude - here.latitude) * f
                here.longitude += (path[next].longitude - here.longitude) * f
                budget = 0
            }
        }

        var remaining = 0.0
        var from = here
        for p in path.dropFirst(next) { remaining += distance(from, p); from = p }
        let waits = stopAt.filter { $0 >= next && $0 < path.count - 1 }.count
        let pace = max(kmh / 3.6 * (traffic ? 0.69 : 1), 0.1)
        let newEta = remaining / pace + Double(waits) * dwell

        speedNow = speed
        left = remaining
        eta = newEta
        if total > 0 { progress = min(1, max(0, (total - remaining) / total)) }

        let useMiles = UserDefaults.standard.bool(forKey: "mph")
        let sText = String(format: "%.0f %@", speed * (useMiles ? 2.237 : 3.6), useMiles ? "mph" : "km/h")
        let dText = String(format: "%.1f %@", remaining / (useMiles ? 1609.34 : 1000.0), useMiles ? "mi" : "km")
        info = "\(sText) · \(dText) left · ~\(Int((newEta / 60).rounded(.up))) min"
    }

    var saved: [String: [[Double]]] {
        UserDefaults.standard.dictionary(forKey: "routes") as? [String: [[Double]]] ?? [:]
    }

    func save(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !stops.isEmpty else { return }
        var all = saved
        all[trimmed] = stops.map { [$0.latitude, $0.longitude] }
        UserDefaults.standard.set(all, forKey: "routes")
        objectWillChange.send()
    }

    func saveCoordinates(_ name: String, coordinates: [CLLocationCoordinate2D]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !coordinates.isEmpty else { return }
        var all = saved
        all[trimmed] = coordinates.map { [$0.latitude, $0.longitude] }
        UserDefaults.standard.set(all, forKey: "routes")
        objectWillChange.send()
    }

    func delete(_ name: String) {
        var all = saved
        all[name] = nil
        UserDefaults.standard.set(all, forKey: "routes")
        objectWillChange.send()
    }

    func rename(_ oldName: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != oldName else { return }
        var all = saved
        guard let value = all[oldName], all[trimmed] == nil else { return }
        all[trimmed] = value
        all[oldName] = nil
        UserDefaults.standard.set(all, forKey: "routes")
        objectWillChange.send()
    }

    func duplicate(_ name: String) {
        var all = saved
        guard let value = all[name] else { return }
        var copyName = "\(name) Copy"
        var n = 2
        while all[copyName] != nil { copyName = "\(name) Copy \(n)"; n += 1 }
        all[copyName] = value
        UserDefaults.standard.set(all, forKey: "routes")
        objectWillChange.send()
    }

    func load(_ name: String) {
        stops = (saved[name] ?? []).map { .init(latitude: $0[0], longitude: $0[1]) }
        resetComputed()
    }
}
