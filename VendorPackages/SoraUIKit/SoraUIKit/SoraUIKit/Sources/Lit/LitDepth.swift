import UIKit

/// Cards that stand in space: they lean with the phone, and lie back a little as the page brings them in from below.
public enum LitDepth {
    /// How far away the eye is, in points.
    static let eye: CGFloat = 900
    /// How far a card has to come in from the bottom edge to stand upright, and how far it lies back before.
    static let entrance: CGFloat = 170
    static let lyingBack: CGFloat = 15 * .pi / 180

    private static let leaning = NSHashTable<UIView>.weakObjects()

    /// Turns the card a little with the phone, as a pane on a pivot. The system does the moving and leaves it out under
    /// Reduce Motion. Only for a view that has nothing lying over it but its own subviews.
    public static func lean(_ view: UIView, degrees: CGFloat = 2.6) {
        guard !leaning.contains(view) else { return }
        leaning.add(view)
        view.addMotionEffect(LitLeanEffect(degrees: degrees))
    }

    /// The turn of a pane at a deflection of -1...1 on both axes.
    static func leaning(x: CGFloat, y: CGFloat, degrees: CGFloat) -> CATransform3D {
        let most = degrees * .pi / 180
        var turn = CATransform3DIdentity
        turn.m34 = -1 / eye
        turn = CATransform3DRotate(turn, x * most, 0, 1, 0)
        return CATransform3DRotate(turn, -y * most, 1, 0, 0)
    }

    /// How a card stands whose top edge is `depth` above the bottom of the page: upright once it is well in, lying back
    /// about its top edge before.
    static func entering(depth: CGFloat, height: CGFloat) -> CATransform3D {
        let part = 1 - min(max(depth / entrance, 0), 1)
        guard part > 0 else { return CATransform3DIdentity }
        var turn = CATransform3DIdentity
        turn.m34 = -1 / eye
        turn = CATransform3DTranslate(turn, 0, -height / 2, 0)
        turn = CATransform3DRotate(turn, lyingBack * part * part, 1, 0, 0)
        return CATransform3DTranslate(turn, 0, height / 2, 0)
    }

    /// Call it when the page scrolls or lays itself out. What the cards hold turns, not their frames, so nothing about
    /// layout or touches changes.
    public static func place(_ cards: [UIView], in page: UIScrollView) {
        let bottom = page.bounds.maxY
        let turns = LitMotion.allowed && page.window != nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for card in cards {
            let top = card.convert(CGPoint.zero, to: page).y
            let turn = turns ? entering(depth: bottom - top, height: card.bounds.height) : CATransform3DIdentity
            if !CATransform3DEqualToTransform(card.layer.sublayerTransform, turn) { card.layer.sublayerTransform = turn }
        }
        CATransaction.commit()
    }
}

private final class LitLeanEffect: UIMotionEffect {
    private let degrees: CGFloat

    init(degrees: CGFloat) {
        self.degrees = degrees
        super.init()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func copy(with zone: NSZone? = nil) -> Any { LitLeanEffect(degrees: degrees) }

    override func keyPathsAndRelativeValues(forViewerOffset viewerOffset: UIOffset) -> [String: Any]? {
        ["layer.transform": NSValue(caTransform3D: LitDepth.leaning(x: viewerOffset.horizontal, y: viewerOffset.vertical, degrees: degrees))]
    }
}
