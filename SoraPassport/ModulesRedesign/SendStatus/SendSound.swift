// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import AudioToolbox
import Foundation
import SoraKeystore

struct SendSound {
    private let settings: SettingsManagerProtocol
    private let play: (URL) -> Void

    init(settings: SettingsManagerProtocol = SettingsManager.shared,
         play: @escaping (URL) -> Void = SendSound.playSystemSound) {
        self.settings = settings
        self.play = play
    }

    func playIfEnabled() {
        guard settings.isSendSoundEnabled,
              let url = Bundle.main.url(forResource: "SendSound", withExtension: "wav") else { return }
        play(url)
    }

    /// A UI sound follows silent mode and leaves the audio session of any playing music alone.
    private static func playSystemSound(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            var sound = SystemSoundID()
            guard AudioServicesCreateSystemSoundID(url as CFURL, &sound) == kAudioServicesNoError else { return }
            AudioServicesPlaySystemSoundWithCompletion(sound) { [sound] in
                AudioServicesDisposeSystemSoundID(sound)
            }
        }
    }
}
