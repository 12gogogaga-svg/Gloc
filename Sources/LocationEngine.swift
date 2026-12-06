import Foundation
import SwiftUI
import CoreLocation

@MainActor
final class LocationEngine: ObservableObject {
    enum Phase { case stopped, connecting, live }

    // MARK: State shown in the UI
    @Published var phase: Phase = .stopped
    @Published var coordinate: Coord?
    @Published var elapsed: TimeInterval = 0
    @Published var status = "Location stopped"
    @Published var errorText: String?
    @Published var hasPairingFile = false
    @Published var pace: Pace = .walk
    @Published var playingRoute = false
    @Published var routes: [SavedRoute] = []
    @Published var schedule: [ScheduledMove] = []

    // MARK: Private
    private let tunnelIP = "10.7.0.1" // LocalDevVPN loopback address
    private let keepAlive = KeepAlive()
    private var startedAt: Date?
    private var ticker: Timer?
    private var pushing = false

    // Joystick: x = east, y = north, each -1...1
    var joystick = CGVector.zero

    // Route playback
    private var routePath: [Coord] = []
    private var routeLoop = false
    private var routeDistance = 0.0
    private var routeLength = 0.0

    static var pairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pairing.plist")
    }

    init() {
        hasPairingFile = FileManager.default.fileExists(atPath: Self.pairingURL.path)
        if let d = UserDefaults.standard.data(forKey: "routes"),
           let r = try? JSONDecoder().decode([SavedRoute].self, from: d) { routes = r }
        if let d = UserDefaults.standard.data(forKey: "schedule"),
           let s = try? JSONDecoder().decode([ScheduledMove].self, from: d) { schedule = s }
        startTicker()
        if !schedule.isEmpty { keepAlive.start() }
    }

    // MARK: Pairing file
    func importPairingFile(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try data.write(to: Self.pairingURL, options: .atomic)
            hasPairingFile = true
            errorText = nil
        } catch {
            errorText = "Could not import the pairing file: \(error.localizedDescription)"
        }
    }

    // MARK: Connection
    private func connectIfNeeded() async -> Bool {
        if gloc_is_connected() == 1 { return true }
        guard let data = try? Data(contentsOf: Self.pairingURL) else {
            errorText = "Import your pairing file first (Setup)."
            return false
        }
        phase = .connecting
        status = "Connecting…"
        let ip = tunnelIP
        let rc: Int32 = await Task.detached {
            data.withUnsafeBytes { raw -> Int32 in
                let p = raw.bindMemory(to: UInt8.self).baseAddress
                return gloc_connect(p, data.count, ip)
            }
        }.value
        if rc != 0 {
            errorText = "Could not connect (\(rc)): \(String(cString: gloc_last_error())). Is LocalDevVPN connected and Developer Mode on?"
            phase = .stopped
            status = "Location stopped"
            return false
        }
        return true
    }

    // MARK: Actions
    /// Jump to a coordinate and keep it simulated.
    func move(to target: Coord) async {
        guard await connectIfNeeded() else { return }
        let lat = target.lat, lon = target.lon
        let rc: Int32 = await Task.detached { gloc_set(lat, lon) }.value
        if rc != 0 {
            errorText = "Could not set location: \(String(cString: gloc_last_error()))"
            phase = .stopped
            status = "Location stopped"
            return
        }
        errorText = nil
        coordinate = target
        if phase != .live {
            startedAt = Date()
            elapsed = 0
        }
        phase = .live
        status = "Location set"
        keepAlive.start()
    }

    func stop() async {
        stopRoute()
        joystick = .zero
        _ = await Task.detached { () -> Int32 in
            let rc = gloc_clear()
            gloc_disconnect()
            return rc
        }.value
        phase = .stopped
        status = "Location stopped"
        startedAt = nil
        coordinate = nil
        if schedule.isEmpty { keepAlive.stop() }
    }

    // Fire-and-forget updates for continuous movement. Drops a tick if one is still in flight.
    private func push(_ c: Coord) {
        coordinate = c
        guard !pushing else { return }
        pushing = true
        let lat = c.lat, lon = c.lon
        Task.detached { [weak self] in
            let rc = gloc_set(lat, lon)
            await MainActor.run {
                self?.pushing = false
                if rc != 0 {
                    self?.errorText = "Lost connection: \(String(cString: gloc_last_error()))"
                    self?.phase = .stopped
                    self?.status = "Location stopped"
                }
            }
        }
    }

    // MARK: Routes
    func saveRoute(name: String, points: [Coord]) {
        routes.append(SavedRoute(name: name, points: points))
        persist()
    }

    func deleteRoutes(at offsets: IndexSet) {
        routes.remove(atOffsets: offsets)
        persist()
    }

    func play(route: SavedRoute, loop: Bool) async {
        guard route.points.count > 1 else { return }
        await move(to: route.points[0])
        guard phase == .live else { return }
        routePath = route.points
        routeLoop = loop
        routeDistance = 0
        routeLength = zip(route.points, route.points.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
        playingRoute = true
    }

    func stopRoute() {
        playingRoute = false
        routePath = []
    }

    private func position(at distance: Double) -> Coord {
        var remaining = distance
        for (a, b) in zip(routePath, routePath.dropFirst()) {
            let d = Geo.distance(a, b)
            if remaining <= d || d == 0 {
                let t = d == 0 ? 0 : remaining / d
                return Coord(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
            }
            remaining -= d
        }
        return routePath.last ?? Coord(lat: 0, lon: 0)
    }

    // MARK: Schedule
    func addSchedule(_ item: ScheduledMove) {
        schedule.append(item)
        schedule.sort { $0.date < $1.date }
        persist()
        keepAlive.start()
    }

    func deleteSchedule(at offsets: IndexSet) {
        schedule.remove(atOffsets: offsets)
        persist()
        if schedule.isEmpty && phase != .live { keepAlive.stop() }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(routes) { UserDefaults.standard.set(d, forKey: "routes") }
        if let d = try? JSONEncoder().encode(schedule) { UserDefaults.standard.set(d, forKey: "schedule") }
    }

    // MARK: Ticker (0.5 s)
    private func startTicker() {
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        if let s = startedAt, phase == .live { elapsed = Date().timeIntervalSince(s) }

        // Due scheduled moves
        if let first = schedule.first, first.date <= Date() {
            schedule.removeFirst()
            persist()
            Task { await move(to: first.target) }
        }

        guard phase == .live, var here = coordinate else { return }
        let dt = 0.5

        if playingRoute {
            routeDistance += pace.speed * dt
            if routeDistance >= routeLength {
                if routeLoop { routeDistance = 0 } else {
                    push(routePath.last ?? here)
                    stopRoute()
                    return
                }
            }
            push(position(at: routeDistance))
            return
        }

        let v = joystick
        if v.dx != 0 || v.dy != 0 {
            let step = pace.speed * dt
            here = Geo.offset(here, east: Double(v.dx) * step, north: Double(v.dy) * step)
            push(here)
        }
    }
}
