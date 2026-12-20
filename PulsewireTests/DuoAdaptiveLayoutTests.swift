import SwiftUI
import Testing
@testable import Pulsewire

struct DuoAdaptiveLayoutTests {
    @Test func portraitPhoneIsNotAnExpandedSurface() {
        let layout = DuoLayout(size: CGSize(width: 393, height: 852))

        #expect(!layout.isExpandedSurface)
        #expect(layout.assistantColumnCount == 3)
    }

    @Test func broadSurfaceUsesExpandedLayout() {
        let layout = DuoLayout(size: CGSize(width: 1024, height: 1366))

        #expect(layout.isExpandedSurface)
        #expect(layout.assistantColumnCount == 4)
    }

    @Test func horizontalDivisionIdentifiesTabletop() {
        let layout = DuoLayout(
            size: CGSize(width: 900, height: 700),
            divisionFrames: [CGRect(x: 0, y: 344, width: 900, height: 12)],
            hingeState: .partiallyOpen
        )

        #expect(layout.isTabletop)
        #expect(layout.assistantColumnCount == 2)
    }

    @Test func metadataFreeFallbackRequiresABroadWindow() {
        let phoneLandscape = DuoLayout(size: CGSize(width: 852, height: 393))
        let broadLandscape = DuoLayout(size: CGSize(width: 1200, height: 500))

        #expect(!phoneLandscape.isTabletop)
        #expect(broadLandscape.isTabletop)
    }
}
