import SwiftUI
import MapKit

struct RootView: View {
    @EnvironmentObject var engine: LocationEngine

    @State private var camera: MapCameraPosition = .automatic
    @State private var pin: Coord?
    @State private var pinName = ""
    @State private var showSearch = false
    @State private var showSetup = false
    @State private var showRoutes = false
    @State private var showSchedule = false
    @State private var joystickOn = false
    @State private var drawing = false
    @State private var draft: [Coord] = []
    @State private var routeName = ""

    var body: some View {
        ZStack {
            MapReader { proxy in
                Map(position: $camera) {
                    if let c = engine.coordinate {
                        Annotation("", coordinate: c.cl) {
                            Circle().fill(.blue).frame(width: 16, height: 16)
                                .overlay(Circle().stroke(.white, lineWidth: 3))
                        }
                    }
                    if let p = pin {
                        Marker(pinName.isEmpty ? "Pin" : pinName, coordinate: p.cl)
                    }
                    if draft.count > 1 {
                        MapPolyline(coordinates: draft.map { $0.cl }).stroke(.cyan, lineWidth: 4)
                    }
                    ForEach(draft.indices, id: \.self) { i in
                        Annotation("", coordinate: draft[i].cl) {
                            Circle().fill(.cyan).frame(width: 10, height: 10)
                        }
                    }
                }
                .mapStyle(.standard)
                .onTapGesture(count: 1, coordinateSpace: .local) { point in
                    guard let c = proxy.convert(point, from: .local) else { return }
                    if drawing {
                        draft.append(Coord(c))
                    } else {
                        pin = Coord(c)
                        pinName = ""
                    }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 12) {
                searchBar
                Spacer()
                if let err = engine.errorText {
                    Text(err)
                        .font(.footnote)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
                        .onTapGesture { engine.errorText = nil }
                }
                if joystickOn && engine.phase == .live {
                    JoystickPanel().environmentObject(engine)
                }
                bottomCard
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showSearch) {
            SearchSheet { name, coord in
                pin = coord
                pinName = name
                camera = .region(MKCoordinateRegion(center: coord.cl,
                                                   latitudinalMeters: 1500, longitudinalMeters: 1500))
            }
        }
        .sheet(isPresented: $showSetup) { SetupSheet().environmentObject(engine) }
        .sheet(isPresented: $showRoutes) {
            RoutesSheet(onDraw: {
                showRoutes = false
                drawing = true
                draft = []
                pin = nil
            }).environmentObject(engine)
        }
        .sheet(isPresented: $showSchedule) {
            ScheduleSheet(pin: pin, pinName: pinName).environmentObject(engine)
        }
        .onAppear { if !engine.hasPairingFile { showSetup = true } }
    }

    // MARK: Pieces
    private var searchBar: some View {
        HStack {
            Button { showSearch = true } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text("Where to?").foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(14)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)

            Button { showSetup = true } label: {
                Image(systemName: "gearshape.fill")
                    .padding(14)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var bottomCard: some View {
        if drawing {
            card {
                Text("Drawing route").font(.title3.bold())
                Text("Tap the map to add points (\(draft.count) so far).")
                    .foregroundStyle(.secondary)
                TextField("Route name", text: $routeName)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Undo") { if !draft.isEmpty { draft.removeLast() } }
                    Button("Cancel", role: .cancel) { drawing = false; draft = [] }
                    Spacer()
                    Button("Save") {
                        guard draft.count > 1 else { return }
                        engine.saveRoute(name: routeName.isEmpty ? "Route \(engine.routes.count + 1)" : routeName,
                                         points: draft)
                        drawing = false
                        draft = []
                        routeName = ""
                        showRoutes = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.count < 2)
                }
            }
        } else if let p = pin {
            card {
                HStack {
                    VStack(alignment: .leading) {
                        Text(pinName.isEmpty ? "Dropped pin" : pinName).font(.title2.bold())
                        Text(p.label).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { pin = nil } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .buttonStyle(.plain)
                }
                HStack {
                    Button { showSchedule = true } label: { Label("Schedule", systemImage: "calendar") }
                        .buttonStyle(.bordered)
                    Button { showRoutes = true } label: { Label("Routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                        .buttonStyle(.bordered)
                }
                Button {
                    Task { await engine.move(to: p); pin = nil }
                } label: {
                    Text("Move here").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white).foregroundStyle(.black)
            }
        } else {
            card {
                HStack {
                    if engine.phase == .live {
                        Label("Live", systemImage: "circle.fill").foregroundStyle(.cyan)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.white.opacity(0.1), in: Capsule())
                        Text(Geo.format(engine.elapsed)).font(.title3.monospacedDigit())
                    }
                    Spacer()
                }
                if let c = engine.coordinate {
                    Text(c.label).foregroundStyle(.secondary)
                }
                if engine.phase == .live {
                    Button {
                        Task { await engine.stop() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white).foregroundStyle(.black)
                }
                HStack {
                    Button { joystickOn.toggle() } label: { Label("Joystick", systemImage: "gamecontroller") }
                        .buttonStyle(.bordered)
                        .disabled(engine.phase != .live)
                    Button { showRoutes = true } label: { Label("Routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                        .buttonStyle(.bordered)
                    Button { showSchedule = true } label: { Label("Schedule", systemImage: "calendar") }
                        .buttonStyle(.bordered)
                }
                Label(engine.phase == .connecting ? "Connecting…" : engine.status, systemImage: "info.circle")
                    .font(.subheadline)
                if engine.phase == .stopped && !engine.hasPairingFile {
                    Text("Tap the gear to finish setup.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 28))
    }
}
