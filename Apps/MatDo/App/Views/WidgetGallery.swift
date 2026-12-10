#if DEBUG
import MatKit
import SwiftUI
import WidgetKit

/// The screenshots of the widgets (DEBUG, `MATDO_WIDGET_GALLERY=1`): the widget views of the extension drawn in the sizes of an iPhone 18 Pro Max,
/// fed from the lists of the app as the snapshot would carry them. The real widgets on the home screen are the same views.
struct WidgetGallery: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let page: Int

    var body: some View {
        let snapshot = WidgetSync.snapshot(model.connections.compactMap { model.stores[$0.id] }, current: model.currentID)
        let today = TaskListConfiguration(view: .today)
        let upcoming = TaskListConfiguration(view: .upcoming)
        ScrollView {
            VStack(spacing: 22) {
                if page == 1 {
                    HStack(spacing: 22) {
                        tile(TasksWidgetView(entry: entry(today, snapshot), forcedFamily: .systemSmall), width: 170, height: 170)
                        tile(QuickAddWidgetView(forcedFamily: .systemSmall), width: 170, height: 170, fill: MatTheme.doRed)
                    }
                    tile(TasksWidgetView(entry: entry(today, snapshot), forcedFamily: .systemMedium), width: 364, height: 170)
                    tile(TasksWidgetView(entry: entry(upcoming, snapshot), forcedFamily: .systemLarge), width: 364, height: 382)
                } else {
                    tile(TasksWidgetView(entry: entry(today, snapshot), forcedFamily: .systemLarge), width: 364, height: 382)
                    lockScreen(snapshot)
                }
            }
            .padding(.vertical, 30)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: scheme == .dark ? [Color(hex: 0x2B1B3A), Color(hex: 0x0E1A2B)] : [Color(hex: 0xF6C9A8), Color(hex: 0xB9D3F0)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .accessibilityIdentifier("widgetGallery")
    }

    private func entry(_ configuration: TaskListConfiguration, _ snapshot: WidgetSnapshot) -> TasksEntry {
        TasksEntry(date: Date(), configuration: configuration, snapshot: snapshot, hidden: WidgetFeed.hiddenTasks())
    }

    private func tile(_ content: some View, width: CGFloat, height: CGFloat, fill: Color? = nil) -> some View {
        content
            .padding(16)
            .frame(width: width, height: height)
            .background(fill ?? Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, scheme)
    }

    /// The lock screen: the clock, the inline widget above it, circular and rectangular below.
    private func lockScreen(_ snapshot: WidgetSnapshot) -> some View {
        let today = TaskListConfiguration(view: .today)
        return VStack(spacing: 10) {
            TasksWidgetView(entry: entry(today, snapshot), forcedFamily: .accessoryInline)
                .font(.subheadline.weight(.semibold))
            Text(Date(), format: .dateTime.hour().minute())
                .font(.system(size: 84, weight: .semibold, design: .rounded))
            HStack(spacing: 14) {
                TasksWidgetView(entry: entry(today, snapshot), forcedFamily: .accessoryCircular)
                    .frame(width: 64, height: 64)
                QuickAddWidgetView(forcedFamily: .accessoryCircular)
                    .frame(width: 64, height: 64)
                TasksWidgetView(entry: entry(today, snapshot), forcedFamily: .accessoryRectangular)
                    .frame(width: 170, height: 64)
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(width: 380)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}
#endif
