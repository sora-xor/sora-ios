import UIKit

/// The page a screen is presented on.
///
/// It is a card: UIKit's own sheet, pulled down from anywhere on it to close, its lists included once they
/// are at their top. A screen that must stay until it is done with (the PIN pad, wallet setup) asks for the
/// whole display instead, with `modalPresentationStyle = .overFullScreen` before it is presented.
open class BlurViewController: UIViewController {
    /// Whether the page can be pulled down to close.
    public var isClosable: Bool = true {
        didSet {
            panGestureRecognizer?.isEnabled = isClosable
            if isCard, presentingViewController != nil {
                sheetPresentationController?.prefersGrabberVisible = isClosable
            }
        }
    }
    
    public var backgroundColor: SoramitsuColor = .custom(uiColor: .clear)
    /// Called once the page was pulled down and is gone. A page closed by the app itself does not call it.
    public var completionHandler: (() -> Void)?
    /// For a card with little on it: how high it has to be at a width. Unset, a card is full height.
    public var fittedHeight: ((_ width: CGFloat) -> CGFloat)?
    
    var panGestureRecognizer: UIPanGestureRecognizer?
    var originalPosition: CGPoint?
    var currentPositionTouched: CGPoint?

    /// The screen a full-screen page hides. The page is opaque, so once it is up the screen under it
    /// is hidden: that screen is no longer composited behind the page, its lit surfaces stop following
    /// the light and its hero stops drawing. It is shown again before this screen leaves or is dragged.
    private weak var coveredView: UIView?
    /// The screen a card stands in front of. It still shows behind the card's top edge, so it is not hidden;
    /// its lit surfaces rest until the card starts to leave.
    private weak var restingView: UIView?
    /// True from the moment this screen starts to leave until it has appeared again: a drag's snap-back
    /// that ends after that must not hide the screen underneath a second time.
    private var isLeaving = false

    open override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupView()
    }

    open override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        layBackdrop()
        configureCard()
    }

    open override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isLeaving = false
        coverPresenter()
    }

    open override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isLeaving = true
        uncoverPresenter()
    }

    open override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // A screen is built as large as the display and a card is shorter than that: the screen takes the
        // card's size, or what stands at its bottom is below the edge.
        for child in children where child.viewIfLoaded?.superview === view && child.view.frame != view.bounds {
            child.view.frame = view.bounds
        }
    }

    deinit {
        // Never leave a screen hidden or resting behind a page that is gone.
        let covered = coveredView, resting = restingView
        guard covered != nil || resting != nil else { return }
        DispatchQueue.main.async {
            if let resting { LitStage.wake(resting.layer) }
            if let covered, covered.isHidden { covered.isHidden = false }
            LitStage.changed()
        }
    }

    private func coverPresenter() {
        guard !isLeaving, view.window != nil, let under = presentingViewController?.view,
              under.window === view.window else { return }
        if isCard {
            guard restingView == nil else { return }
            restingView = under
            LitStage.rest(under.layer)
        } else {
            guard coveredView == nil, modalPresentationStyle == .overFullScreen, !under.isHidden,
                  view.convert(view.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(under.convert(under.bounds, to: nil))
            else { return }
            under.isHidden = true
            coveredView = under
        }
        LitStage.changed()
    }

    private func uncoverPresenter() {
        guard coveredView != nil || restingView != nil else { return }
        coveredView?.isHidden = false
        coveredView = nil
        if let resting = restingView { LitStage.wake(resting.layer) }
        restingView = nil
        LitStage.changed()
    }
    
    public init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        modalPresentationCapturesStatusBarAppearance = true
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func setupView() {
        view.backgroundColor = SoramitsuUI.shared.theme.palette.color(backgroundColor)

        panGestureRecognizer = UIPanGestureRecognizer(target: self, action: #selector(panGestureAction(_:)))
        panGestureRecognizer?.delegate = self
        panGestureRecognizer?.isEnabled = isClosable
        view.addGestureRecognizer(panGestureRecognizer!)
    }

    // MARK: Backdrop

    /// What the screens here stand on: a card is a sheet of frosted glass, a full-screen page is opaque.
    private(set) var backdrop: UIView?

    /// Laid when the page is about to show, since how it is presented may be set any time before that.
    private func layBackdrop() {
        guard backdrop == nil || (backdrop is LitSheetGlassView) != isCard else { return }
        backdrop?.removeFromSuperview()
        let laid: UIView = isCard ? LitSheetGlassView() : AuroraView(style: .standard)
        laid.frame = view.bounds
        laid.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(laid, at: 0)
        backdrop = laid
    }

    // MARK: Card

    /// The room a card's grabber takes above a screen with no navigation bar.
    public static let grabberRoom: CGFloat = 20

    /// Whether this page stands as a card. UIKit moves it; this page's own drag is for full-screen pages.
    public var isCard: Bool { modalPresentationStyle == .pageSheet || modalPresentationStyle == .formSheet }

    /// Read here and not earlier: UIKit holds on to a presentation controller asked for before presenting,
    /// and through it to a page that is then never presented.
    private func configureCard() {
        guard isCard, presentingViewController != nil else { return }
        presentationController?.delegate = self
        guard let card = sheetPresentationController else { return }
        card.prefersGrabberVisible = isClosable
        card.preferredCornerRadius = LitSheetGlassView.sheetRadius
        // A navigation bar leaves room for the grabber by itself; a screen without one starts under it.
        additionalSafeAreaInsets.top = children.contains { $0 is UINavigationController } ? 0 : Self.grabberRoom
        let detent: UISheetPresentationController.Detent = fittedHeight == nil ? .large() : .custom { [weak self] context in
            guard let self, let fittedHeight = self.fittedHeight else { return context.maximumDetentValue }
            return min(context.maximumDetentValue, fittedHeight(self.view.bounds.width))
        }
        LitSheetGlassView.clearSystemBackground(of: detent)
        card.detents = [detent]
    }

    /// The clock stands above a card on the window's own page (or on the dimmed screen behind), which is as
    /// light as the theme. UIKit would write it in white, for the black it expects there.
    open override var preferredStatusBarStyle: UIStatusBarStyle {
        let page = SoramitsuUI.shared.theme.palette.color(.bgPage).resolvedColor(with: traitCollection)
        return SoramitsuButton.luminance(of: page) > 0.5 ? .darkContent : .lightContent
    }

    /// The screens here keep their classic bars (`SoramitsuBaseViewController`). UIKit asks the page itself, and
    /// left to it moves the clock and the Close button to a bar down the side, over the screen's rows.
    @available(iOS 27.1, *)
    open override var preferredVerticalBarBehavior: UIVerticalBarBehavior { .disabled }

    /// A screen inside the card asked to stay (`isModalInPresentation`) while it is at work. UIKit asks only
    /// the card itself, so the card asks the screens on it.
    private var isHeldOpen: Bool {
        func holds(_ controller: UIViewController) -> Bool {
            controller.isModalInPresentation || controller.children.contains(where: holds)
        }
        return holds(self)
    }

    private var canBePulledDown: Bool { isClosable && !isHeldOpen }

    /// VoiceOver's two-finger scrub closes a card as pulling it down does.
    open override func accessibilityPerformEscape() -> Bool {
        guard isCard, presentingViewController != nil, presentedViewController == nil, canBePulledDown else {
            return super.accessibilityPerformEscape()
        }
        dismiss(animated: true, completion: completionHandler)
        return true
    }

    // MARK: Full-screen pages

    @objc func panGestureAction(_ panGesture: UIPanGestureRecognizer) {
        let translation = panGesture.translation(in: view)

        if panGesture.state == .began {
            // The screen underneath shows as this one is dragged down.
            uncoverPresenter()
            originalPosition = view.center
            currentPositionTouched = panGesture.location(in: view)
        } else if panGesture.state == .changed {
            view.frame.origin = CGPoint(
                x: 0,
                y: translation.y > 0 ? translation.y : 0
            )
        } else if panGesture.state == .ended {
            if closesPage(pulledBy: translation.y, at: panGesture.velocity(in: view).y) {
                UIView.animate(withDuration: 0.2
                               , animations: {
                    self.view.frame.origin = CGPoint(
                        x: 0,
                        y: self.view.frame.size.height
                    )
                }, completion: { [weak self] (isCompleted) in
                    if isCompleted {
                        self?.dismiss(animated: false, completion: self?.completionHandler)
                    }
                })
            } else {
                UIView.animate(withDuration: 0.2, animations: {
                    self.view.center = self.originalPosition!
                }, completion: { [weak self] finished in
                    // Back in place and still the screen on top: what is under it is covered again.
                    if finished { self?.coverPresenter() }
                })
            }
        } else if panGesture.state == .cancelled || panGesture.state == .failed {
            // An interrupted drag (a call, an alert) leaves the screen where the finger was: put it back.
            if let originalPosition { view.center = originalPosition }
            coverPresenter()
        }
    }

    /// As a card decides it: by a flick, or by where the page would come to rest.
    func closesPage(pulledBy distance: CGFloat, at velocity: CGFloat) -> Bool {
        velocity >= 1500 || distance + velocity * 0.15 > view.bounds.height * 0.4
    }
}

extension BlurViewController: UIAdaptivePresentationControllerDelegate {
    public func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        canBePulledDown
    }

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        completionHandler?()
    }
}

extension BlurViewController: UIGestureRecognizerDelegate {
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === panGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return !isCard && velocity.y > abs(velocity.x)
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !isCard else { return false }
        // Table and form scrolling belongs to the scroll view. A blanket
        // dismissal pan otherwise wins and strands long modal content.
        var touchedView = touch.view
        while let candidate = touchedView, candidate !== view {
            if candidate is UIScrollView { return false }
            touchedView = candidate.superview
        }
        return true
    }
}
