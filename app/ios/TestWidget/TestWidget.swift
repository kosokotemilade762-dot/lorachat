import SwiftUI
import WidgetKit

// A test only (docs/PHASE_BIG_UPDATE.md): can iloader and a free Apple ID install
// an app that contains a widget? It shows fixed text and reads nothing.
struct TestEntry: TimelineEntry {
    let date: Date
}

struct TestProvider: TimelineProvider {
    func placeholder(in context: Context) -> TestEntry { TestEntry(date: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (TestEntry) -> Void) {
        completion(TestEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TestEntry>) -> Void) {
        completion(Timeline(entries: [TestEntry(date: Date())], policy: .never))
    }
}

struct TestWidgetView: View {
    let entry: TestEntry

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            Text("LoRaChat").font(.headline)
            Text("The widget works").font(.subheadline)
            Text(entry.date, style: .time).font(.caption)
        }
        if #available(iOS 17.0, *) {
            content.containerBackground(.background, for: .widget)
        } else {
            content.padding()
        }
    }
}

@main
struct TestWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LoRaChatTest", provider: TestProvider()) { entry in
            TestWidgetView(entry: entry)
        }
        .configurationDisplayName("LoRaChat test")
        .description("Only checks that widgets can be installed.")
        .supportedFamilies([.systemSmall])
    }
}
