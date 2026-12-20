import SwiftUI
import Charts

struct WellnessTabs: View {
    let report: WellnessReport?
    let demo: Bool
    let example: () -> Void
    let configure: () -> Void
    let refresh: () -> Void
    @State private var tab = 0
    @State private var showRecovery = false
    @State private var sync = SyncManager.shared
    @State private var settings = AppSettings.shared
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.duoLayout) private var duoLayout

    var body: some View {
        TabView(selection: $tab) {
            Tab("Today", systemImage: "sun.max.fill", value: 0) {
                NavigationStack {
                    List {
                        if !demo && settings.needsWebhookConsent {
                            Section {
                                NavigationLink { WebhookView() } label: {
                                    Label("Webhook uploads paused", systemImage: "pause.circle")
                                }
                            } footer: {
                                Text("Review the destination and selected readings to allow uploads.")
                            }
                        }
                        if let report, let history = report.history {
                            today(report, history)
                        } else if let report {
                            Section {
                                Text("Refresh for the new daily report. Your previous estimates are below.")
                            }
                            WellnessSections(report: report)
                        } else {
                            welcome
                        }
                        if !demo {
                            Section {
                                if sync.isSyncing {
                                    ProgressView(sync.syncProgress)
                                } else if report != nil && !settings.enabledMetrics.isEmpty {
                                    Button(settings.canSync ? "Sync Now" : "Refresh on This iPhone",
                                           systemImage: "arrow.clockwise", action: refresh)
                                }
                                if !settings.enabledMetrics.isEmpty {
                                    Button("Health Metrics", systemImage: "heart.text.square", action: configure)
                                }
                                Button("Explore Sample Data", systemImage: "play.circle", action: example)
                            } footer: {
                                Text(settings.canSync ? settings.lastSyncStatus : "Your report is calculated on this iPhone. Manage sharing in Settings.")
                            }
                        }
                    }
                    .navigationTitle("Today")
                    .toolbar { sampleToolbar }
                    .navigationDestination(isPresented: $showRecovery) {
                        if let history = report?.history {
                            RecoveryView(history: history, date: history.asOf)
                        }
                    }
                    .toolbar {
                        if !demo && !settings.enabledMetrics.isEmpty {
                            Button(settings.canSync ? "Sync Now" : "Refresh", systemImage: "arrow.clockwise", action: refresh)
                                .disabled(sync.isSyncing)
                        }
                    }
                }
            }
            Tab("Sleep", systemImage: "moon.fill", value: 1) {
                NavigationStack {
                    if let history = report?.history { SleepView(history: history, demo: demo).toolbar { sampleToolbar } }
                    else { missing("Sleep", "moon.fill", "Choose Sleep Analysis and refresh to see your nights and bedtime plan.") }
                }
            }
            Tab("Fitness", systemImage: "figure.run", value: 2) {
                NavigationStack {
                    if let history = report?.history { FitnessView(history: history).toolbar { sampleToolbar } }
                    else { missing("Fitness", "figure.run", "Choose workouts and heart rate, then refresh to see activity and strain.") }
                }
            }
            Tab("Insights", systemImage: "chart.xyaxis.line", value: 3) {
                NavigationStack { InsightsView(history: report?.history, demo: demo).toolbar { sampleToolbar } }
            }
            if !demo {
                Tab("Settings", systemImage: "gearshape.fill", value: 4) {
                    NavigationStack { SettingsView() }
                }
            }
        }
    }

    @ToolbarContentBuilder private var sampleToolbar: some ToolbarContent {
        if demo {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Exit sample", action: example)
            }
        }
    }

    private func missing(_ title: String, _ symbol: String, _ detail: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        } actions: {
            Button("Go to Today") { tab = 0 }
        }
    }

    private var welcome: some View {
        Section {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "waveform.path.ecg").font(.largeTitle.weight(.semibold)).foregroundStyle(.indigo)
                Text("Your day in context").font(.title2.bold())
                Label("Choose readings", systemImage: "1.circle")
                    .font(.headline)
                Text("Start with sleep, heart and activity. You can add more from Health Metrics at any time.")
                    .foregroundStyle(.secondary)
                Label("Review Health access", systemImage: "2.circle")
                    .font(.headline)
                Text("Allow the categories you want to use. Pulsewire has read-only access.")
                    .foregroundStyle(.secondary)
                Label("Build your first report", systemImage: "3.circle")
                    .font(.headline)
                Text("Existing readings count. Some scores need seven earlier days to learn your usual range.")
                    .foregroundStyle(.secondary)
                if settings.enabledMetrics.isEmpty {
                    Button("Choose Metrics", action: configure).buttonStyle(.borderedProminent)
                } else {
                    Button(settings.canSync ? "Sync Now" : "Refresh on This iPhone", action: refresh)
                        .buttonStyle(.borderedProminent).disabled(sync.isSyncing)
                }
            }
            .padding(.vertical, 10)
            NavigationLink("Privacy Policy") { PrivacyPolicyView() }
        }
    }

    @ViewBuilder private func today(_ report: WellnessReport, _ history: DailyHistory) -> some View {
        let time = history.asOf
        let recovery = history.day(time)
        let strain = history.activity(time)?.strain
        let sleep = history.night(time)?.performance
        if !demo && history.latest.isEmpty {
            Section {
                Text("No readings yet").font(.headline)
                Text("Check that your selected categories have recent data in Apple Health. Review access, then refresh. Health keeps permission choices private.")
                Button("Review Health Metrics", action: configure)
            }
        }
        Section {
            VStack(alignment: .leading, spacing: 18) {
                let layout = size.isAccessibilitySize || duoLayout.isTabletop
                    ? AnyLayout(VStackLayout(spacing: 18))
                    : AnyLayout(HStackLayout(spacing: duoLayout.isExpandedSurface ? 20 : 12))
                layout {
                    Button { tab = 1 } label: {
                        ScoreDial(title: "Sleep", symbol: "moon.fill", color: .indigo, value: sleep.map(Double.init))
                    }
                    Button { showRecovery = true } label: {
                        ScoreDial(title: "Recovery", symbol: "heart.fill", color: .green, value: recovery?.score.map(Double.init))
                    }
                    Button { tab = 2 } label: {
                        ScoreDial(title: "Strain", symbol: "flame.fill", color: .orange, value: strain, maximum: 21)
                    }
                }
                .buttonStyle(.plain)
                Divider()
                Text(history.briefing).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
            NavigationLink { RecoveryView(history: history, date: time) } label: {
                Label("Recovery & vitals", systemImage: "heart.text.square")
            }
            if !demo {
                NavigationLink { CoachView(report: report, history: history) } label: {
                    Label("Review my day", systemImage: "sparkles")
                }
            }
        } header: {
            Text(time, format: .dateTime.weekday(.wide).month().day().hour().minute())
        } footer: {
            if !demo && !Calendar.current.isDateInToday(time) {
                Text("This is an earlier report. Refresh for today’s readings.").foregroundStyle(.orange)
            } else if !demo && AppSettings.shared.sleepGoal != history.goal {
                Text("Refresh to recalculate your report with the new sleep goal.")
            }
        }
        WellnessSections(report: report, date: demo ? time : nil)
    }
}

struct ScoreDial: View {
    let title: String
    let symbol: String
    let color: Color
    let value: Double?
    var maximum: Double = 100
    @Environment(\.duoLayout) private var duoLayout

    private var label: String {
        guard let value else { return "—" }
        if maximum == 100 { return "\(Int(value.rounded()))%" }
        return value.formatted(.number.precision(.fractionLength(1)))
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(color.opacity(0.16), lineWidth: 8)
                Circle().trim(from: 0, to: min(1, max(0, (value ?? 0) / maximum)))
                    .stroke(color.gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    Image(systemName: symbol).font(.caption).foregroundStyle(color)
                    Text(label).font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit()
                }
                .lineLimit(1).minimumScaleFactor(0.65).padding(7)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: duoLayout.isExpandedSurface ? 176 : 142)
            .padding(5)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value == nil ? "Unavailable" : label)
    }
}

extension DailyHistory {
    var briefing: String {
        var lines = [String]()
        if let night = night(asOf) {
            let delta = Int(goal * 60) - night.minutes
            lines.append(delta > 0 ? "You slept \(duration(delta)) short of your goal." : "You met your sleep goal.")
        }
        if let range = target(asOf), let strain = activity(asOf)?.strain {
            let position = strain < range.lowerBound ? "below" : strain > range.upperBound ? "above" : "within"
            lines.append("Your strain is \(position) your personal range.")
        } else if let driver = day(asOf)?.factors.first {
            lines.append(driver)
        }
        if lines.isEmpty { return "More readings are needed. Review Health Metrics and refresh after wearing your watch overnight." }
        return lines.joined(separator: " ")
    }
}

struct TrendView: View {
    let history: DailyHistory
    let measure: Trend
    var tint: Color = .indigo
    @State private var period = 28
    @State private var selected: Date?

    var body: some View {
        let points = history.points(measure, ending: history.asOf, days: period)
        List {
            Picker("Period", selection: $period) {
                Text("Week").tag(7)
                Text("4 weeks").tag(28)
                Text("60 days").tag(60)
            }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if let last = points.last {
                let focus = points.first { Calendar.current.isDate($0.date, inSameDayAs: selected ?? last.date) }
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text((selected ?? last.date), format: .dateTime.month().day()).foregroundStyle(.secondary)
                        Text(focus.map { measure.formatted($0.value) } ?? "No reading").font(.title.bold())
                        Chart(points) { point in
                            BarMark(x: .value("Day", point.date, unit: .day), y: .value(measure.title, point.value))
                                .foregroundStyle(tint.gradient)
                                .opacity(selected == nil || point.date == focus?.date ? 1 : 0.45)
                                .cornerRadius(3)
                        }
                        .chartXScale(domain: domain)
                        .chartXSelection(value: $selected)
                        .frame(height: 190)
                    }.padding(.vertical, 8)
                    LabeledContent("Average", value: measure.formatted(points.map(\.value).reduce(0, +) / Double(points.count)))
                } footer: {
                    Text("\(points.count) of \(period) days recorded. Missing days are excluded.")
                }
                Section("Daily values") {
                    ForEach(points.reversed()) { point in
                        LabeledContent(point.date.formatted(date: .abbreviated, time: .omitted), value: measure.formatted(point.value))
                    }
                }
            } else {
                Text("No readings in this period.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(measure.title).navigationBarTitleDisplayMode(.inline)
        .onChange(of: period) { selected = nil }
    }

    private var domain: ClosedRange<Date> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: history.asOf)
        let start = calendar.date(byAdding: .day, value: 1 - period, to: today) ?? today
        return start...(calendar.date(byAdding: .day, value: 1, to: today) ?? history.asOf)
    }
}

struct RecoveryView: View {
    let history: DailyHistory
    let date: Date
    var body: some View {
        let day = history.day(date)
        List {
            Section {
                ScoreDial(title: "Morning recovery", symbol: "heart.fill", color: .green, value: day?.score.map(Double.init))
                    .padding(.vertical, 8)
                ForEach(day?.factors ?? [], id: \.self) { Text($0) }
                if day?.score == nil {
                    Text("Wear your watch overnight to build a personal sleep and heart baseline.").foregroundStyle(.secondary)
                }
                NavigationLink("Recovery history") { TrendView(history: history, measure: .recovery, tint: .green) }
            } footer: {
                Text("Sleep and heart signals compared with your own earlier readings. A score needs at least seven baseline days. Morning of \(date.formatted(date: .abbreviated, time: .omitted)).")
            }
            if let day, !day.vitals.isEmpty {
                Section("Measurements") {
                    ForEach(day.vitals, id: \.metric) { vital in
                        let trend = Trend.vital(vital.metric)
                        NavigationLink {
                            TrendView(history: history, measure: trend)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                LabeledContent(trend.title, value: trend.formatted(vital.value))
                                if let low = vital.low, let high = vital.high {
                                    Text("Usual \(trend.formatted(low)) – \(trend.formatted(high))")
                                        .font(.caption).foregroundStyle((low...high).contains(vital.value) ? Color.secondary : .orange)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Recovery & vitals").navigationBarTitleDisplayMode(.inline)
    }
}

struct CoverageView: View {
    let report: WellnessReport?
    var body: some View {
        List {
            Section {
                if AppSettings.shared.enabledMetrics.isEmpty {
                    Text("Choose Health Metrics and refresh to check coverage.").foregroundStyle(.secondary)
                }
                ForEach(HealthMetric.allCases.filter { AppSettings.shared.enabledMetrics.contains($0.rawValue) }) { metric in
                    LabeledContent(metric.rawValue) {
                        if let date = report?.history?.latest[metric.rawValue] {
                            Text(date, format: .dateTime.month().day().hour().minute())
                        } else {
                            Text("No readings")
                        }
                    }
                }
            } footer: {
                Text("Last reading in the latest refresh for each selected metric. Health keeps permissions private. Missing data can also mean a device doesn’t record this metric.")
            }
        }.navigationTitle("Data Coverage")
    }
}
