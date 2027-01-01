import UIKit

/// What a popup is made of: one sheet of frosted glass over the screen it stands in front of. That screen's
/// colours come through as soft light, never as shapes; the glass is thickest where the sheet's action stands.
/// Its rim is polished at the top, and the window's reflection slides across it when the phone tilts.
///
/// Under Reduce Transparency it is the plain page instead.
public final class LitSheetGlassView: UIView, LitLightListener {
    /// The corner of every glass sheet.
    public static let sheetRadius: CGFloat = 28

    /// The corners of the sheet it fills, for its rim.
    public var cornerRadius: CGFloat = LitSheetGlassView.sheetRadius { didSet { if oldValue != cornerRadius { setNeedsLayout() } } }

    /// Whether what is behind the sheet shows through it.
    public private(set) var isTransparent = false

    /// Lays the glass behind the content of a view that is a sheet by itself. Its detents go through `detents(_:)`.
    @discardableResult
    public static func lay(in view: UIView) -> LitSheetGlassView {
        view.backgroundColor = .clear
        let glass = LitSheetGlassView(frame: view.bounds)
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(glass, at: 0)
        return glass
    }

    /// The same detents with nothing of UIKit's under the glass.
    public static func detents(_ detents: [UISheetPresentationController.Detent]) -> [UISheetPresentationController.Detent] {
        detents.forEach(clearSystemBackground)
        return detents
    }

    /// UIKit lays a background of its own under a sheet, and under a full-height one it is opaque: the glass
    /// would have nothing but white to blur. Call it on each detent of a sheet this glass fills.
    static func clearSystemBackground(of detent: UISheetPresentationController.Detent) {
        #if compiler(>=6.2)
        if #available(iOS 26.1, *) {
            detent.backgroundEffect = UIVisualEffect()
        }
        #endif
    }

    private let frost = UIVisualEffectView(effect: nil)
    private let milk = CAGradientLayer()
    private let sheen = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let rimLine = CAShapeLayer()
    private var page: AuroraView?
    private var observer: NSObjectProtocol?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        clipsToBounds = true

        frost.isUserInteractionEnabled = false
        addSubview(frost)

        milk.colors = Self.milkStops.map { UIColor.white.withAlphaComponent($0.alpha).cgColor }
        milk.locations = Self.milkStops.map { NSNumber(value: Double($0.at)) }
        layer.addSublayer(milk)

        sheen.colors = [0, 0.34, 0.10, 0.22, 0].map { UIColor.white.withAlphaComponent($0).cgColor }
        sheen.locations = [0.10, 0.24, 0.30, 0.36, 0.50]
        layer.addSublayer(sheen)

        rim.colors = [1, 0.55, 0.12].map { UIColor.white.withAlphaComponent($0).cgColor }
        rim.locations = [0, 0.05, 0.4]
        rimLine.fillColor = nil
        rimLine.strokeColor = UIColor.black.cgColor
        rimLine.lineWidth = Self.rimWidth
        rim.mask = rimLine
        layer.addSublayer(rim)

        observer = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil, queue: .main) {
            [weak self] _ in self?.applyTransparency()
        }
        applyTransparency()
        LitLightRig.shared.add(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        observer.map(NotificationCenter.default.removeObserver)
    }

    /// The white in the glass, from the top of the sheet to its bottom. Below the middle it is thick enough
    /// that a red button on the screen behind is a warmth in the glass and not a pink band across it.
    private static let milkStops: [(at: CGFloat, alpha: CGFloat)] = [(0, 0.16), (0.24, 0.36), (0.42, 0.82), (1, 0.84)]
    private static let rimWidth: CGFloat = 1.5

    private func applyTransparency() {
        let transparent = !UIAccessibility.isReduceTransparencyEnabled
        isTransparent = transparent
        frost.effect = transparent ? UIBlurEffect(style: .systemThinMaterialLight) : nil
        [milk, sheen, rim].forEach { $0.isHidden = !transparent }
        if transparent {
            page?.removeFromSuperview()
            page = nil
        } else if page == nil {
            let opaque = AuroraView(style: .standard)
            opaque.frame = bounds
            opaque.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(opaque)
            page = opaque
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frost.frame = bounds
        milk.frame = bounds
        rim.frame = bounds
        // The rim runs along the top and down the sides; the sheet's bottom is past the edge of the screen.
        let line = bounds.insetBy(dx: Self.rimWidth / 2, dy: Self.rimWidth / 2)
        rimLine.frame = bounds
        rimLine.path = UIBezierPath(roundedRect: CGRect(x: line.minX, y: line.minY, width: line.width,
                                                        height: line.height + 2 * cornerRadius),
                                    cornerRadius: cornerRadius).cgPath
        CATransaction.commit()
        lightDidMove(x: LitLightRig.shared.x, y: LitLightRig.shared.y)
    }

    public var isLitOnScreen: Bool { LitStage.isShown(layer) }

    public func lightDidMove(x: CGFloat, y: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // One long reflection, lying from the upper right to the lower left.
        sheen.frame = bounds
        sheen.startPoint = CGPoint(x: x * 0.25, y: 0.02 + y * 0.10)
        sheen.endPoint = CGPoint(x: 1 + x * 0.25, y: 0.50 + y * 0.10)
        CATransaction.commit()
    }
}

public extension UIView {
    /// Whether this view stands on a popup, whose own glass is the page behind it.
    var isOnGlassSheet: Bool {
        sequence(first: self as UIResponder, next: { $0.next }).contains { ($0 as? BlurViewController)?.isCard == true }
    }
}
