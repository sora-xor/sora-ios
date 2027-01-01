// This file is part of the SORA network and Polkaswap app.

// Copyright (c) 2022, 2023, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import UIKit
import SoraUIKit
import SnapKit

class SplashViewController: UIViewController, SplashViewProtocol {
    
    var presenter: SplashPresenter!
    private var storageRetryView: UIView?
    private var isWaitingForStorage = false
    private enum AnimationPhase { case notStarted, intro, holding, outro, finished }
    private var animationPhase: AnimationPhase = .notStarted
    private var startup: (hasSelectedAccount: Bool, completion: () -> Void)?
    
    /// The launch scene: the mark comes down onto the page and rings of mother of pearl spread out from
    /// under it. They wait there, a pulse running through them, until the wallet is ready; then the mark
    /// flies to where the first screen shows it. A phone that can draw the traced scene gets it, with the
    /// shell's colours answering its tilt; one saving power gets the same scene in plain layers.
    private(set) var flight: (UIView & SacredFlight)?
    private let flightHost = UIView()
    /// How long the traced scene's shader may take to build before the plain scene goes instead.
    static var sceneWait: TimeInterval = 0.6
    /// Whether the traced scene is reaching the screen: the GPU has finished a frame without an error
    /// and did not fail the last one. A phone whose GPU builds the shader but then hands out no frame,
    /// or fails them, would show the bare page or a stuck picture, so it is asked when the rings should
    /// be lying spread and again before the mark flies off.
    static var tracedSceneIsDrawing: (SacredTenmonView) -> Bool = { $0.isReachingTheScreen }
    /// The launch page: the light page whatever theme is stored, the same as the launch screen before it.
    static let page = SoramitsuThemeType.light.palette.color(.bgPage)

    private var showsMotion: Bool {
        startup?.hasSelectedAccount != true && !FxPolicy.reduceEffects && !FxPolicy.current.reduceMotion
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    // The launch scene fills the screen; nothing of it belongs in a bar down the side.
    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior { .disabled }

    private func install(_ view: UIView & SacredFlight) {
        flight?.removeFromSuperview()
        // The flight measures its scene from its size, so the screen is laid out first.
        self.view.layoutIfNeeded()
        view.frame = flightHost.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        flightHost.addSubview(view)
        flight = view
    }

    private func plainScene() -> SacredRingsView {
        let rings = SacredRingsView()
        rings.page = Self.page
        return rings
    }

    /// Picks the scene and starts it. The traced scene is used when its shader is built in time.
    private func startFlight() {
        guard SacredTenmonView.canFly else {
            flyIntro(plainScene())
            return
        }
        let scene = SacredTenmonView()
        scene.page = Self.page
        #if F_RELEASE
        let wait = Self.sceneWait
        #else
        // `-SacredSceneWait 8` on a slow simulator, to film the traced scene there.
        let wait = max(Self.sceneWait, UserDefaults.standard.double(forKey: "SacredSceneWait"))
        #endif
        SacredTenmonPipeline.shared.whenReady(within: wait) { [weak self] ready in
            guard let self, self.animationPhase == .intro, self.flight == nil else { return }
            let chosen: UIView & SacredFlight = ready ? scene : self.plainScene()
            self.flyIntro(chosen)
        }
    }

    private func flyIntro(_ view: UIView & SacredFlight) {
        install(view)
        view.playIntro { [weak self] in
            self?.introCompleted()
        }
    }

    private var messageLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.text = R.string.localizable.launchScreenLoadingTitle(preferredLanguages: .currentLocale)
        label.sora.font = FontType.textS
        // Ink, for the light launch page whatever theme is stored.
        label.sora.textColor = .custom(uiColor: Lit.ink.withAlphaComponent(0.62))
        label.sora.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    private var loaderView: UIActivityIndicatorView = {
        let loaderView = UIActivityIndicatorView(style: .large)
        loaderView.translatesAutoresizingMaskIntoConstraints = false
        loaderView.color = Lit.ink.withAlphaComponent(0.62)
        return loaderView
    }()
    
    private var containerView: SoramitsuView = {
        let containerView = SoramitsuView()
        containerView.translatesAutoresizingMaskIntoConstraints = false
        containerView.sora.isHidden = true
        return containerView
    }()
    
    override func viewDidLoad() {
        super.viewDidLoad()
        // The launch screen's own page: the mark comes down onto it.
        view.backgroundColor = Self.page
        setupHierarchy()
        setupLayout()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard animationPhase == .notStarted, !isWaitingForStorage else { return }
        animationPhase = .intro
        if showsMotion {
            startFlight()
        } else {
            let still = plainScene()
            install(still)
            still.showArrival()
            introCompleted()
        }
    }

    private func introCompleted() {
        guard animationPhase == .intro else { return }
        animationPhase = .holding
        replaceTracedSceneIfItIsNotDrawing()
        if startup != nil {
            finishAnimationIfReady()
        } else {
            presenter?.showIsLoading(after: 5.0) { [weak self] in
                guard self?.animationPhase == .holding else { return }
                self?.showLoader()
            }
        }
    }
    
    /// A traced scene that is not reaching the screen gives way to the plain one, already spread and
    /// at rest: the same picture, in plain layers.
    private func replaceTracedSceneIfItIsNotDrawing() {
        guard let traced = flight as? SacredTenmonView, !Self.tracedSceneIsDrawing(traced) else { return }
        let plain = plainScene()
        install(plain)
        plain.rest()
    }

    private func setupHierarchy() {
        view.addSubview(flightHost)
        view.addSubview(containerView)
        
        containerView.addSubview(messageLabel)
        containerView.addSubview(loaderView)
    }
    
    private func setupLayout() {
        let containerViewBottomOffset: CGFloat = 76
        let spinnerViewTopOffset: CGFloat = 24
        
        flightHost.isUserInteractionEnabled = false
        flightHost.snp.makeConstraints { make in
            make.center.width.height.equalTo(view)
        }
        
        containerView.snp.makeConstraints { make in
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom).offset(-containerViewBottomOffset)
            make.leading.equalTo(messageLabel)
            make.centerX.equalTo(view)
        }
        
        messageLabel.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(containerView)
        }
        
        loaderView.snp.makeConstraints { make in
            make.top.equalTo(messageLabel.snp.bottom).offset(spinnerViewTopOffset)
            make.centerX.bottom.equalTo(containerView)
        }
    }
    
    private func showLoader() {
        guard !isWaitingForStorage else { return }
        containerView.sora.isHidden = false
        loaderView.startAnimating()
    }
    
    private func hideLoader() {
        containerView.sora.isHidden = true
        loaderView.stopAnimating()
    }
    
    func finishStartup(hasSelectedAccount: Bool, completion: @escaping () -> Void) {
        guard animationPhase != .finished, startup == nil, !isWaitingForStorage else { return }
        loadViewIfNeeded()
        storageRetryView?.removeFromSuperview()
        storageRetryView = nil
        hideLoader()
        // Only local setup can tell us the wallet was restored. Let the scene run until then.
        // If we're still waiting for the shader or the rings, end the intro here. A result
        // before first appearance is consumed by viewDidAppear instead.
        startup = (hasSelectedAccount, completion)
        if hasSelectedAccount && animationPhase == .intro {
            introCompleted()
        } else {
            finishAnimationIfReady()
        }
    }

    private func finishAnimationIfReady() {
        guard animationPhase == .holding, startup != nil, !isWaitingForStorage else { return }
        animationPhase = .outro
        // The GPU may have failed while the rings waited: the mark then flies off from the plain scene.
        replaceTracedSceneIfItIsNotDrawing()
        if showsMotion, let flight {
            flight.playOutro { [weak self] in
                self?.animationCompleted()
            }
        } else {
            // showArrival cancels any pending intro completion and keeps the PIN handover still.
            if flight == nil { install(plainScene()) }
            flight?.showArrival()
            animationCompleted()
        }
    }

    private func animationCompleted() {
        guard animationPhase == .outro else { return }
        animationPhase = .finished
        let completion = startup?.completion
        startup = nil
        let window = view.window
        completion?()
        handOver(in: window)
    }

    /// The next screen replaces this one at once. What the scene ended on stays over it for a moment and
    /// fades, so a PIN screen's own emblem, standing where the mark landed, simply takes its place.
    private func handOver(in window: UIWindow?) {
        guard let window, window.rootViewController !== self, let landed = flight,
              landed.superview === flightHost else { return }
        landed.removeFromSuperview()
        landed.autoresizingMask = []
        landed.translatesAutoresizingMaskIntoConstraints = true
        landed.frame = window.bounds
        window.addSubview(landed)
        // It fills the window while it fades, also when the window is resized under it.
        landed.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        UIView.animate(withDuration: SacredGeometry.beat(2), delay: 0, options: [.curveEaseOut]) {
            landed.alpha = 0
        } completion: { _ in
            landed.removeFromSuperview()
        }
    }

    func showStorageSpaceRetry(onRetry: @escaping () -> Void) {
        guard animationPhase != .finished else { return }
        loadViewIfNeeded()
        isWaitingForStorage = true
        startup = nil
        animationPhase = .holding
        hideLoader()
        flight?.rest()
        storageRetryView?.removeFromSuperview()

        // Safe Mode panel (spec §9.2 U4): calm, theme coloured, one action.
        let title = UILabel()
        WalletSafeMode.title(title, WalletUX.text("Free up some space"))

        let message = UILabel()
        WalletSafeMode.body(message)
        message.text = WalletUX.text("Free up some storage on this iPhone, then check again. Your accounts and keys have not been changed.")

        let retry = WalletSafeMode.button(.safe, title: WalletUX.text("Check again"))
        retry.accessibilityIdentifier = "wallet-upgrade-storage-retry"
        retry.addAction(UIAction { [weak self, weak retry] _ in
            retry?.isEnabled = false
            self?.isWaitingForStorage = false
            self?.showLoader()
            onRetry()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            WalletSafeMode.centered(WalletSafeMode.shieldEmblem()), title, message, retry
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(24, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let panel = GlassView()
        panel.fill = .solid
        panel.border = .safe
        panel.shape = .rounded(24)
        panel.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: panel.contentView.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -24),
        ])
        // The panel scrolls (spec §9.4): at large text sizes "Check again"
        // stays reachable instead of being cut off below the screen.
        storageRetryView = WalletSafeMode.installScrollingContent(
            panel, in: view, insets: NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        )
    }
}
