import Charts
import SwiftUI
import UserNotifications

struct SleepView: View {
    let history: DailyHistory
    let demo: Bool
    @AppStorage("wakeMinutes") private var wake = 420
    @State private var sampleWake = 420
    @State private var selected: Date?

    var body: some View {
        let now = demo ? history.asOf : Date.now
        let plan = history.sleepPlan(now: now, wakeMinutes: demo ? sampleWake : wake)
        List {
            if let night = history.nights.last(where: { selected == nil || $0.end == selected }) {
                Section {
                    Picker("Night ending", selection: Binding(get: { night.end }, set: { selected = $0 })) {
                        ForEach(history.nights.reversed(), id: \.end) { item in
                            Text(item.end, format: .dateTime.weekday().month().day()).tag(item.end)
                        }
                    }
                    SleepStages(night: night)
                    NavigationLink("Sleep history") { TrendView(history: history, measure: .sleep) }
                } footer: {
                    Text("Performance combines time asleep against your goal (85%) with continuity (15%). Unrecorded time stays blank.")
                }
            } else {
                Text("No main sleep recorded. Select Sleep Analysis in Health Metrics and wear your watch to bed.")
            }
            Section {
                HStack {
                    Image(systemName: "moon.stars.fill").font(.title).foregroundStyle(.indigo)
                    VStack(alignment: .leading) {
                        Text(plan.bedtime, format: .dateTime.weekday().hour().minute()).font(.title2.bold())
                        Text("Suggested sleep start").font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 6)
                WakePicker(minutes: demo ? $sampleWake : $wake)
                LabeledContent("Sleep target", value: duration(plan.targetMinutes)).bold()
                DisclosureGroup("How it adds up") {
                    LabeledContent("Goal", value: duration(plan.goalMinutes))
                    LabeledContent("Recent shortfall", value: "+\(duration(plan.debtMinutes))")
                    LabeledContent("Strain adjustment", value: "+\(duration(plan.activityMinutes))")
                    LabeledContent("Nap credit", value: plan.napCreditMinutes == 0 ? duration(0) : "−\(duration(plan.napCreditMinutes))")
                }
                if !demo {
                    NavigationLink("Goal & reminders") { PreferencesView() }
                }
            } header: {
                Text("Next wake · \(plan.wake.formatted(date: .abbreviated, time: .omitted))")
            } footer: {
                Text(plan.bedtime < now ? "The target start has passed for this wake time. This plan is an estimate." :
                    "Allow extra time to fall asleep. Only recorded nights and available activity inform these adjustments.")
            }
            if let night = history.nights.last(where: { selected == nil || $0.end == selected }) {
                Section("Night details") {
                    LabeledContent("Continuity", value: "\(night.efficiency)%")
                    LabeledContent("Interruptions of 5+ min", value: "\(night.interruptions)")
                    LabeledContent("Naps", value: duration(night.napMinutes))
                }
            }
        }
        .navigationTitle("Sleep")
        .onChange(of: history.asOf) { selected = nil }
    }
}

private struct SleepStages: View {
    let night: SleepNight
    private let names = ["In bed", "Asleep", "Awake", "Core", "Deep", "REM"]
    private let colors: [Color] = [.gray, .cyan, .orange, .blue, .indigo, .teal]
    private var safeStages: [SleepStageSpan] {
        night.stages.filter { names.indices.contains($0.code) && $0.end > $0.start }
    }
    private var codes: [Int] { [2, 5, 3, 4, 1, 0].filter { code in safeStages.contains { $0.code == code } } }
    private var chartCodes: [Int] { codes.isEmpty ? [1] : codes }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(duration(night.minutes)).font(.system(.title, design: .rounded, weight: .bold))
                Spacer()
                Text("\(night.performance)%").font(.title2.bold()).foregroundStyle(.indigo)
            }
            HStack {
                Text("Asleep")
                Spacer()
                Text("Performance")
            }.font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(codes, id: \.self) { code in
                        Text(names[code]).font(.caption).foregroundStyle(.secondary)
                            .frame(maxHeight: .infinity)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)
                Chart {
                    ForEach(safeStages.indices, id: \.self) { i in
                        let span = safeStages[i]
                        RectangleMark(xStart: .value("Start", span.start), xEnd: .value("End", span.end),
                                      y: .value("Stage", names[span.code]), height: .ratio(0.8))
                            .foregroundStyle(colors[span.code].gradient).cornerRadius(3)
                    }
                }
                .chartXScale(domain: night.start...night.end)
                .chartYScale(domain: chartCodes.map { names[$0] })
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
            }
            .frame(height: CGFloat(34 * max(2, codes.count)))
            HStack {
                Text(night.start, style: .time)
                Spacer()
                Text(night.end, style: .time)
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(codes, id: \.self) { code in
                let seconds = safeStages.filter { $0.code == code }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
                LabeledContent {
                    Text(duration(Int((seconds / 60).rounded())))
                } label: {
                    Label { Text(names[code]) } icon: { Circle().fill(colors[code]).frame(width: 10, height: 10) }
                }
            }
        }.padding(.vertical, 8)
    }
}

private struct WakePicker: View {
    @Binding var minutes: Int

    var body: some View {
        DatePicker("Wake time", selection: Binding(get: {
            Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        }, set: { time in
            minutes = Calendar.current.component(.hour, from: time) * 60 + Calendar.current.component(.minute, from: time)
        }), displayedComponents: .hourAndMinute)
    }
}

struct PreferencesView: View {
    @State private var settings = AppSettings.shared
    @AppStorage("wakeMinutes") private var minutes = 420
    @State private var message: String?
    @State private var pendingDate: Date?
    private let reminderID = "sleep.wind-down"

    var body: some View {
        Form {
            Section {
                Stepper(value: $settings.sleepGoal, in: 6...10, step: 0.25) {
                    LabeledContent("Sleep goal", value: duration(Int(settings.sleepGoal * 60)))
                }
                WakePicker(minutes: $minutes)
            } footer: {
                Text("Refresh after changing your goal to recalculate scores and your plan.")
            }
            Section {
                if let pendingDate {
                    LabeledContent("Scheduled", value: pendingDate.formatted(date: .abbreviated, time: .shortened))
                    Button("Cancel Reminder", role: .destructive) {
                        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [reminderID])
                        self.pendingDate = nil
                        message = nil
                    }
                }
                if let history = SyncManager.shared.report?.history, history.goal == settings.sleepGoal {
                    let time = history.sleepPlan(now: .now, wakeMinutes: minutes).bedtime.addingTimeInterval(-1800)
                    Button("Remind Me at \(time.formatted(date: .abbreviated, time: .shortened))") {
                        Task { await schedule(at: time) }
                    }.disabled(time <= .now)
                    if time <= .now { Text("The reminder time has passed for this wake time.") }
                } else { Text("Refresh your report to schedule a reminder.") }
                if let message { Text(message).foregroundStyle(.secondary) }
            } header: { Text("Wind down") } footer: {
                Text("A one-time, silent reminder 30 minutes before your suggested sleep start. Schedule it again if your plans change.")
            }
        }
        .navigationTitle("Sleep & Reminders")
        .task {
            let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
            let trigger = pending.first { $0.identifier == reminderID }?.trigger as? UNCalendarNotificationTrigger
            pendingDate = trigger?.nextTriggerDate()
        }
    }

    private func schedule(at time: Date) async {
        let center = UNUserNotificationCenter.current()
        do {
            guard try await center.requestAuthorization(options: [.alert]) else {
                message = "Enable notifications in iOS Settings for reminders."
                return
            }
            guard time > .now else { message = "This reminder time has passed."; return }
            let content = UNMutableNotificationContent()
            content.title = "Time to wind down"
            content.body = "Your planned bedtime is in 30 minutes."
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: time)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try await center.add(.init(identifier: reminderID, content: content, trigger: trigger))
            pendingDate = time
            message = nil
        } catch { message = error.localizedDescription }
    }
}
