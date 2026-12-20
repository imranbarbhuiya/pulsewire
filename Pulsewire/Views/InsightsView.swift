import SwiftUI
import Charts

struct InsightsView: View {
    let history: DailyHistory?
    let demo: Bool
    @State private var days = 7
    @Environment(\.duoLayout) private var duoLayout

    var body: some View {
        List {
            if !demo {
                Section {
                    NavigationLink { JournalView(history: history) } label: {
                        Label("Journal & habits", systemImage: "book.closed.fill")
                    }
                }
            }
            if let history {
                Section {
                    SleepWeekCard(history: history)
                } header: {
                    Text("Weekly sleep")
                } footer: {
                    Text("Each bar is one night that ended on that day. Tap a bar for the exact total.")
                }
                Section {
                    Picker("Period", selection: $days) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                    }.pickerStyle(.segmented)
                    ForEach([Trend.recovery, .sleep, .strain, .steps, .exercise], id: \.self) { measure in
                        SummaryRow(history: history, measure: measure, days: days)
                    }
                } header: {
                    Text("Through \(history.asOf.formatted(date: .abbreviated, time: .omitted))")
                } footer: {
                    Text("Daily averages compared with the previous period. Missing days are excluded. Today may still be incomplete.")
                }
                Section("Health trends") {
                    let metrics = Set(history.recovery.flatMap { $0.vitals.map(\.metric) })
                    ForEach(HealthMetric.allCases.filter(metrics.contains), id: \.self) { metric in
                        SummaryRow(history: history, measure: .vital(metric), days: days)
                    }
                    if metrics.isEmpty { Text("No recorded vitals in this report.") }
                }
            } else {
                Text("Refresh on Today to see weekly and monthly trends. You can start a private journal at any time.")
                    .foregroundStyle(.secondary)
            }
        }.navigationTitle("Insights")
    }
}

private struct SleepWeekCard: View {
    let history: DailyHistory
    @State private var selected: Date?

    private var points: [TrendPoint] {
        history.points(.sleep, ending: history.asOf, days: 7)
    }

    private var focus: TrendPoint? {
        let date = selected ?? points.last?.date
        guard let date else { return nil }
        return points.first { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    private var average: Double? {
        guard !points.isEmpty else { return nil }
        return points.map(\.value).reduce(0, +) / Double(points.count)
    }

    private var comparison: String {
        guard let last = points.last else { return "Waiting for a full night of sleep" }
        guard let previous = points.dropLast().last else {
            return "Last night \(last.value.formatted(.number.precision(.fractionLength(1)))) hours"
        }
        let delta = last.value - previous.value
        let change = abs(delta).formatted(.number.precision(.fractionLength(1)))
        if abs(delta) < 0.05 { return "Last night matched the night before" }
        return "Last night was \(change) hours \(delta > 0 ? "longer" : "shorter") than the night before"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(focus.map { $0.value.formatted(.number.precision(.fractionLength(1))) + " h" } ?? "—")
                        .font(.system(.title, design: .rounded, weight: .bold)).monospacedDigit()
                    Text(focus.map { $0.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) } ?? "No sleep recorded")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let average {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("7-night average").font(.caption).foregroundStyle(.secondary)
                        Text(average.formatted(.number.precision(.fractionLength(1))) + " h")
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                }
            }
            Text(comparison).font(.subheadline).foregroundStyle(.secondary)
            if points.isEmpty {
                ContentUnavailableView("No nights yet", systemImage: "moon.zzz", description: Text("Wear your watch overnight to start this view."))
                    .frame(height: 120)
            } else {
                Chart {
                    RuleMark(y: .value("Goal", history.goal))
                        .foregroundStyle(.secondary.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    ForEach(points) { point in
                        BarMark(x: .value("Night", point.date, unit: .day), y: .value("Hours", point.value))
                            .foregroundStyle(Calendar.current.isDate(point.date, inSameDayAs: focus?.date ?? .distantPast) ? Color.indigo.gradient : Color.indigo.opacity(0.32).gradient)
                            .cornerRadius(4)
                    }
                }
                .chartYScale(domain: 0...(max(10, history.goal + 2)))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 7)) { value in
                        AxisGridLine().foregroundStyle(.clear)
                        AxisTick().foregroundStyle(.secondary.opacity(0.35))
                        AxisValueLabel(format: .dateTime.weekday(.narrow))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 4, 8, 12]) { value in
                        AxisGridLine().foregroundStyle(.secondary.opacity(0.12))
                        AxisValueLabel()
                    }
                }
                .chartXSelection(value: $selected)
                .frame(height: 150)
                .accessibilityLabel("Seven night sleep chart")
                .accessibilityValue(points.map { "\($0.date.formatted(date: .abbreviated, time: .omitted)): \($0.value.formatted(.number.precision(.fractionLength(1)))) hours" }.joined(separator: ", "))
            }
        }
        .padding(.vertical, 6)
        .onChange(of: history.asOf) { selected = nil }
    }
}

private struct SummaryRow: View {
    let history: DailyHistory
    let measure: Trend
    let days: Int
    @Environment(\.duoLayout) private var duoLayout

    private var tint: Color {
        switch measure {
        case .strain: .orange
        case .recovery: .green
        case .sleep: .indigo
        default: .teal
        }
    }

    var body: some View {
        let points = history.points(measure, ending: history.asOf, days: days)
        let previousEnd = Calendar.current.date(byAdding: .day, value: -days, to: history.asOf) ?? history.asOf
        let previous = history.points(measure, ending: previousEnd, days: days)
        NavigationLink {
            TrendView(history: history, measure: measure, tint: tint)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(measure.title).font(.subheadline)
                    if let mean = average(points) {
                        Text(measure.formatted(mean)).font(.system(.title3, design: .rounded, weight: .semibold))
                        if let prior = average(previous) {
                            Text("Was \(measure.formatted(prior)) · \(points.count)/\(days) days")
                                .font(.caption).foregroundStyle(.secondary)
                        } else { Text("\(points.count)/\(days) days").font(.caption).foregroundStyle(.secondary) }
                    } else { Text("No readings").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if !points.isEmpty {
                    Chart(points) {
                        BarMark(x: .value("Day", $0.date, unit: .day), y: .value(measure.title, $0.value))
                            .cornerRadius(2).foregroundStyle(tint.gradient)
                    }
                    .chartXAxis(.hidden).chartYAxis(.hidden)
                    .chartXScale(domain: chartDomain)
                        .frame(width: duoLayout.isExpandedSurface ? 140 : 92, height: 44)
                        .accessibilityHidden(true)
                }
            }.padding(.vertical, 5)
        }
    }

    private var chartDomain: ClosedRange<Date> {
        let calendar = Calendar.current
        let end = calendar.dateInterval(of: .day, for: history.asOf)?.end ?? history.asOf
        let start = calendar.date(byAdding: .day, value: -days, to: end) ?? end
        return start...end
    }

    private func average(_ points: [TrendPoint]) -> Double? {
        points.isEmpty ? nil : points.reduce(0) { $0 + $1.value } / Double(points.count)
    }
}

private struct JournalView: View {
    let history: DailyHistory?
    @State private var store: JournalStore?

    var body: some View {
        Group {
            if let store { JournalContents(history: history, store: store) }
            else { ProgressView().task { store = JournalStore() } }
        }
    }
}

private struct JournalContents: View {
    let history: DailyHistory?
    let store: JournalStore
    @State private var editing: JournalEntry?
    @State private var date = Date.now
    @State private var erase = false
    @Environment(\.scenePhase) private var phase

    private var associations: [HabitAssociation] {
        var scores: [Date: Int] = [:]
        for day in history?.recovery ?? [] { scores[day.date] = day.score }
        return JournalAnalytics.associations(entries: store.entries, recovery: scores, calendar: .current)
    }

    var body: some View {
        List {
            Section {
                if let error = store.errorMessage { Text(error).foregroundStyle(.secondary) }
                if store.isAvailable {
                    DatePicker("Entry date", selection: $date, in: ...Date.now, displayedComponents: .date)
                    Button(store.entry(on: date) == nil ? "New Entry" : "Edit Entry", systemImage: "square.and.pencil") {
                        editing = store.entry(on: date) ?? JournalEntry(date: date)
                    }
                } else { Button("Try Again") { store.reload() } }
            } footer: {
                Text("Your mood, habits and notes stay on this iPhone. They are excluded from backups, sync and AI summaries.")
            }
            Section {
                let results = associations
                if results.isEmpty {
                    Text("Log a habit on at least five yes days and five no days with a recovery score the next morning.")
                        .foregroundStyle(.secondary)
                }
                ForEach(results) { result in
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent(result.habit, value: "\(result.difference > 0 ? "+" : "")\(result.difference.oneDecimal) pts")
                        Text("\(result.yesCount) yes days · \(result.noCount) no days").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Next-morning recovery") } footer: {
                Text("Differences compare average recovery after yes and no days in the current report. Other factors may explain a pattern. Skipped answers are excluded.")
            }
            if !store.entries.isEmpty {
                Section("Entries") {
                    ForEach(store.entries) { entry in
                        Button { editing = entry } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.date, format: .dateTime.weekday().month().day().year()).font(.headline)
                                Text("\(entry.habits.count) \(entry.habits.count == 1 ? "habit" : "habits") · Mood \(entry.mood.map { "\($0)/5" } ?? "—")")
                                    .foregroundStyle(.secondary).font(.subheadline)
                                if !entry.note.isEmpty { Text(entry.note).lineLimit(2) }
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !store.entries.isEmpty || !store.isAvailable {
                Button("Erase Journal", role: .destructive) { erase = true }
            }
        }
        .navigationTitle("Journal")
        .privacySensitive()
        .onChange(of: phase) { _, phase in if phase == .active { store.reload() } }
        .confirmationDialog("Erase all entries permanently?", isPresented: $erase, titleVisibility: .visible) {
            Button("Erase All Entries", role: .destructive) {
                do { try store.removeAll() } catch { store.errorMessage = error.localizedDescription }
            }
        }
        .sheet(item: $editing) { entry in JournalEditor(store: store, entry: entry) }
    }
}

private struct JournalEditor: View {
    let store: JournalStore
    @State var entry: JournalEntry
    @State private var custom = ""
    @State private var error: String?
    @State private var delete = false
    @Environment(\.dismiss) private var dismiss
    private let defaults = ["Late caffeine", "Late meal", "Alcohol", "Meditation", "Travel", "Hard workout"]

    private var habits: [String] {
        defaults + Set(store.knownHabits + Array(entry.habits.keys)).subtracting(defaults).sorted()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mood", selection: $entry.mood) {
                        Text("Skip").tag(nil as Int?)
                        ForEach(1...5, id: \.self) { Text("\($0)").tag(Optional($0)) }
                    }.pickerStyle(.segmented)
                } header: { Text("Mood · 1 low to 5 high") }
                Section {
                    ForEach(habits, id: \.self) { name in
                        Picker(name, selection: Binding(get: { entry.habits[name] }, set: { entry.habits[name] = $0 })) {
                            Text("Skip").tag(nil as Bool?)
                            Text("Yes").tag(Optional(true))
                            Text("No").tag(Optional(false))
                        }
                    }
                    HStack {
                        TextField("Custom habit", text: $custom)
                        Button("Add") {
                            let name = custom.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let existing = habits.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                                entry.habits[existing] = true
                            } else { entry.habits[name] = true }
                            custom = ""
                        }.disabled(custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: { Text("Habits") } footer: { Text("Adding a custom habit marks it Yes for this day.") }
                Section("Notes") {
                    TextField("Anything to remember?", text: $entry.note, axis: .vertical).lineLimit(3...8)
                }
                if let error { Text(error).foregroundStyle(.red) }
                if store.entry(on: entry.date) != nil {
                    Button("Delete Entry", role: .destructive) { delete = true }
                }
            }
            .navigationTitle(entry.date.formatted(date: .abbreviated, time: .omitted))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try store.save(entry); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.disabled(entry.isEmpty || !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .confirmationDialog("Delete this entry?", isPresented: $delete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    do { try store.delete(on: entry.date); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}
