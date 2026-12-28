import NotchCore
import SwiftUI

enum SizeText {
    static func of(_ usage: DiskUsage?) -> String {
        usage.map { format(kilobytes: $0.kilobytes) } ?? "?"
    }

    static func format(kilobytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: kilobytes * 1024, countStyle: .file)
    }
}

/// What cleaning an item would cost, carried by the tile's color and its legend.
enum TileTone: CaseIterable {
    case safe
    case review
    case work
    case busy

    var fill: Color {
        switch self {
        case .safe: Theme.tileSafe
        case .review: Theme.tileReview
        case .work: Theme.tileWork
        case .busy: Theme.surfaceCard
        }
    }

    var secondaryText: Color { self == .busy ? Theme.textSecondary : Theme.tileTextSecondary }

    var legend: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        case .work: "Has work"
        case .busy: "In progress"
        }
    }

    var legendDot: Color { self == .busy ? Theme.statusNeutral : fill }

    static func of(_ verdict: WorktreeVerdict) -> TileTone {
        guard case let .kept(reasons) = verdict else { return .safe }
        if reasons.contains(where: \.meansUnsavedWork) { return .work }
        if reasons.contains(where: \.meansInProgress) { return .busy }
        return .review
    }

    static func of(_ safety: CacheSafety) -> TileTone {
        switch safety {
        case .safe: .safe
        case .review: .review
        case .neverTouch: .busy
        }
    }
}

private extension KeepReason {
    var meansUnsavedWork: Bool {
        switch self {
        case .dirty, .statusUnknown, .unpushed, .unpushedUnknown: true
        default: false
        }
    }

    var meansInProgress: Bool {
        switch self {
        case .prOpen, .sessionActive, .locked, .prunable: true
        default: false
        }
    }
}

struct CleanerSection: View {
    let model: CleanerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error = model.actionError { ErrorBanner(text: error) }
            if let request = model.confirmation {
                CleanerConfirmationCard(request: request, model: model)
            } else {
                CleanerActionBar(model: model)
                VStack(alignment: .leading, spacing: 20) {
                    SafeToDelete(model: model)
                    WorktreeHeatmap(model: model)
                    CacheHeatmap(model: model)
                }
                .padding(.top, 8)
            }
        }
        .onAppear { model.tabOpened() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Storage").font(.headline)
            ForEach(TileTone.allCases, id: \.self) { tone in
                HStack(alignment: .center, spacing: 4) {
                    Circle().fill(tone.legendDot).frame(width: 7, height: 7)
                    Text(tone.legend)
                }
                .font(.system(size: 10))
                .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            if model.isScanning { ProgressView().controlSize(.mini) }
            Button("Rescan") { model.rescan() }
                .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
                .disabled(model.isWorking || model.confirmation != nil)
        }
        .padding(.horizontal, 8)
    }
}

/// The one place actions live: a summary until a tile is selected, then that tile's actions.
private struct CleanerActionBar: View {
    let model: CleanerModel

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { summary }
            Spacer(minLength: 8)
            actions
        }
        .padding(8)
        .padding(.leading, 4)
        .frame(minHeight: 44)
        .background(CardBackground())
        .disabled(model.isWorking)
    }

    @ViewBuilder private var summary: some View {
        if let row = model.selectedRow {
            Text(row.name).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .lineLimit(1).truncationMode(.middle)
            Text(verdictText(row)).font(.caption2).foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
        } else if let entry = model.selectedCache {
            Text(entry.title).font(.system(size: 12, weight: .semibold, design: .monospaced))
            Text(entry.note).font(.caption2).foregroundStyle(Theme.textSecondary)
        } else {
            Text("\(SizeText.format(kilobytes: model.safeKilobytes)) safe to reclaim")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .monospacedDigit()
            Text(model.isScanning ? "Scanning worktrees and caches" : "Select a tile to act on it")
                .font(.caption2).foregroundStyle(Theme.textTertiary)
        }
    }

    @ViewBuilder private var actions: some View {
        if let row = model.selectedRow {
            WorktreeActions(row: row, model: model)
        } else if let entry = model.selectedCache, entry.action != .reportOnly {
            Button("Clean…") { model.ask(.cleanCache(entry)) }
                .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
        }
    }

    private func verdictText(_ row: WorktreeRow) -> String {
        switch model.verdict(for: row) {
        case .safe: "Safe to remove · \(row.path)"
        case let .kept(reasons): "Kept: " + reasons.map(\.label).joined(separator: ", ")
        }
    }
}

private struct WorktreeActions: View {
    let row: WorktreeRow
    let model: CleanerModel

    var body: some View {
        let inUse = model.isInUse(row)
        let nodeModules = (model.usage[row.path] ?? nil)?.nodeModulesKilobytes ?? 0
        HStack(spacing: 8) {
            if !inUse, nodeModules > 0 {
                Button("Drop node_modules · \(SizeText.format(kilobytes: nodeModules))") {
                    model.ask(.dropNodeModules(row))
                }
                .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
            }
            if model.verdict(for: row).isSafe {
                Button("Remove…") { model.askRemove(row) }
                    .buttonStyle(ActionButtonStyle(fill: Theme.actionDestructive))
            } else if row.entry.branch == nil, !inUse, !row.entry.isLocked,
                !row.entry.isPrunable
            {
                Button("Remove…") { model.askRemoveDetached(row) }
                    .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
            }
        }
        .fixedSize()
    }
}

/// Three equal flexible columns. The grid proposes each column's width on the first pass, so a
/// long size or badge can neither widen the panel nor draw a squeezed first frame.
private struct HeatGrid<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    @ViewBuilder let tile: (Item) -> Tile

    private static var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8, alignment: .top), count: 3)
    }

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 8) {
            ForEach(items) { item in tile(item) }
        }
    }
}

private struct WorktreeHeatmap: View {
    let model: CleanerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(model.repos, id: \.repo) { scan in
                if case let .scanned(rows) = scan.status, !rows.isEmpty {
                    repoGroup(scan.repo, rows: model.ordered(rows))
                }
            }
            if model.hasNoReposConf {
                Text("No worktrees to scan: list repos in ~/hconfig/repos.conf")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8)
            }
            if !quietRepos.isEmpty {
                Text(quietRepos.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8)
            }
        }
    }

    private func repoGroup(_ repo: RepoEntry, rows: [WorktreeRow]) -> some View {
        let total = rows.map(model.kilobytes).reduce(0, +)
        return VStack(alignment: .leading, spacing: 8) {
            GroupHeader(
                title: repo.name,
                detail: "\(rows.count == 1 ? "1 worktree" : "\(rows.count) worktrees") · "
                    + SizeText.format(kilobytes: total))
            HeatGrid(items: rows) { row in WorktreeTile(row: row, model: model) }
        }
    }

    /// Repos with nothing to show still get named, so a missing clone is visible.
    private var quietRepos: [String] {
        model.repos.compactMap { scan in
            switch scan.status {
            case let .scanned(rows) where rows.isEmpty: "\(scan.repo.name): no worktrees"
            case .scanned: nil
            case .missing: "\(scan.repo.name): not cloned"
            case .notGitRepo: "\(scan.repo.name): not a git repo"
            }
        }
    }
}

private struct WorktreeTile: View {
    let row: WorktreeRow
    let model: CleanerModel

    var body: some View {
        let verdict = model.verdict(for: row)
        let tone = TileTone.of(verdict)
        HeatTile(
            title: row.name, badge: badge(verdict: verdict, tone: tone),
            size: model.usage[row.path].map(SizeText.of) ?? "…", caption: caption(verdict),
            tone: tone, isSelected: model.selection == .worktree(row.path)
        ) {
            model.toggleSelection(.worktree(row.path))
        }
        .panelHint(row.path)
        .accessibilityHint(row.path)
    }

    private func badge(verdict: WorktreeVerdict, tone: TileTone) -> String {
        guard case let .kept(reasons) = verdict else { return "Safe" }
        if model.isInUse(row) { return "In use" }
        if reasons.contains(.prOpen) { return "PR open" }
        if reasons.contains(.detached) { return "Detached" }
        return tone.legend
    }

    private func caption(_ verdict: WorktreeVerdict) -> String {
        var parts: [String] = []
        if let pr = row.pr.pullRequest { parts.append("#\(pr.number) \(pr.state.rawValue)") }
        if let date = row.lastCommitAt { parts.append(ShortAge.format(since: date, now: Date())) }
        if case let .kept(reasons) = verdict,
            let first = reasons.first(where: { $0 != .prOpen && $0 != .detached })
        {
            parts.append(first.label)
        }
        return parts.joined(separator: " · ")
    }
}

private struct CacheHeatmap: View {
    let model: CleanerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupHeader(title: "Caches", detail: "\(model.caches.count) locations")
            HeatGrid(items: model.caches) { entry in CacheTile(entry: entry, model: model) }
        }
    }
}

private struct CacheTile: View {
    let entry: CacheEntry
    let model: CleanerModel

    var body: some View {
        HeatTile(
            title: entry.title, badge: entry.safety.label, size: size, caption: caption,
            tone: TileTone.of(entry.safety), isSelected: model.selection == .cache(entry.id)
        ) {
            model.toggleSelection(.cache(entry.id))
        }
        .panelHint(entry.path ?? "")
        .accessibilityHint(entry.path ?? "")
    }

    private var caption: String {
        guard case let .command(command) = entry.action else { return entry.note }
        return "Cleaned by \(command.tool) · not in total"
    }

    private var size: String {
        guard entry.path != nil else { return "—" }
        guard let measured = model.cacheUsage[entry.id] else { return "…" }
        return measured.map { SizeText.format(kilobytes: $0.kilobytes) } ?? "absent"
    }
}

/// Everything that is safe right now in one place, for when space is needed fast. Each item is
/// still checked again, one by one, when the batch runs.
private struct SafeToDelete: View {
    let model: CleanerModel

    var body: some View {
        let rows = model.safeRows
        let caches = model.safeCaches
        if !rows.isEmpty || !caches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    GroupHeader(
                        title: "Safe to delete",
                        detail: "\(rows.count + caches.count) items · "
                            + SizeText.format(kilobytes: model.safeKilobytes))
                    Spacer(minLength: 8)
                    Button("Clean all…") { model.askCleanAllSafe() }
                        .buttonStyle(ActionButtonStyle(fill: Theme.actionDestructive))
                        .disabled(model.isWorking || model.isScanning)
                        .help(model.isScanning ? "Wait for the scan to finish" : "")
                        .padding(.trailing, 8)
                }
                HeatGrid(items: rows) { row in WorktreeTile(row: row, model: model) }
                HeatGrid(items: caches) { entry in CacheTile(entry: entry, model: model) }
                    .padding(.top, rows.isEmpty ? 0 : 8)
            }
        }
    }
}

private struct GroupHeader: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.headline)
            Text(detail)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One heatmap cell: the name, the size large with its badge, one caption line. Selecting it
/// moves its actions into the action bar.
private struct HeatTile: View {
    let title: String
    let badge: String
    let size: String
    let caption: String
    let tone: TileTone
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    private static let radius: CGFloat = 12

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(alignment: .center, spacing: 4) {
                    Text(size)
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.tileBadge))
                }
                Text(caption)
                    .font(.system(size: 10))
                    .foregroundStyle(tone.secondaryText)
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(shape.fill(tone.fill))
            .overlay(shape.fill(isHovering ? Theme.surfaceHover : Theme.surfaceNone))
            .overlay(shape.strokeBorder(ring, lineWidth: isSelected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(PressScaleStyle(scale: 0.985))
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
    }

    private var ring: Color {
        if isSelected { return Theme.tileSelectedRing }
        return tone == .busy ? Theme.surfaceCardRing : Theme.surfaceNone
    }
}

extension CacheSafety {
    var label: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        case .neverTouch: "Protected"
        }
    }
}
