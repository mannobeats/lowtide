import LowtideKit
import SwiftUI

/// The library at a glance, where a picked app's files would be: what hasn't
/// been opened, where apps come from, and all of them as a map. It shows
/// what the list shows, so a filter or a search redraws it.
struct AppsOverview: View {
    @Environment(\.palette) private var palette
    private var model = InstalledAppsModel.shared
    let apps: [InstalledApp]
    let filter: AppsFilter
    let checked: Set<String>
    let show: (AppsFilter) -> Void
    let pick: (InstalledApp) -> Void
    let uninstall: (InstalledApp) -> Void

    init(apps: [InstalledApp], filter: AppsFilter, checked: Set<String>, show: @escaping (AppsFilter) -> Void,
         pick: @escaping (InstalledApp) -> Void, uninstall: @escaping (InstalledApp) -> Void) {
        self.apps = apps
        self.filter = filter
        self.checked = checked
        self.show = show
        self.pick = pick
        self.uninstall = uninstall
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            if !model.apps.isEmpty { SourceBar(apps: model.apps, filter: filter, show: show) }
            if model.apps.isEmpty || (model.totalBytes == 0 && model.measuring > 0) {
                SpaceMapSkeleton()
            } else if apps.isEmpty {
                Color.clear
            } else {
                map
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var map: some View {
        // Apps too small to see would only make slivers: they share a tile.
        let total = Double(max(apps.compactMap(\.bytes).reduce(0, +), 1))
        let sized = apps.filter { ($0.bytes ?? 0) > 0 }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
        let shown = sized.prefix(90).filter { Double($0.bytes ?? 0) / total > 0.0012 }
        let rest = sized.dropFirst(shown.count)
        var tiles = shown.map { app in
            MapTile(id: app.id, name: app.name, bytes: app.bytes, weight: Double(app.bytes ?? 0),
                    look: checked.contains(app.id) ? .chosen : light(app).map(MapTile.Look.lit) ?? .quiet, path: app.path, icon: true,
                    note: [appsLastOpened(app), app.source.label].compactMap(\.self).joined(separator: " · "))
        }
        if !rest.isEmpty {
            tiles.append(MapTile(id: "rest", name: "+\(rest.count)", bytes: rest.compactMap(\.bytes).reduce(0, +),
                                 weight: Double(rest.compactMap(\.bytes).reduce(0, +)), look: .rest, note: "\(rest.count) small apps"))
        }
        return SpaceMap(tiles, caption: filter == .all ? "Pick an app to see everything it keeps" : filter.label,
                        key: MapKey(dim: "Unused", bright: "Used today")) { tile, _ in
            if let app = apps.first(where: { $0.id == tile.id }) { pick(app) }
        } menu: { tile in
            if let app = apps.first(where: { $0.id == tile.id }) {
                PathMenu(app.path)
                if !app.protected {
                    Divider()
                    Button("Uninstall…", role: .destructive) { uninstall(app) }
                }
            }
        }
    }

    /// Bright for today, fading over three months; nothing after that.
    private func light(_ app: InstalledApp) -> Double? {
        if app.unused() { return nil }
        guard let used = app.lastUsed ?? app.added else { return nil }
        let days = Date().timeIntervalSince(used) / 86_400
        return max(0, 1 - log(1 + max(days, 0)) / log(91))
    }
}

/// Where the apps came from, by size; a part filters the list and the map.
private struct SourceBar: View {
    @Environment(\.palette) private var palette
    @Environment(\.spaceHue) private var hue
    let apps: [InstalledApp]
    let filter: AppsFilter
    let show: (AppsFilter) -> Void

    private struct Part: Identifiable {
        let source: InstalledApp.Source
        let count: Int
        let bytes: Int64
        var id: String { source.rawValue }
    }

    var body: some View {
        let parts = Dictionary(grouping: apps, by: \.source)
            .map { Part(source: $0.key, count: $0.value.count, bytes: $0.value.compactMap(\.bytes).reduce(0, +)) }
            .sorted { $0.bytes > $1.bytes }
        let sum = Double(max(parts.reduce(0) { $0 + $1.bytes }, 1))
        VStack(alignment: .leading, spacing: Space.sm) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        Rectangle().fill(tone(index).color)
                            .opacity(dimmed(part) ? 0.3 : 1)
                            .frame(width: max(4, (geo.size.width - CGFloat(parts.count - 1) * 2) * Double(part.bytes) / sum))
                            .onTapGesture { toggle(part) }
                    }
                }
            }
            .frame(height: 6)
            .clipShape(.capsule)
            .animation(Motion.slow, value: parts.map(\.bytes))
            .accessibilityHidden(true)
            FlowLayout(spacing: Space.lg) {
                ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                    Button { toggle(part) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(tone(index).color).frame(width: 7, height: 7)
                            Text(part.source.label).foregroundStyle((filter == AppsFilter(part.source) ? palette.ink : palette.ink2).color)
                            Text("\(part.count) · \(LowtideFormat.bytes(part.bytes))").foregroundStyle(palette.ink4.color)
                        }
                        .font(.ui(.xs)).monospacedDigit().lineLimit(1)
                        .opacity(dimmed(part) ? 0.6 : 1)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == AppsFilter(part.source) ? .isSelected : [])
                }
            }
        }
        .animation(Motion.fast, value: filter)
    }

    private func dimmed(_ part: Part) -> Bool {
        [.appStore, .homebrew, .setapp, .direct].contains(filter) && filter != AppsFilter(part.source)
    }

    private func toggle(_ part: Part) {
        let mine = AppsFilter(part.source)
        show(filter == mine ? .all : mine)
    }

    private func tone(_ index: Int) -> ColorValue { palette.place(hue).opacity([0.95, 0.62, 0.38, 0.22][min(index, 3)]) }
}
