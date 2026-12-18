import FoundationModels
import SwiftUI

struct CoachView: View {
    let report: WellnessReport
    let history: DailyHistory
    @State private var answer: String?
    @State private var running = false
    @AppStorage("wakeMinutes") private var wake = 420

    private var facts: [String] {
        let date = history.asOf
        var result = [history.briefing]
        if let day = history.day(date), let score = day.score {
            result.append("Morning recovery was \(score) out of 100.")
            result.append(contentsOf: day.factors.prefix(2))
        }
        if let load = history.activity(date)?.strain {
            result.append("Cardio strain reached \(load.oneDecimal) out of 21.")
        }
        let plan = history.sleepPlan(now: date, wakeMinutes: wake)
        result.append("Planned sleep duration was \(duration(plan.targetMinutes)).")
        if let energy = report.snapshot.energy {
            result.append("Energy at refresh was \(energy.value) out of 100.")
        }
        return result
    }

    var body: some View {
        List {
            Section {
                ForEach(facts.indices, id: \.self) { Text(facts[$0]) }
            } header: {
                Text(history.asOf, format: .dateTime.month().day().hour().minute())
            }
            Section {
                if SystemLanguageModel.default.isAvailable {
                    if let answer { Text(answer) }
                    if running { ProgressView("Writing recap…") }
                    else {
                        Button("Summarize on This iPhone", systemImage: "sparkles") {
                            running = true
                            Task {
                                defer { running = false }
                                let session = LanguageModelSession(instructions: """
                                Summarize only the supplied personal wellness observations in two plain sentences.
                                Preserve uncertainty. Never infer causes, give medical or training advice, or add facts.
                                """)
                                do { answer = try await session.respond(to: facts.joined(separator: "\n")).content }
                                catch { answer = "A recap couldn’t be generated. The original observations are above." }
                            }
                        }
                    }
                } else { Text("On-device AI is unavailable. The observations above work without it.") }
            } header: { Text("Optional AI recap") } footer: {
                Text("Only the observations above go to the on-device model. Recaps can contain mistakes. Check the original measurements before relying on them.")
            }
        }
        .navigationTitle("Daily review")
    }
}
