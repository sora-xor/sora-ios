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
import SoraFoundation

public extension Localizable {
    func applyLocalization() {

    }
}

/// Localization changes can be delivered on the queue that changed the language.
/// Keep the initial refresh synchronous when the view is already on the main thread.
protocol LocalizedWalletPresenter: Localizable {
    @MainActor func reload()
}

extension LocalizedWalletPresenter {
    func applyLocalization() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { reload() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }
    }
}
