import SwiftUI

struct ExampleDayView: View {
    @State private var report: WellnessReport?

    var body: some View {
        List {
            if let report, let date = try? Date(report.snapshot.calculatedAt, strategy: .iso8601) {
                WellnessSections(report: report, date: date)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Sample Day")
        .task {
            if report == nil {
                report = await Task.detached { WellnessReport.example() }.value
            }
        }
    }
}

struct WellnessSections: View {
    let report: WellnessReport
    var date: Date?
    private var snapshot: WellnessEstimates { report.snapshot }

    private var stressFallback: String {
        if snapshot.state == "active" { return "Activity at last refresh" }
        if report.stressDays > 0 && report.stressDays < 7 { return "Learning your baseline · \(report.stressDays) of 7 days" }
        return "Waiting for resting HRV"
    }

    private var energyFallback: String {
        if report.wake == nil { return "Waiting for a recent main sleep" }
        if report.sleepDays < 7 { return "Learning your baseline · \(report.sleepDays) of 7 nights" }
        return "Waiting for a recent heart reading"
    }

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                VStack(spacing: 16) {
                    score("Stress", symbol: "waveform.path.ecg", color: .orange,
                          value: snapshot.stress, at: date ?? timeline.date,
                          fallback: stressFallback)
                    Divider()
                    score("Energy", symbol: "bolt.fill", color: .teal,
                          value: snapshot.energy, at: date ?? timeline.date, fallback: energyFallback)
                }
                .padding(.vertical, 8)
            }
            NavigationLink {
                ScoreDetailsView(report: report, example: date != nil)
            } label: {
                Label("How scores are calculated", systemImage: "slider.horizontal.3")
            }
        } header: {
            if let date {
                Text("Example at \(date.formatted(date: .omitted, time: .shortened))")
            } else if let time = try? Date(snapshot.calculatedAt, strategy: .iso8601) {
                Text("Updated \(time.formatted(date: .abbreviated, time: .shortened))")
            }
        } footer: {
            Text(date == nil ? "Personal estimates of physical activation and energy. These scores can’t measure emotions or diagnose a condition." : "Fictional readings. This example stays on your iPhone and never syncs.")
        }

        if !report.intervals.isEmpty, let wake = report.wake {
            DayBalanceView(wake: wake, intervals: report.intervals)
        }

        if snapshot.readiness != nil || snapshot.sleepRegularity != nil || snapshot.sleepingHeartRate != nil ||
            snapshot.vitals != nil || snapshot.trainingLoad != nil {
            Section("Recovery & activity") {
                if let readiness = snapshot.readiness {
                    LabeledContent("Readiness", value: "\(readiness.score)/100")
                    LabeledContent("Weekly HRV", value: readiness.status.capitalized)
                }
                if let sri = snapshot.sleepRegularity {
                    LabeledContent("Sleep regularity", value: "\(Int(sri.rounded()))/100")
                }
                if let hr = snapshot.sleepingHeartRate {
                    LabeledContent("Sleeping heart rate", value: "\(hr.formatted()) bpm")
                }
                if let vitals = snapshot.vitals {
                    LabeledContent("Vitals outside usual range", value: "\(vitals.outlierCount)")
                    if !vitals.outliers.isEmpty {
                        Text(vitals.outliers.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                }
                if let load = snapshot.trainingLoad, let ratio = load.ratio {
                    LabeledContent("Workload (7d/28d)", value: "\(ratio.formatted())×")
                }
            }
        }
        if !snapshot.context.isEmpty {
            Section("About this estimate") {
                ForEach(snapshot.context, id: \.self) { Text($0).foregroundStyle(.secondary) }
            }
        }
    }

    private func score(_ title: String, symbol: String, color: Color, value: WellnessEstimates.Score?,
                       at now: Date, fallback: String) -> some View {
        let fresh = value?.isFresh(at: now) == true
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(color) }
                    .font(.headline)
                Spacer()
                if let value, fresh {
                    Text("\(value.value)").font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit()
                    Text("/ 100").foregroundStyle(.secondary).font(.subheadline)
                }
            }
            if let value, fresh, let time = try? Date(value.measuredAt, strategy: .iso8601) {
                ProgressView(value: Double(value.value), total: 100).tint(color).accessibilityHidden(true)
                Text("\(value.confidence.capitalized) confidence · \(time.formatted(date: .omitted, time: .shortened))")
                    .foregroundStyle(.secondary).font(.subheadline)
            } else {
                Text(value == nil ? fallback : "Out of date").foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DayBalanceView: View {
    let wake: Date
    let intervals: [WellnessReport.Interval]
    private var end: Date { wake.addingTimeInterval(Double(intervals.count * 900)) }
    @State private var selection: Int?
    @Environment(\.layoutDirection) private var direction

    private func label(for index: Int) -> String {
        let start = wake.addingTimeInterval(Double(index * 900))
        let span = (start..<start.addingTimeInterval(900)).formatted(.interval.hour().minute())
        return "\(span) · \(intervals[index].title)"
    }

    var body: some View {
        Section {
            VStack(spacing: 10) {
                GeometryReader { proxy in
                    HStack(spacing: intervals.count > 60 ? 1 : 2) {
                        ForEach(intervals.indices, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(intervals[i].color)
                                .frame(height: selection == i ? 44 : 32)
                        }
                    }
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let x = direction == .rightToLeft ? proxy.size.width - location.x : location.x
                        let index = Int(x / max(1, proxy.size.width) * CGFloat(intervals.count))
                        selection = min(intervals.count - 1, max(0, index))
                    }
                }
                .frame(height: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Daytime timeline")
                .accessibilityValue(label(for: min(selection ?? 0, intervals.count - 1)))
                .accessibilityAdjustableAction { adjustment in
                    let step = adjustment == .increment ? 1 : -1
                    selection = max(0, min(intervals.count - 1, (selection ?? 0) + step))
                }
                if let selection, intervals.indices.contains(selection) {
                    Text(label(for: selection)).font(.subheadline.weight(.medium))
                }
                HStack {
                    Text(wake, style: .time)
                    Spacer()
                    Text(end, style: .time)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            ForEach([WellnessReport.Interval.elevated, .typical, .restful, .active, .asleep, .unknown], id: \.self) { item in
                let count = intervals.filter { $0 == item }.count
                if count > 0 {
                    LabeledContent {
                        Text(duration(count * 15)).monospacedDigit()
                    } label: {
                        Label { Text(item.title) } icon: { Image(systemName: item.icon).foregroundStyle(item.color) }
                    }
                }
            }
        } header: {
            Text("Since waking")
        } footer: {
            Text("Tap a block to inspect a 15-minute period. Gray marks gaps in the readings.")
        }
    }
}

private extension WellnessReport.Interval {
    var title: String {
        switch self {
        case .elevated: "Elevated stress"
        case .typical: "Typical"
        case .restful: "Restful"
        case .active: "Activity & recovery"
        case .asleep: "Nap"
        case .unknown: "No estimate"
        }
    }
    var color: Color {
        switch self {
        case .elevated: .orange
        case .typical: .blue
        case .restful: .teal
        case .active: .indigo
        case .asleep: .purple
        case .unknown: .secondary.opacity(0.25)
        }
    }
    var icon: String {
        switch self {
        case .elevated: "waveform.path.ecg"
        case .typical: "equal"
        case .restful: "leaf.fill"
        case .active: "figure.walk"
        case .asleep: "moon.fill"
        case .unknown: "minus"
        }
    }
}

private func duration(_ minutes: Int) -> String {
    Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}

private struct ScoreDetailsView: View {
    let report: WellnessReport
    let example: Bool

    var body: some View {
        List {
            if let time = try? Date(report.snapshot.calculatedAt, strategy: .iso8601) {
                Text(example ? "Fictional example at \(time.formatted(date: .omitted, time: .shortened))" :
                        "Snapshot from \(time.formatted(date: .abbreviated, time: .shortened))")
                    .foregroundStyle(.secondary)
            }
            Section {
                if let evidence = report.evidence {
                    LabeledContent("Comparable days", value: "\(report.stressDays)")
                    LabeledContent("Recent HRV (\(evidence.method))", value: "\(evidence.recentMS.formatted()) ms")
                    LabeledContent("Usual HRV", value: "\(evidence.typicalMS.formatted()) ms")
                    if let heart = evidence.heartRate, let typical = evidence.typicalHeartRate {
                        LabeledContent("Nearby heart rate", value: "\(heart.formatted()) bpm")
                        LabeledContent("Usual heart rate", value: "\(typical.formatted()) bpm")
                    }
                    if evidence.sampleCount == 1 {
                        Text("Only one recent HRV period was available. More readings can make this estimate steadier.")
                            .foregroundStyle(.secondary)
                    }
                    if evidence.conflicting {
                        Text("The two signals disagree, so the estimate stays closer to your usual level.")
                    }
                } else {
                    Text(stressMessage)
                }
            } header: {
                Text("Stress")
            } footer: {
                Text("Lower heart rate variability (HRV) and a higher heart rate can raise this estimate. We compare quiet readings at similar times across at least seven earlier days.")
            }
            Section {
                LabeledContent("Prior sleep days", value: "\(report.sleepDays)")
                if let budget = report.energy {
                    LabeledContent("Sleep", value: duration(budget.sleepMinutes))
                    LabeledContent("Goal", value: duration(budget.goalMinutes))
                    LabeledContent("Average shortfall", value: duration(budget.shortfallMinutes))
                }
            } header: {
                Text("Sleep")
            } footer: {
                Text("Recent nights count more toward your average shortfall. Sleep duration, interruptions and available overnight heart signals shape morning energy.")
            }
            if let budget = report.energy, let energy = report.snapshot.energy {
                Section {
                    LabeledContent("Morning energy", value: "\(budget.morning)")
                    change("Time awake", -budget.awakeCost)
                    change(budget.activitySource ?? "Activity", -budget.activityCost)
                    change("Daytime stress", -budget.stressCost)
                    change("Body clock", budget.timing)
                    change("Naps & quiet rest", budget.rest)
                    LabeledContent("Energy at calculation", value: "\(energy.value)").bold()
                } header: {
                    Text("Energy changes")
                } footer: {
                    Text("Changes are estimated points on a 100-point scale. A zero can mean there was too little evidence to count a change.")
                }
                .monospacedDigit()
            }
        }
        .navigationTitle(example ? "Sample Scores" : "Score Details")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var stressMessage: String {
        if report.snapshot.state == "active" { return "Stress pauses during exercise and for 30 minutes after a workout." }
        if report.stressDays > 0 { return "Found \(report.stressDays) of 7 comparable days." }
        return "Check that HRV is enabled in Metrics and that your watch has recorded a recent resting reading."
    }

    private func change(_ label: String, _ amount: Int) -> some View {
        LabeledContent(label, value: amount > 0 ? "+\(amount)" : "\(amount)")
    }
}
