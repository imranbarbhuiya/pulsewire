import SwiftUI

/// The parts of the available window that matter to Pulsewire's layout.
///
/// iPhone Duo can resize a window without changing its interface orientation. Keeping this
/// information separate from the device idiom lets the same layout work on iPad, iPhone
/// Mirroring and future resizable surfaces too.
struct DuoLayout: Equatable {
    var size: CGSize = .zero
    var divisionFrames: [CGRect] = []
    var occlusionFrames: [CGRect] = []
    var hingeState: DuoHingeState = .unavailable
    var hingeAngle: Double = 0

    var hasActiveDivision: Bool {
        divisionFrames.contains { $0.width > 0 || $0.height > 0 }
    }

    var isExpandedSurface: Bool {
        // A portrait iPhone is tall, but it is still a single compact surface. Require
        // both axes to have room before enabling the wide-surface layouts used by iPad
        // and an unfolded Duo display.
        min(size.width, size.height) >= 600
    }

    var isCompactHeight: Bool {
        size.height < 700
    }

    /// A tabletop pose has a horizontal division, with the two surfaces above and below it.
    /// The size fallback keeps the compact-height layout useful on resizable windows where the
    /// simulator does not provide hinge metadata.
    var isTabletop: Bool {
        if hingeState == .partiallyOpen {
            if let division = divisionFrames.first {
                return division.width > division.height
            }
            return size.width > size.height && isCompactHeight
        }

        // Metadata can be absent on older runtimes and in resizable preview windows. Keep
        // this conservative so an ordinary iPhone in landscape is not mistaken for a tabletop.
        return hingeState == .unavailable
            && divisionFrames.isEmpty
            && size.width >= 1000
            && size.width > size.height
            && isCompactHeight
    }

    var assistantColumnCount: Int {
        if hasActiveDivision { return 2 }
        if isExpandedSurface { return 4 }
        return 3
    }
}

enum DuoHingeState: Equatable {
    case unavailable
    case closed
    case partiallyOpen
    case fullyOpen
}

private struct DuoLayoutKey: EnvironmentKey {
    static let defaultValue = DuoLayout()
}

extension EnvironmentValues {
    var duoLayout: DuoLayout {
        get { self[DuoLayoutKey.self] }
        set { self[DuoLayoutKey.self] = newValue }
    }
}

/// Provides live reserved-region and hinge information to the app's SwiftUI hierarchy.
/// Framework containers still handle their own safe areas. Pulsewire uses this value for custom
/// grids and charts that need to avoid crossing a fold or becoming too dense in a tabletop pose.
struct DuoAdaptiveLayout<Content: View>: View {
    private let content: () -> Content
    @State private var hingeState: DuoHingeState = .unavailable
    @State private var hingeAngle = 0.0

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        GeometryReader { proxy in
            content()
                .environment(\.duoLayout, makeLayout(from: proxy))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .modifier(DuoHingeObserver(state: $hingeState, angle: $hingeAngle))
    }

    private func makeLayout(from proxy: GeometryProxy) -> DuoLayout {
        var divisions: [CGRect] = []
        var occlusions: [CGRect] = []

        if #available(iOS 27.1, *) {
            divisions = proxy.reservedRegions(kind: .division).filter(\.isActive).map(\.frame)
            occlusions = proxy.reservedRegions(kind: .occlusion).filter(\.isActive).map(\.frame)
        }

        return DuoLayout(
            size: proxy.size,
            divisionFrames: divisions,
            occlusionFrames: occlusions,
            hingeState: hingeState,
            hingeAngle: hingeAngle
        )
    }
}

private struct DuoHingeObserver: ViewModifier {
    @Binding var state: DuoHingeState
    @Binding var angle: Double

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onHingeChange { _, context in
                guard let hinge = context.hinge else {
                    state = .unavailable
                    angle = 0
                    return
                }

                if hinge.status == .closed {
                    state = .closed
                } else if hinge.status == .partiallyOpen {
                    state = .partiallyOpen
                } else if hinge.status == .fullyOpen {
                    state = .fullyOpen
                } else {
                    state = .unavailable
                }
                angle = hinge.angle.radians
            }
        } else {
            content
        }
    }
}
