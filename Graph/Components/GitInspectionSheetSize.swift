import SwiftUI
import AppKit

extension View {
    /// SwiftUI sheets otherwise choose the split view's minimum width, squeezing multi-column code.
    func gitInspectionSheetSize() -> some View {
        let screen = NSScreen.main?.visibleFrame.size ?? Sizing.inspectionSize
        let idealWidth = min(Sizing.inspectionSize.width, max(Sizing.inspectionMin.width, screen.width - Spacing.huge * 2))
        let idealHeight = min(Sizing.inspectionSize.height, max(Sizing.inspectionMin.height, screen.height - Spacing.huge * 2))
        return frame(minWidth: Sizing.inspectionMin.width, idealWidth: idealWidth, maxWidth: .infinity,
                     minHeight: Sizing.inspectionMin.height, idealHeight: idealHeight, maxHeight: .infinity)
    }
}
