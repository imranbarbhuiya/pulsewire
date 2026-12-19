import SwiftUI

struct AssistantPermissionFields: View {
    typealias Selection = AssistantPermissions.Selection
    typealias Score = AssistantPermissions.Score
    typealias Summary = AssistantPermissions.Summary

    @Binding var selection: Selection
    /// An existing custom grant limits both the choices and their history windows.
    let limit: Selection?
    let origins: [String]

    var body: some View {
        if limit?.current.isEmpty != true {
            Section {
                choices(Score.current, selected: $selection.current, allowed: limit?.current, name: \.title)
            } header: { Text("Current scores") } footer: {
                Text("Shares only each selected value and whether it’s current. No measurement times or history.")
            }
        }
        if limit?.trends.isEmpty != true || limit?.summaries.isEmpty != true || limit?.readings.isEmpty != true {
            history
        }
        if limit == nil || (limit?.noteDays ?? 0) > 0 || limit?.writeNotes == true {
            Section {
                if limit?.noteDays != 0 {
                    window("Read notes", value: $selection.noteDays, zero: "Off", max: limit?.noteDays)
                }
                if limit?.writeNotes != false { Toggle("Add notes", isOn: $selection.writeNotes) }
            } header: { Text("Receiver notes") } footer: {
                Text("Notes are shared across authorized assistants. Your iPhone journal is never included.")
            }
        }
        if (!origins.isEmpty && limit == nil) || limit?.hasEvents == true {
            notifications
        }
    }

    private var history: some View {
        Section {
            if limit?.trends.isEmpty != true {
                DisclosureGroup {
                    choices(Score.allCases, selected: $selection.trends, allowed: limit?.trends, name: \.title)
                    window("Trend history", value: $selection.trendDays, max: limit?.trendDays)
                } label: { category("Score trends", icon: "chart.xyaxis.line", count: selection.trends.count) }
            }
            if limit?.summaries.isEmpty != true {
                DisclosureGroup {
                    choices(Summary.allCases, selected: $selection.summaries, allowed: limit?.summaries, name: \.title)
                    window("Summary history", value: $selection.summaryDays, max: limit?.summaryDays)
                } label: { category("Daily summaries", icon: "calendar", count: selection.summaries.count) }
            }
            if limit?.readings.isEmpty != true {
                DisclosureGroup {
                    window("Readings", value: $selection.readingDays, zero: (limit?.readingDays ?? 0) == 0 ? "Latest only" : nil, max: limit?.readingDays)
                    choices(HealthMetric.allCases, selected: $selection.readings, allowed: limit?.readings, name: \.rawValue)
                } label: { category("Individual readings", icon: "waveform.path.ecg", count: selection.readings.count) }
            }
        } header: { Text("Health data") } footer: {
            Text("Trends and totals use UTC dates. A daily value may come from one measurement. Individual readings include exact times and IDs. Latest only can return an older reading.")
        }
    }

    private var notifications: some View {
        Section {
            if limit?.wellnessEvents != false { Toggle("Score updates", isOn: $selection.wellnessEvents) }
            if limit?.eventMetrics.isEmpty != true {
                DisclosureGroup {
                    choices(HealthMetric.allCases, selected: $selection.eventMetrics, allowed: limit?.eventMetrics, name: \.rawValue)
                } label: { category("Reading updates", icon: "bell", count: selection.eventMetrics.count) }
            }
            if selection.hasEvents {
                if let origin = limit?.eventOrigin {
                    LabeledContent("Callback origin", value: origin)
                    if !origins.contains(origin) {
                        Text("This origin is no longer enabled. Remove event permissions to save.").foregroundStyle(.orange)
                    }
                } else {
                    Picker("Callback origin", selection: $selection.eventOrigin) {
                        Text("Choose…").tag(String?.none)
                        ForEach(origins, id: \.self) { origin in Text(origin).tag(Optional(origin)) }
                    }
                }
            }
        } header: { Text("Event notifications") } footer: {
            Text("Allow one destination to receive update times and counts for selected data. This does not grant access to measured values.")
        }
        .onChange(of: selection.hasEvents) {
            selection.eventOrigin = selection.hasEvents ? limit?.eventOrigin : nil
        }
    }

    private func category(_ title: String, icon: String, count: Int) -> some View {
        LabeledContent {
            Text(count == 0 ? "Off" : "\(count)").monospacedDigit()
        } label: {
            Label(title, systemImage: icon)
        }
    }

    private func window(_ label: String, value: Binding<Int>, zero: String? = nil, max: Int?) -> some View {
        Picker(label, selection: value) {
            if let zero { Text(zero).tag(0) }
            if (max ?? 30) >= 7 { Text("7 days").tag(7) }
            if (max ?? 30) >= 30 { Text("30 days").tag(30) }
        }
    }

    private func choices<T: Hashable>(_ items: [T], selected: Binding<Set<T>>, allowed: Set<T>?,
                                      name: KeyPath<T, String>) -> some View {
        ForEach(items.filter { allowed?.contains($0) ?? true }, id: \.self) { item in
            Toggle(item[keyPath: name], isOn: Binding(
                get: { selected.wrappedValue.contains(item) },
                set: { enabled in
                    if enabled { selected.wrappedValue.insert(item) }
                    else { selected.wrappedValue.remove(item) }
                }
            ))
        }
    }
}
