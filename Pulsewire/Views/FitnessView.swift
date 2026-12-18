import SwiftUI
import HealthKit
import Charts

struct FitnessView: View {
    let history: DailyHistory

    var body: some View {
        let today = history.activity(history.asOf)
        let sessions = history.fitness.flatMap(\.workouts).sorted { $0.start > $1.start }
        List {
            Section {
                ScoreDial(title: "Cardio strain · out of 21", symbol: "flame.fill", color: .orange,
                          value: today?.strain, maximum: 21).padding(.vertical, 8)
                if let range = history.target(history.asOf) {
                    LabeledContent("Personal range", value: "\(range.lowerBound.oneDecimal) – \(range.upperBound.oneDecimal)")
                }
                if let today {
                    Text(today.source).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("No activity recorded for this date.").foregroundStyle(.secondary)
                }
                NavigationLink("Strain history") { TrendView(history: history, measure: .strain, tint: .orange) }
            } header: {
                Text(history.asOf, format: .dateTime.weekday().month().day())
            } footer: {
                Text("Strain estimates cardiovascular effort. It can understate strength work. The personal range uses recovery and past activity when available.")
            }
            if let today, today.steps != nil || today.exerciseMinutes != nil || today.activeEnergy != nil {
                Section("Activity") {
                    if let steps = today.steps {
                        NavigationLink { TrendView(history: history, measure: .steps, tint: .teal) } label: {
                            LabeledContent("Steps", value: steps.formatted())
                        }
                    }
                    if let minutes = today.exerciseMinutes {
                        NavigationLink { TrendView(history: history, measure: .exercise, tint: .green) } label: {
                            LabeledContent("Exercise", value: duration(minutes))
                        }
                    }
                    if let energy = today.activeEnergy { LabeledContent("Active energy", value: "\(Int(energy.rounded())) kcal") }
                }
            }
            Section("Workouts") {
                if sessions.isEmpty {
                    Text("No workouts recorded in this report. Check Workouts in Health Metrics.").foregroundStyle(.secondary)
                }
                ForEach(sessions.prefix(4).indices, id: \.self) { i in WorkoutLink(workout: sessions[i]) }
                if sessions.count > 4 {
                    NavigationLink("All workouts (\(sessions.count))") {
                        List(sessions.indices, id: \.self) { i in WorkoutLink(workout: sessions[i]) }
                            .navigationTitle("Workouts")
                    }
                }
            }
            Section("Cardio fitness") {
                ForEach([HealthMetric.vo2Max, .walkingHeartRate, .heartRateRecovery], id: \.self) { metric in
                    let measurement = Trend.vital(metric)
                    NavigationLink {
                        TrendView(history: history, measure: measurement, tint: .teal)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(measurement.title)
                            if let point = history.points(measurement, ending: history.asOf, days: 60).last {
                                Text("\(measurement.formatted(point.value)) · \(point.date.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else { Text("No readings").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }.navigationTitle("Fitness")
    }
}

extension Double {
    var oneDecimal: String { formatted(.number.precision(.fractionLength(1))) }
}

private struct WorkoutLink: View {
    let workout: WorkoutSummary
    private var activity: (String, String) {
        switch workout.activityType.flatMap(HKWorkoutActivityType.init(rawValue:)) {
        case .running: ("Run", "figure.run")
        case .cycling: ("Cycling", "figure.outdoor.cycle")
        case .walking: ("Walk", "figure.walk")
        case .hiking: ("Hike", "figure.hiking")
        case .swimming: ("Swim", "figure.pool.swim")
        case .yoga: ("Yoga", "figure.yoga")
        case .traditionalStrengthTraining, .functionalStrengthTraining: ("Strength", "dumbbell.fill")
        case .highIntensityIntervalTraining: ("Intervals", "figure.highintensity.intervaltraining")
        case .rowing: ("Rowing", "figure.rower")
        default: ("Workout", "figure.mixed.cardio")
        }
    }

    var body: some View {
        NavigationLink {
            WorkoutDetail(workout: workout).navigationTitle(activity.0)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: activity.1).font(.title2).foregroundStyle(.orange).frame(width: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(activity.0).font(.headline)
                    Text(workout.start, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(duration(Int(workout.end.timeIntervalSince(workout.start) / 60))).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
        }
    }
}

private struct WorkoutDetail: View {
    let workout: WorkoutSummary
    private let colors: [Color] = [.blue, .teal, .green, .orange, .red]
    var body: some View {
        List {
            Section {
                LabeledContent("Start", value: workout.start.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("End", value: workout.end.formatted(date: .abbreviated, time: .shortened))
                if let strain = workout.strain { LabeledContent("Strain", value: "\(strain.oneDecimal) / 21") }
                if let basis = workout.strainBasis {
                    LabeledContent("Based on", value: basis == .effort ? "Workout effort" : "Heart rate")
                }
                if let effort = workout.effort { LabeledContent("Effort", value: "\(effort.formatted()) / 10") }
                LabeledContent("Heart rate coverage", value: workout.coverage.formatted(.percent.precision(.fractionLength(0))))
                if let hr = workout.averageHR { LabeledContent("Average", value: "\(Int(hr.rounded())) bpm") }
                if let peak = workout.peakHR { LabeledContent("Peak", value: "\(Int(peak.rounded())) bpm") }
                if let recovery = workout.recoveryHR { LabeledContent("1-minute recovery", value: "\(recovery.formatted()) bpm") }
            }
            Section {
                if workout.zoneMinutes.reduce(0, +) > 0 {
                    let maxMinutes = max(1, workout.zoneMinutes.max() ?? 0)
                    ForEach(workout.zoneMinutes.indices.reversed(), id: \.self) { i in
                        let minutes = workout.zoneMinutes[i]
                        VStack(alignment: .leading) {
                            LabeledContent("Zone \(i + 1)", value: "\(minutes.oneDecimal) min")
                            ProgressView(value: minutes, total: maxMinutes).tint(colors[i])
                        }.padding(.vertical, 4).accessibilityElement(children: .combine)
                    }
                } else { Text("Too few heart rate readings to calculate zones.") }
            } header: {
                Text("Heart rate zones")
            } footer: {
                Text("Zones 1–5 start at 50%, 60%, 70%, 80% and 90% of your estimated heart rate reserve. Lower rates and gaps over 10 minutes are excluded.")
            }
        }.navigationBarTitleDisplayMode(.inline)
    }
}
