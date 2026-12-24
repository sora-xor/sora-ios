//
//  SoramitsuButton.swift
//  SoraUIKit
//
//  Created by Ivan Shlyapkin on 14.09.2022.
//

import Foundation
import UIKit

public final class SoramitsuButton: UIControl, Molecule {

    public let sora: SoramitsuButtonConfiguration<SoramitsuButton>

    // MARK: - UI

    var type: SoramitsuButtonType = .filled(.primary)

    /// How firmly a button with a side inset keeps to the width of its title and glyphs, and to the
    /// height of its size: the way a view keeps to its own size. It holds wherever nothing else sets the
    /// button's width or height, and gives way to the screen that does, so a button pinned to both sides
    /// of its column fills it. These were required once: the button then insisted on being exactly as wide
    /// as its title, and a column that ran from one side of that button to the other came out as wide as
    /// the word on it (the swap and send screens' Review), or Auto Layout had to break a constraint on
    /// every layout to get out of it.
    public static let fittedSizePriority = UILayoutPriority(990)
    /// Just below the fitted width: a button given more width than it needs keeps its insets and lets its
    /// title's label fill the rest, so the title stands where its own alignment puts it (a "Show more"
    /// link is left-aligned in its row), as it did when UIKit settled the old conflict that way.
    static let titleHuggingPriority = UILayoutPriority(989)
    /// Below that: with too little room the title gets smaller before it leaves its button.
    static let titleCompressionPriority = UILayoutPriority(980)

    var horizontalConstaint: NSLayoutConstraint?
    var leftImageSizeConstaint: NSLayoutConstraint?
    var rightImageSizeConstaint: NSLayoutConstraint?

    let leftImageView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        return view
    }()

    let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.isHidden = true
        label.sora.alignment = .center
        label.sora.backgroundColor = .custom(uiColor: .clear)
        label.setContentCompressionResistancePriority(SoramitsuButton.titleCompressionPriority, for: .horizontal)
        label.setContentHuggingPriority(SoramitsuButton.titleHuggingPriority, for: .horizontal)
        // A long title in a narrow button (Japanese on a small phone) gets smaller, down to seven tenths,
        // before it is cut.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        return label
    }()

    public let rightImageView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        return view
    }()

    let stackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.alignment = .center
        stackView.distribution = .fill
        return stackView
    }()

    let pressingView: SoramitsuView = {
        let view = SoramitsuView()
        view.alpha = 0
        return view
    }()

    private var shapePath: UIBezierPath {
        return UIBezierPath(rect: self.bounds)
    }

    private var size: SoramitsuButtonSize = .large

    init(style: SoramitsuStyle, size: SoramitsuButtonSize, type: SoramitsuButtonType = .filled(.primary)) {
        sora = SoramitsuButtonConfiguration(style: style)
        self.size = size
        self.type = type
        super.init(frame: .zero)
        sora.owner = self
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The cut glass of a filled button, made when the button is one: pads, links and disabled buttons
    /// carry no glass and nothing of theirs follows the light.
    private var glass: LitCutGlass?
    private var plate: LitPlateLayer?

    override public func layoutSubviews() {
        super.layoutSubviews()
        applyMaterial()
        // Shrinking is for a title too wide for its button. UIKit also shrinks a title to the height of its
        // label, and a short button (a 24-point token chooser) gives its title less than a line: that title
        // keeps its size, as it always has.
        let hasItsLine = titleLabel.bounds.height + 0.5 >= titleLabel.intrinsicContentSize.height
        if titleLabel.adjustsFontSizeToFitWidth != hasItsLine { titleLabel.adjustsFontSizeToFitWidth = hasItsLine }
    }

    public override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            switch type {
            case .text: break
            case .filled:
                // Cut glass is set down on the surface: it moves a point and its light tightens under it.
                LitMotion.press(self, pressed: isHighlighted, scale: 1)
                setNeedsLayout()
            default: LitMotion.press(self, pressed: isHighlighted)
            }
        }
    }

    /// Filled buttons are cut glass of their own colour; surface-coloured ones are soft raised pads.
    private func applyMaterial() {
        let palette = sora.supportsPaletteMode ? sora.style.palette : LightPalette()
        // Solid controls use their configured fill and corner radius, including while disabled.
        if sora.material == .solid {
            glass?.layer.removeFromSuperlayer()
            glass = nil
            plate?.removeFromSuperlayer()
            plate = nil
            layer.shadowOpacity = 0
            pressingView.layer.cornerRadius = layer.cornerRadius
            return
        }
        if sora.material == .glass {
            layGlassPlate(of: palette.color(sora.explicitBackgroundColor ?? type.enabledBackgroundColor))
            return
        }
        var isFilled = false
        if case .filled = type { isFilled = true }
        var isPlate = false
        if case .bleached = type { isPlate = true }
        if case .bgSurface? = sora.explicitBackgroundColor { isPlate = true }
        var glassColor = palette.color(sora.explicitBackgroundColor ?? type.enabledBackgroundColor)
        if isFilled, !isPlate {
            let onLightPage = Self.luminance(of: palette.color(.bgPage)) > 0.5
            switch Self.material(of: glassColor) {
            // A clear filled button is a bare label with a glyph (a token chooser, a link): glass over
            // nothing renders as smoked glass, so it gets no material at all.
            case .bare: isFilled = false
            // A white or page-coloured one is a pad, not white glass.
            case .pad where onLightPage: isFilled = false; isPlate = true
            // Ink-dark glass on a white page is a black control; the screen's action is red glass.
            case .ink where onLightPage: glassColor = palette.color(.accentPrimary)
            default: break
            }
        }
        let requested = sora.style.radii.radius(sora.cornerRadius, size: bounds.size)
        // Cut glass is a slab with small corners, whatever was asked for; a pad keeps the shape it was given
        // (a PIN key is round).
        let radius = isFilled && !isPlate ? Lit.controlRadius : requested
        if isFilled, !isPlate {
            layer.cornerRadius = min(radius, bounds.height / 2)
            pressingView.layer.cornerRadius = layer.cornerRadius
        }
        if isFilled, !isPlate, isEnabled {
            let face = glass ?? LitCutGlass()
            glass = face
            if face.layer.superlayer == nil { layer.insertSublayer(face.layer, at: 0) }
            face.layout(in: self, radius: radius, color: glassColor, pressed: isHighlighted)
            // The glass is the face; the flat fill under it would show round its cut edge.
            backgroundColor = .clear
            layer.masksToBounds = false
        } else {
            glass?.layer.removeFromSuperlayer()
            glass = nil
            if !isPlate { layer.shadowOpacity = 0 }
        }
        if isPlate, isEnabled, bounds.height > 0 {
            let target = plate ?? LitPlateLayer()
            if plate == nil {
                plate = target
                layer.insertSublayer(target, at: 0)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            target.cornerRadiusValue = min(radius, bounds.height / 2)
            target.elevation = 8
            target.frame = bounds
            CATransaction.commit()
            layer.masksToBounds = false
            layer.shadowOpacity = 0
        } else {
            plate?.removeFromSuperlayer()
            plate = nil
        }
    }

    /// A plate of the same glass the cards on a sheet are made of: tinted with the button's colour, or clear
    /// when that is white. Disabled, it lies flat on the sheet and has no colour.
    private func layGlassPlate(of color: UIColor) {
        glass?.layer.removeFromSuperlayer()
        glass = nil
        let target = plate ?? LitPlateLayer()
        if plate == nil {
            plate = target
            layer.insertSublayer(target, at: 0)
        }
        let isTinted = isEnabled && Self.material(of: color) != .pad
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        target.material = .glass
        target.stain = isTinted ? color : nil
        target.elevation = isEnabled ? 9 : 2
        target.cornerRadiusValue = min(layer.cornerRadius, bounds.height / 2)
        target.isPressedIn = isHighlighted
        target.frame = bounds
        CATransaction.commit()
        backgroundColor = .clear
        layer.masksToBounds = false
        layer.shadowOpacity = 0
        pressingView.layer.cornerRadius = layer.cornerRadius
    }

    enum Material: Equatable { case bare, pad, ink, glass }

    /// What a filled button of this colour is made of.
    static func material(of color: UIColor) -> Material {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .glass }
        if a < 0.2 { return .bare }
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let chroma = max(r, g, b) - min(r, g, b)
        if chroma < 0.12, luminance > 0.82 { return .pad }
        if chroma < 0.12, luminance < 0.3 { return .ink }
        return .glass
    }

    static func luminance(of color: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 1 }
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    public override var isEnabled: Bool {
        didSet {
            updateView()
        }
    }

    func pressedAnimation() {
        UIView.animate(withDuration: 0.3,
                      delay: .zero,
                      options: [.allowUserInteraction, .curveEaseInOut],
                      animations: {
            self.pressingView.sora.alpha = 1
        }) { completed in
            UIView.animate(withDuration: 0.3,
                          delay: .zero,
                          options: [.allowUserInteraction, .curveEaseInOut],
                          animations: {
                self.pressingView.sora.alpha = 0
            })
        }
    }

    func updateView() {
        if case .outlined = type {
            layer.borderWidth = 1
        }

        let palette = sora.supportsPaletteMode ? sora.style.palette : LightPalette()

        let borderColor = palette.color((isEnabled ? type.tintColor : type.disabledBorderColor) ?? .fgPrimary).cgColor
        layer.borderColor = borderColor

        let soraBackgroundColor = isEnabled ? (sora.explicitBackgroundColor ?? type.enabledBackgroundColor)
            : type.disabledBackgroundColor
        // On a flat fill or a clear plate a disabled title is still read; the older materials fade it out.
        let solid = sora.material != .automatic
        let backgroundColor = isEnabled ? palette.color(soraBackgroundColor)
            : palette.color(soraBackgroundColor).withAlphaComponent(solid ? 0.09 : 0.04)
        sora.applyTypeBackground(.custom(uiColor: backgroundColor))

        let soraColor = isEnabled ? type.tintColor : type.disabledTintColor
        let textColor = isEnabled ? palette.color(soraColor) : palette.color(soraColor).withAlphaComponent(solid ? 0.65 : 0.12)
        let mainColor = isEnabled ? palette.color(soraColor) : palette.color(soraColor).withAlphaComponent(solid ? 0.65 : 0.12)

        leftImageView.tintColor = mainColor
        titleLabel.sora.textColor = .custom(uiColor: textColor)
        rightImageView.tintColor = mainColor

        titleLabel.sora.font = size.font

        pressingView.sora.backgroundColor = .custom(uiColor: palette.color(type.pressedSublayerColor).withAlphaComponent(0.12))
        setNeedsLayout()
    }
}

private extension SoramitsuButton {
    func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = min(Lit.controlRadius, size.height / 2)
        pressingView.layer.cornerRadius = layer.cornerRadius
        
        addSubview(pressingView)
        addSubview(stackView)

        stackView.addArrangedSubview(leftImageView)
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(rightImageView)
        
        let side = stackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16)
        side.priority = Self.fittedSizePriority
        horizontalConstaint = side

        leftImageSizeConstaint = leftImageView.heightAnchor.constraint(equalToConstant: 24)
        leftImageSizeConstaint?.isActive = true
        
        rightImageSizeConstaint = rightImageView.heightAnchor.constraint(equalToConstant: 24)
        rightImageSizeConstaint?.isActive = true

        NSLayoutConstraint.activate([
            pressingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pressingView.topAnchor.constraint(equalTo: topAnchor),
            pressingView.centerXAnchor.constraint(equalTo: centerXAnchor),
            pressingView.centerYAnchor.constraint(equalTo: centerYAnchor),

            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            
            rightImageView.widthAnchor.constraint(equalTo: rightImageView.heightAnchor),
            leftImageView.widthAnchor.constraint(equalTo: leftImageView.heightAnchor)
        ])
        // The content keeps four points from the top, unless the button has no height at all: a button hidden
        // in a stack is collapsed to zero, and a required inset then asked its content for a height of minus eight.
        let inset = stackView.topAnchor.constraint(equalTo: topAnchor, constant: 4)
        inset.priority = UILayoutPriority(999)
        inset.isActive = true
        // The size's own height, unless the screen gives the button another one (a PIN key, a token chooser).
        let height = heightAnchor.constraint(equalToConstant: size.height)
        height.priority = Self.fittedSizePriority
        height.isActive = true
    }
}

public extension SoramitsuButton {
    convenience init(size: SoramitsuButtonSize = .large, type: SoramitsuButtonType = .filled(.primary)) {
        let sora = SoramitsuUI.shared
        self.init(style: sora.style, size: size, type: type)
    }
}
