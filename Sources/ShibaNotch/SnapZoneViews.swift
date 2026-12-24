import NotchCore
import SwiftUI

/// A window being dragged over the notch.
struct SnapDrag: Equatable {
    var hovered: SnapSlot?
}

/// Each layout as a small screen; the part under the pointer fills orange. The panel never gets
/// the drag's events, so the controller hit-tests the frames this reports.
struct SnapZonesView: View {
    let model: AppModel
    let drag: SnapDrag

    private static let screenAspect: CGFloat = 16 / 10
    private static let gap: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ForEach(SnapLayout.allCases, id: \.self, content: layoutTile)
            }
            Text(drag.hovered?.name ?? "Drop the window on a part of a layout")
                .font(.system(size: 11, weight: drag.hovered == nil ? .regular : .semibold))
                .foregroundStyle(drag.hovered == nil ? Theme.textTertiary : Theme.textPrimary)
                .frame(maxWidth: .infinity)
                .contentTransition(.opacity)
        }
        .padding(.vertical, 4)
    }

    private func layoutTile(_ layout: SnapLayout) -> some View {
        VStack(spacing: 5) {
            GeometryReader { proxy in
                ForEach(layout.parts.indices, id: \.self) { index in
                    part(SnapSlot(layout: layout, index: index), in: proxy.size)
                }
            }
            .aspectRatio(Self.screenAspect, contentMode: .fit)
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.progressTrack, lineWidth: 1))
            Text(layout.title)
                .font(.system(size: 10))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(layout.title)
    }

    private func part(_ slot: SnapSlot, in size: CGSize) -> some View {
        let unit = slot.layout.parts[slot.index]
        let rect = CGRect(
            x: unit.minX * size.width, y: unit.minY * size.height,
            width: unit.width * size.width, height: unit.height * size.height
        ).insetBy(dx: Self.gap / 2, dy: Self.gap / 2)
        let isHovered = drag.hovered == slot
        return RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(isHovered ? Theme.statusAttention : Theme.surfaceControl)
            .frame(width: max(rect.width, 0), height: max(rect.height, 0))
            // Read before .position: after it, every part reports the whole tile.
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                model.snapSlotFrames[slot] = frame
            }
            .position(x: rect.midX, y: rect.midY)
            .animation(.easeOut(duration: 0.1), value: isHovered)
    }
}
