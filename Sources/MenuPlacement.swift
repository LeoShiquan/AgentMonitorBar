import CoreGraphics
import Foundation

enum MenuPlacement {
    static let spacingBelowMenuBar: CGFloat = 8
    static let screenMargin: CGFloat = 8

    static func constrainedSize(_ desired: CGSize, visibleFrame: CGRect) -> CGSize {
        let bounds = Self.availableFrame(visibleFrame)
        return CGSize(width: min(max(0, desired.width), bounds.width),
                      height: min(max(0, desired.height), bounds.height))
    }

    private static func availableFrame(_ visible: CGRect) -> CGRect {
        let dx = min(Self.screenMargin, max(0, (visible.width - 1) / 2))
        let dy = min(Self.screenMargin, max(0, (visible.height - 1) / 2))
        return visible.insetBy(dx: dx, dy: dy)
    }

    static func frame(desiredSize: CGSize, anchorFrame: CGRect, visibleFrame: CGRect) -> CGRect {
        let size = Self.constrainedSize(desiredSize, visibleFrame: visibleFrame)
        return CGRect(origin: Self.origin(panelSize: size, anchorFrame: anchorFrame, visibleFrame: visibleFrame), size: size)
    }

    static func origin(
        panelSize: CGSize,
        anchorFrame: CGRect,
        visibleFrame: CGRect
    ) -> CGPoint {
        let bounds = Self.availableFrame(visibleFrame)
        let maxX = max(bounds.minX, bounds.maxX - panelSize.width)
        let maxY = max(bounds.minY, bounds.maxY - panelSize.height)
        let preferredX = (anchorFrame.midX - panelSize.width / 2).rounded()
        let preferredY = (anchorFrame.minY - Self.spacingBelowMenuBar - panelSize.height).rounded()
        return CGPoint(x: min(max(preferredX, bounds.minX), maxX),
                       y: min(max(preferredY, bounds.minY), maxY))
    }
}
