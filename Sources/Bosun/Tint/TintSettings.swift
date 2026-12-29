import SwiftUI
import UniformTypeIdentifiers

struct TintSettings: View {
    @ObservedObject var module: TintModule

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            TintNowGroup(module: module)
            TintColorsGroup(module: module)
            TintScheduleGroup(module: module)
            TintOffGroup(module: module)
            TintDisplaysGroup(module: module)
            TintCompatibilityGroup(module: module)
        }
    }
}

// MARK: Now

private struct TintNowGroup: View {
    @ObservedObject var module: TintModule

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(TintCopy.headline(module)).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                    Text(TintCopy.state(module)).foregroundStyle(.secondary)
                    Spacer()
                    Text(TintCopy.next(module)).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                TintChart(timeline: module.timeline, strength: module.strength, marker: module.sweepDate)
                    .frame(height: 112)
                    .accessibilityLabel("Color temperature over today")
                HStack {
                    RowDetail(TintChart.eventSummary(module.timeline))
                    Spacer()
                    Button(module.sweepDate == nil ? "Preview 24 Hours" : "Stop Preview") { module.toggleDayPreview() }
                        .disabled(!module.isRunning || module.standby)
                        .help("Runs the next 24 hours of the schedule on screen in a few seconds")
                }
            }
            .padding(.vertical, 5)
        }
    }
}

/// The colour curve for the local day: the band shows the tint, the line the Kelvin value.
struct TintChart: View {
    let timeline: TintTimeline
    let strength: Double
    /// Pretend time while the 24-hour preview runs.
    var marker: Date?

    static func dayRange(around date: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return start...end
    }

    /// Kelvin at evenly spaced moments across `range` (both ends included).
    static func samples(_ timeline: TintTimeline, strength: Double, range: ClosedRange<Date>, count: Int) -> [Double] {
        let span = range.upperBound.timeIntervalSince(range.lowerBound)
        return (0..<count).map { i in
            let date = range.lowerBound.addingTimeInterval(span * Double(i) / Double(max(count - 1, 1)))
            return TintLevel.kelvin(scheduled: timeline.kelvin(at: date), strength: strength, offset: 0, active: true)
        }
    }

    @MainActor
    static func eventSummary(_ timeline: TintTimeline) -> String {
        let range = dayRange(around: Date())
        var parts: [String] = []
        let sun = timeline.schedule.mode == .sun
        for event in timeline.sunEvents(in: range) {
            parts.append("\(event.on ? (sun ? "Sunrise" : "Day") : (sun ? "Sunset" : "Evening")) \(TintCopy.time(event.date))")
        }
        if sun, parts.isEmpty { parts.append("No sunrise or sunset today") }
        if timeline.schedule.bedtimeEnabled {
            parts.append("Bedtime \(TintSchedule.clockString(timeline.schedule.bedtimeStartMinutes))")
            parts.append("Wake \(TintSchedule.clockString(timeline.schedule.wakeMinutes))")
        }
        return parts.joined(separator: "  ·  ")
    }

    static func color(_ kelvin: Double) -> Color {
        let m = ColorTemperature.multipliers(kelvin: kelvin)
        return Color(red: m.r, green: m.g, blue: m.b)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Canvas { graphics, size in
                draw(&graphics, size: size, now: context.date)
            }
        }
    }

    private func draw(_ graphics: inout GraphicsContext, size: CGSize, now: Date) {
        let range = Self.dayRange(around: now)
        let span = range.upperBound.timeIntervalSince(range.lowerBound)
        let axis: CGFloat = 16
        let plot = CGRect(x: 0, y: 0, width: size.width, height: size.height - axis)
        let columns = max(2, Int(plot.width / 2))
        let values = Self.samples(timeline, strength: strength, range: range, count: columns)
        func x(_ date: Date) -> CGFloat { plot.minX + plot.width * CGFloat(date.timeIntervalSince(range.lowerBound) / span) }
        func y(_ kelvin: Double) -> CGFloat {
            let low = ColorTemperature.range.lowerBound, high = ColorTemperature.range.upperBound
            return plot.maxY - 8 - (plot.height - 16) * CGFloat((kelvin - low) / (high - low))
        }

        // The band: each column painted in the colour white would have at that time.
        graphics.drawLayer { layer in
            layer.clip(to: Path(roundedRect: plot, cornerRadius: 6))
            let width = plot.width / CGFloat(columns)
            for (i, kelvin) in values.enumerated() {
                let rect = CGRect(x: plot.minX + CGFloat(i) * width, y: plot.minY, width: width + 0.5, height: plot.height)
                layer.fill(Path(rect), with: .color(Self.color(kelvin)))
            }
            // Hour grid.
            for hour in stride(from: 6, through: 18, by: 6) {
                let gx = plot.minX + plot.width * CGFloat(hour) / 24
                layer.stroke(Path { $0.move(to: CGPoint(x: gx, y: plot.minY)); $0.addLine(to: CGPoint(x: gx, y: plot.maxY)) },
                             with: .color(.black.opacity(0.10)), lineWidth: 1)
            }
            var curve = Path()
            for (i, kelvin) in values.enumerated() {
                let point = CGPoint(x: plot.minX + plot.width * CGFloat(i) / CGFloat(columns - 1), y: y(kelvin))
                if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            layer.stroke(curve, with: .color(.black.opacity(0.65)), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        graphics.stroke(Path(roundedRect: plot.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 6), with: .color(.primary.opacity(0.15)), lineWidth: 1)

        // Now (and the preview position while it runs).
        func mark(_ date: Date, solid: Bool) {
            var shown = date
            while shown > range.upperBound { shown = shown.addingTimeInterval(-span) }
            guard range.contains(shown) else { return }
            let mx = min(max(x(shown), plot.minX + 1), plot.maxX - 1)
            let kelvin = TintLevel.kelvin(scheduled: timeline.kelvin(at: date), strength: strength, offset: 0, active: true)
            graphics.stroke(Path { $0.move(to: CGPoint(x: mx, y: plot.minY)); $0.addLine(to: CGPoint(x: mx, y: plot.maxY)) },
                            with: .color(.black.opacity(solid ? 0.55 : 0.3)), style: StrokeStyle(lineWidth: 1, dash: solid ? [] : [3, 3]))
            let dot = CGRect(x: mx - 4, y: y(kelvin) - 4, width: 8, height: 8)
            graphics.fill(Path(ellipseIn: dot), with: .color(solid ? .accentColor : .gray))
            graphics.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1.5)
        }
        if let marker {
            mark(now, solid: false)
            mark(marker, solid: true)
        } else {
            mark(now, solid: true)
        }

        for hour in stride(from: 0, through: 24, by: 6) {
            let label = Text(String(format: "%02d", hour % 24)).font(.system(size: 9)).foregroundStyle(.secondary)
            let anchor: UnitPoint = hour == 0 ? .topLeading : hour == 24 ? .topTrailing : .top
            graphics.draw(label, at: CGPoint(x: plot.minX + plot.width * CGFloat(hour) / 24, y: plot.maxY + 3), anchor: anchor)
        }
    }
}

// MARK: Colours

private struct TintColorsGroup: View {
    @ObservedObject var module: TintModule

    var body: some View {
        SettingsCard("Colors", info: "Lower is warmer. 6500 K leaves the screen untouched. Hold a slider to see that color on screen.") {
            TintKelvinRow(module: module, phase: .day)
            TintKelvinRow(module: module, phase: .sunset)
            if module.schedule.bedtimeEnabled {
                TintKelvinRow(module: module, phase: .bedtime)
            }
            HStack(spacing: 8) {
                Image(systemName: "circle.lefthalf.filled").frame(width: 18).foregroundStyle(.secondary)
                Text("Strength").frame(width: 70, alignment: .leading)
                Slider(value: $module.strength, in: 0...1).accessibilityLabel("Strength")
                Text("\(Int((module.strength * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 68, alignment: .trailing)
            }
            .help("Scales the whole schedule towards no tint, without changing the colors above")
        }
    }
}

// MARK: Schedule

private struct TintScheduleGroup: View {
    @ObservedObject var module: TintModule

    private func clock(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }

    var body: some View {
        SettingsCard("Schedule") {
            SettingRow("Day and evening") {
                Picker("Day and evening follow", selection: $module.schedule.mode) {
                    ForEach(TintSchedule.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            switch module.schedule.mode {
            case .sun:
                TintLocationRows(module: module, location: module.location)
            case .fixed:
                SettingRow("Daytime starts") { time("Daytime starts", $module.schedule.fixedDayStart) }
                SettingRow("Evening starts") { time("Evening starts", $module.schedule.fixedEveningStart) }
            }
            SettingRow("Wake time") { time("Wake time", $module.schedule.wakeMinutes) }
            SwitchRow("Bedtime color", isOn: $module.schedule.bedtimeEnabled)
            if module.schedule.bedtimeEnabled {
                SettingRow("Bedtime starts") {
                    Stepper(value: $module.schedule.bedtimeLeadMinutes, in: 60...840, step: 30) {
                        Text("\(TintSchedule.clockString(module.schedule.bedtimeStartMinutes)), \(TintScheduleGroup.hours(module.schedule.bedtimeLeadMinutes)) before waking")
                            .font(.system(size: 13)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            SettingRow("Transitions") {
                Picker("Transition speed", selection: $module.schedule.ramp) {
                    ForEach(TintRamp.allCases) { ramp in
                        Text(ramp == .natural && module.schedule.mode == .fixed ? "Very slow (60 minutes)" : ramp.title).tag(ramp)
                    }
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private func time(_ title: String, _ minutes: Binding<Int>) -> some View {
        DatePicker(title, selection: clock(minutes), displayedComponents: .hourAndMinute).labelsHidden()
    }

    static func hours(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

private struct TintLocationRows: View {
    @ObservedObject var module: TintModule
    @ObservedObject var location: TintLocation

    var body: some View {
        SettingRow("Location") {
            TintCoordinateField(label: "Latitude", value: $module.schedule.latitude, range: -90...90)
            TintCoordinateField(label: "Longitude", value: $module.schedule.longitude, range: -180...180)
            Button { location.request() } label: {
                if location.state == .requesting { ProgressView().controlSize(.mini) } else { Image(systemName: "location") }
            }
            .disabled(location.state == .requesting)
            .help("Use current location").accessibilityLabel("Use current location")
        }
        if let message = location.state.message {
            NoticeRow(location.state.isProblem ? "exclamationmark.triangle.fill" : "location",
                      location.state.isProblem ? .orange : .secondary, message)
        }
    }
}

private struct TintCoordinateField: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            TextField(label, value: Binding(
                get: { value },
                set: { value = min(max($0, range.lowerBound), range.upperBound) }
            ), format: .number.precision(.fractionLength(0...3)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).labelsHidden().frame(width: 66)
        }
    }
}

// MARK: Turning it off

private struct TintOffGroup: View {
    @ObservedObject var module: TintModule

    var body: some View {
        SettingsCard("Turn off") {
            SettingRow(module.pausedUntil != nil ? "Off \(TintCopy.state(module))" : "For a while") {
                if module.pausedUntil != nil {
                    Button("Resume") { module.resume() }
                } else {
                    Button("1 Hour") { module.pause(for: 3600) }
                    Button(module.schedule.mode == .sun ? "Until Sunrise" : "Until Daytime") { module.pauseUntilSunrise() }
                    Button("Until I Turn It On") { module.pauseIndefinitely() }
                }
            }
            .disabled(!module.isRunning)
            SettingRow("While these apps are in front") {
                Menu("Add App") {
                    let running = TintAppCatalog.running().filter { !module.isExcluded($0) }
                    ForEach(running) { app in
                        Button(app.name) { module.exclude(app) }
                    }
                    if !running.isEmpty { Divider() }
                    Button("Choose Application…") { TintAppCatalog.browse { module.exclude($0) } }
                }
                .fixedSize()
            }
            ForEach(module.excludedApps) { app in
                HStack(spacing: 8) {
                    Image(nsImage: TintAppCatalog.icon(for: app.id)).resizable().frame(width: 20, height: 20)
                    Text(app.name).help(app.id)
                    Spacer()
                    Button { module.removeExclusion(app) } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                        .help("Remove \(app.name)").accessibilityLabel("Remove \(app.name)")
                }
            }
        }
    }
}

@MainActor
enum TintAppCatalog {
    /// Apps with a Dock presence, by name.
    static func running() -> [TintApp] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> TintApp? in
                guard let id = app.bundleIdentifier, id != own, seen.insert(id).inserted else { return nil }
                return TintApp(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func icon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }

    /// Non-modal on purpose: a modal panel would spin the run loop on the main thread.
    static func browse(_ pick: @escaping @MainActor (TintApp) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose apps that should always show true colors"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            MainActor.assumeIsolated {
                for url in urls {
                    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
                    let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                        ?? url.deletingPathExtension().lastPathComponent
                    pick(TintApp(id: id, name: name))
                }
            }
        }
    }
}

// MARK: Displays

private struct TintDisplaysGroup: View {
    @ObservedObject var module: TintModule

    var body: some View {
        if !module.displays.isEmpty {
            SettingsCard("Displays") {
                ForEach(module.displays) { display in
                    let pref = module.pref(for: display)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: display.isBuiltin ? "laptopcomputer" : "display").frame(width: 18).foregroundStyle(.secondary)
                            Text(display.name)
                            Spacer()
                            MiniSwitch("Tint \(display.name)", isOn: Binding(
                                get: { !pref.excluded },
                                set: { on in var p = pref; p.excluded = !on; module.setPref(p, for: display) }))
                        }
                        if !pref.excluded {
                            HStack(spacing: 8) {
                                Text("Offset").foregroundStyle(.secondary).padding(.leading, 26)
                                Slider(value: Binding(
                                    get: { pref.offset },
                                    set: { value in var p = pref; p.offset = (value / 50).rounded() * 50; module.setPref(p, for: display) }),
                                       in: -1500...1500)
                                    .accessibilityLabel("\(display.name) offset")
                                Text(TintDisplaysGroup.offsetLabel(pref.offset)).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: 96, alignment: .trailing)
                                Button { var p = pref; p.offset = 0; module.setPref(p, for: display) } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .opacity(pref.offset == 0 ? 0 : 1).disabled(pref.offset == 0)
                                .help("Reset").accessibilityLabel("Reset \(display.name) offset")
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    static func offsetLabel(_ offset: Double) -> String {
        if offset == 0 { return "No offset" }
        return "\(Int(abs(offset))) K \(offset < 0 ? "warmer" : "cooler")"
    }
}

// MARK: Other things that colour the screen

private struct TintCompatibilityGroup: View {
    @ObservedObject var module: TintModule

    var body: some View {
        let shift = module.nightShift?.summary
        if module.standby || module.otherTintApp != nil || shift != nil || module.reassertCount > 0 {
            SettingsCard("Also coloring the screen") {
                if module.standby {
                    TintNotice(symbol: "exclamationmark.triangle", tint: .orange, text: TintCopy.standby(module.otherTintApp)) {
                        Button("Take Over Anyway") { module.takeOver() }
                    }
                } else if let other = module.otherTintApp {
                    TintNotice(symbol: "exclamationmark.triangle", tint: .orange,
                               text: "\(other) is running. Two apps cannot both own the screen color: if it starts tinting, Omna stands by rather than flicker. Quit one of them.") { EmptyView() }
                }
                if let shift {
                    TintNotice(symbol: "moon", tint: .secondary,
                               text: "\(shift). It works below Omna and the two add up, so evenings get warmer than the numbers above say. Use one or the other.") {
                        Button("Open Display Settings") { NightShift.openSettings() }
                    }
                }
                if module.reassertCount > 0, let last = module.lastReassert {
                    TintNotice(symbol: "arrow.clockwise", tint: .secondary,
                               text: "macOS reset the screen color \(module.reassertCount) time\(module.reassertCount == 1 ? "" : "s") since Omna started (last at \(TintCopy.time(last))); Omna put the tint back each time.") { EmptyView() }
                }
            }
        }
    }
}
