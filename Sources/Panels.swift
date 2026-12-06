import SwiftUI
import MapKit
import UniformTypeIdentifiers

// MARK: - Joystick
struct JoystickPanel: View {
    @EnvironmentObject var engine: LocationEngine
    @State private var knob = CGSize.zero
    private let radius: CGFloat = 60

    var body: some View {
        VStack(spacing: 10) {
            Picker("Pace", selection: $engine.pace) {
                ForEach(Pace.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            ZStack {
                Circle().fill(.white.opacity(0.08)).frame(width: radius * 2, height: radius * 2)
                Circle().fill(.white).frame(width: 52, height: 52).offset(knob)
                    .gesture(
                        DragGesture()
                            .onChanged { g in
                                let dx = g.translation.width, dy = g.translation.height
                                let len = max(1, sqrt(dx * dx + dy * dy))
                                let k = min(len, radius)
                                knob = CGSize(width: dx / len * k, height: dy / len * k)
                                engine.joystick = CGVector(dx: knob.width / radius, dy: -knob.height / radius)
                            }
                            .onEnded { _ in
                                knob = .zero
                                engine.joystick = .zero
                            }
                    )
            }
            .frame(height: radius * 2 + 8)
        }
        .padding(14)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 28))
    }
}

// MARK: - Search
struct SearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (String, Coord) -> Void
    @State private var text = ""
    @State private var results: [MKMapItem] = []

    var body: some View {
        NavigationStack {
            List(results, id: \.self) { item in
                Button {
                    onPick(item.name ?? "Place", Coord(item.placemark.coordinate))
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.name ?? "Place")
                        Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Where to?")
            .onSubmit(of: .search) { run() }
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func run() {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = text
        MKLocalSearch(request: req).start { response, _ in
            results = response?.mapItems ?? []
        }
    }
}

// MARK: - Setup
struct SetupSheet: View {
    @EnvironmentObject var engine: LocationEngine
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        NavigationStack {
            Form {
                Section("1. LocalDevVPN") {
                    Text("Install LocalDevVPN from the App Store and tap Connect. Keep it connected while you set a location.")
                }
                Section("2. Developer Mode") {
                    Text("Settings › Privacy & Security › Developer Mode (very bottom). Turn it on and restart.")
                }
                Section("3. Pairing file") {
                    HStack {
                        Image(systemName: engine.hasPairingFile ? "checkmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(engine.hasPairingFile ? .green : .secondary)
                        Text(engine.hasPairingFile ? "Pairing file imported" : "No pairing file yet")
                    }
                    Button("Import pairing file…") { picking = true }
                    Text("Use the same pairing file your sideloading tool made (a .plist or .mobiledevicepairing file).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Note") {
                    Text("Gloc only changes the location your own iPhone reports, using Apple's developer location simulation. Don't use it to deceive people or break an app's rules.")
                        .font(.footnote)
                }
            }
            .navigationTitle("Setup")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
                if case .success(let url) = result { engine.importPairingFile(from: url) }
            }
        }
    }
}

// MARK: - Routes
struct RoutesSheet: View {
    @EnvironmentObject var engine: LocationEngine
    @Environment(\.dismiss) private var dismiss
    @State private var loop = false
    let onDraw: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { onDraw() } label: { Label("Draw a new route", systemImage: "pencil.and.scribble") }
                    Picker("Pace", selection: $engine.pace) {
                        ForEach(Pace.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Loop", isOn: $loop)
                }
                Section("Saved routes") {
                    if engine.routes.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(engine.routes) { r in
                        Button {
                            Task { await engine.play(route: r, loop: loop) }
                            dismiss()
                        } label: {
                            HStack {
                                Text(r.name)
                                Spacer()
                                Text("\(r.points.count) pts").foregroundStyle(.secondary)
                                Image(systemName: "play.fill")
                            }
                        }
                    }
                    .onDelete { engine.deleteRoutes(at: $0) }
                }
                if engine.playingRoute {
                    Section { Button("Stop route", role: .destructive) { engine.stopRoute() } }
                }
            }
            .navigationTitle("Routes")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: - Schedule
struct ScheduleSheet: View {
    @EnvironmentObject var engine: LocationEngine
    @Environment(\.dismiss) private var dismiss
    let pin: Coord?
    let pinName: String
    @State private var date = Date().addingTimeInterval(600)

    var body: some View {
        NavigationStack {
            List {
                Section("New") {
                    if let pin {
                        Text(pinName.isEmpty ? pin.label : pinName)
                        DatePicker("When", selection: $date, in: Date()...)
                        Button("Add") {
                            engine.addSchedule(ScheduledMove(date: date,
                                                             name: pinName.isEmpty ? pin.label : pinName,
                                                             target: pin))
                        }
                    } else {
                        Text("Drop a pin on the map first, then open Schedule.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Upcoming") {
                    if engine.schedule.isEmpty { Text("Nothing scheduled").foregroundStyle(.secondary) }
                    ForEach(engine.schedule) { s in
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text(s.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { engine.deleteSchedule(at: $0) }
                }
                Section {
                    Text("Scheduled moves only run while Gloc is open or running in the background with LocalDevVPN connected.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Schedule")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
