import AppKit
import NotchCore
import SwiftUI

enum BeforeAfterMode: String, CaseIterable, Identifiable {
    case split = "Split"
    case sideBySide = "Side by side"
    case blink = "Blink"
    case changes = "Changes"

    var id: Self { self }
}

/// The agent detail's Before/After: the session's local page at the prompt and at Stop, and
/// screenshots the agent sent with `shiba proof`, in four modes, newest first. With neither it
/// is the code diff alone, with no picker.
struct BeforeAfterSection: View {
    let model: AppModel
    let sessionId: String
    /// nil follows the newest turn as new ones arrive.
    @State private var selectedTurn: UUID?

    var body: some View {
        let turns = Array(model.captures(for: sessionId).reversed())
        if turns.isEmpty {
            ChangesSection(model: model, sessionId: sessionId)
        } else {
            let index = selectedTurn.flatMap { id in turns.firstIndex { $0.id == id } } ?? 0
            viewer(turns: turns, index: index)
        }
    }

    private func viewer(turns: [TurnCapture], index: Int) -> some View {
        let turn = turns[index]
        // The code diff belongs to the newest turn. When that turn is a hidden empty
        // comparison, the diff goes under the first card shown, on its own.
        let newest = model.turnCaptures.timeline(for: sessionId).last
        let isLatest = turn.id == newest?.id
        let newestHidden = index == 0 && newest?.isEmptyComparison == true
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CapsSectionHeader(title: "Before / After", count: nil)
                Spacer(minLength: 8)
                if turns.count > 1 || turn.hasPair {
                    TurnPager(index: index, count: turns.count) {
                        selectedTurn = $0 == 0 ? nil : turns[$0].id
                    }
                }
            }
            if turn.hasPair {
                ModePicker(selection: Binding(
                    get: { model.beforeAfterMode }, set: { model.beforeAfterMode = $0 }))
            }
            TurnCaptureCard(model: model, sessionId: sessionId, turn: turn, mode: activeMode(turn))
            if newestHidden || isLatest && (activeMode(turn) == .changes || !turn.hasPair) {
                ChangesSection(model: model, sessionId: sessionId, showsHeader: false)
            }
        }
    }

    private func activeMode(_ turn: TurnCapture) -> BeforeAfterMode? {
        turn.hasPair ? model.beforeAfterMode : nil
    }
}

/// "‹ 1 of 3 ›": the newest turn is 1, and the right chevron counts up to older turns.
private struct TurnPager: View {
    let index: Int
    let count: Int
    let select: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            step("chevron.left", to: index - 1, label: "Newer turn")
            Text("\(index + 1) of \(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(index)))
                .animation(.smooth(duration: 0.2), value: index)
                .fixedSize()
            step("chevron.right", to: index + 1, label: "Older turn")
        }
        .padding(.trailing, 4)
    }

    private func step(_ symbol: String, to target: Int, label: String) -> some View {
        let enabled = (0..<count).contains(target)
        return Button { select(target) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .foregroundStyle(enabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.5))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// Segments switch instantly: this is flipped many times while comparing.
private struct ModePicker: View {
    @Binding var selection: BeforeAfterMode

    var body: some View {
        HStack(spacing: 2) {
            ForEach(BeforeAfterMode.allCases) { mode in
                let selected = mode == selection
                Button { selection = mode } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selected ? Theme.surfaceControl : Theme.surfaceNone))
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surfaceCard))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Comparison mode")
    }
}

/// Header (page, time, prompt, % changed), the stage, then the file actions.
private struct TurnCaptureCard: View {
    let model: AppModel
    let sessionId: String
    let turn: TurnCapture
    /// nil when the turn has no pair to compare.
    let mode: BeforeAfterMode?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CaptureHeader(turn: turn)
            if let mode {
                CompareStage(turn: turn, mode: mode)
            } else {
                PartialStage(turn: turn)
            }
            if let file = shownFile {
                CaptureActions(file: file) {
                    model.attachToReply([file], sessionId: sessionId)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground())
    }

    /// The image the footer acts on: the overlay in Changes, otherwise the newest shot.
    private var shownFile: URL? {
        if mode == .changes, let heatmap = turn.diff?.heatmap { return heatmap }
        return turn.after?.shot?.file ?? turn.before.shot?.file
    }
}

private struct CaptureHeader: View {
    let turn: TurnCapture

    private var shot: CapturedShot? { turn.after?.shot ?? turn.before.shot }

    private var editedNote: String? {
        if turn.before.shot?.editedDuringCapture == true {
            return "Claude changed files while Before was captured, so it may show the change"
        }
        if turn.after?.shot?.editedDuringCapture == true {
            return "Claude changed files after the turn ended, before After was captured"
        }
        return nil
    }

    private var pageURL: URL? { shot?.finalURL ?? turn.url }

    /// The line under the header: the prompt of a page turn, the title of an agent proof.
    private var caption: String? {
        if case let .agent(title) = turn.source { return title }
        return turn.prompt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if turn.source.isAgent {
                    Tag(text: "Sent by agent", color: Theme.statusWorkingText)
                        .help("The agent sent these screenshots with shiba proof")
                }
                if let pageURL {
                    Text(verbatim: Self.pageLabel(pageURL))
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(pageURL.absoluteString)
                }
                if let status = shot?.statusCode, !(200..<300).contains(status) {
                    Tag(text: "\(status)", color: Theme.statusWarning)
                }
                if let shot, !shot.isComplete {
                    Tag(text: "May be incomplete", color: Theme.textTertiary)
                        .help("The page was still loading or changing after 5 seconds")
                }
                if let note = editedNote {
                    Tag(text: "Edited during capture", color: Theme.statusWarning).help(note)
                }
                Text("·").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                AgeText(since: shot?.at ?? turn.startedAt)
                Spacer(minLength: 6)
                if let diff = turn.diff { ChangedPill(label: diff.label) }
            }
            if let caption {
                Text(verbatim: caption)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textUserPrompt)
                    .lineLimit(2)
                    .help(caption)
            }
        }
        .padding(.horizontal, 6)
    }

    /// `localhost:3000 /settings`: host and port, then the path.
    static func pageLabel(_ url: URL) -> String {
        let host = url.port.map { "\(url.host ?? "localhost"):\($0)" } ?? (url.host ?? "")
        let path = url.path.isEmpty ? "/" : url.path
        let query = url.query.map { "?\($0)" } ?? ""
        return "\(host) \(path)\(query)"
    }
}

struct ChangedPill: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.statusWorkingText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.statusWorking.opacity(0.18)))
            .fixedSize()
    }
}

private struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.surfaceControl))
            .fixedSize()
    }
}

/// Copy, reveal in Finder, open, and Attach to reply, which puts the PNG's path in the
/// message draft so Claude can read the file.
private struct CaptureActions: View {
    let file: URL
    let attach: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            icon("doc.on.doc", help: "Copy image", action: copy)
            icon("folder", help: "Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
            icon("arrow.up.forward.square", help: "Open") { NSWorkspace.shared.open(file) }
            Spacer(minLength: 8)
            Button("Attach to reply", action: attach)
                .buttonStyle(ActionButtonStyle(fill: Theme.surfaceControl))
                .help("Adds this image's path to the message field")
        }
    }

    private func icon(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.surfaceControl))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func copy() {
        guard let image = CaptureImages.image(at: file) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([image, file as NSURL])
    }
}
