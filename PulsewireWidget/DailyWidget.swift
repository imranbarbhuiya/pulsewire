import SwiftUI
import WidgetKit

private struct Entry: TimelineEntry {
    let date: Date
    let report: DaySummary?
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, report: DaySummary(date: .now, sleep: 87, recovery: 78, strain: 9.2))
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let entry = current()
        let midnight = Calendar.current.dateInterval(of: .day, for: entry.date)?.end ?? entry.date.addingTimeInterval(3600)
        let expired = Entry(date: midnight, report: nil)
        completion(Timeline(entries: [entry, expired], policy: .after(min(midnight, entry.date.addingTimeInterval(3600)))))
    }

    private func current() -> Entry {
        let now = Date.now
        let data = DaySummary.file.flatMap { try? Data(contentsOf: $0) }
        let report = data.flatMap { try? JSONDecoder().decode(DaySummary.self, from: $0) }
        return Entry(date: now, report: report?.isCurrent(at: now) == true ? report : nil)
    }
}

private struct SummaryWidgetView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        Group {
            if let report = entry.report {
                VStack(alignment: .leading, spacing: family == .systemSmall ? 8 : 1) {
                    if family == .systemSmall {
                        HStack {
                            Text("Today").bold()
                            Spacer()
                            Text(report.date, style: .time).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    row("Sleep", report.scores[0], .indigo)
                    row("Recovery", report.scores[1], .green)
                    row("Strain", report.scores[2], .orange)
                }.font(family == .systemSmall ? .subheadline : .caption).privacySensitive()
            } else {
                Text("Open Pulsewire to refresh or enable Widget & Watch.").font(.caption)
            }
        }.containerBackground(.background, for: .widget)
    }

    private func row(_ title: String, _ value: String, _ color: Color) -> some View {
        HStack {
            Circle().fill(color).frame(width: 6, height: 6).widgetAccentable()
            Text(title)
            Spacer(minLength: 2)
            Text(value).bold().monospacedDigit()
        }.minimumScaleFactor(0.75).lineLimit(1)
    }
}

@main
struct DailyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DailySummary", provider: Provider()) { SummaryWidgetView(entry: $0) }
            .configurationDisplayName("Daily scores")
            .description("Sleep, recovery and strain from your latest refresh.")
            .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}
