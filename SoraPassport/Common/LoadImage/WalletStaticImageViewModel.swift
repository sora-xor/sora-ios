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

public protocol WalletImageViewModelProtocol: AnyObject {
    var image: UIImage? { get }
    func loadImage(with completionBlock: @escaping (UIImage?, Error?) -> Void)
    func cancel()
}

final class WalletSvgImageViewModel: WalletImageViewModelProtocol {
    var image: UIImage?

    let svgString: String

    init(svgString: String) {
        self.svgString = svgString
    }

    convenience init(reviewing asset: AssetInfo?, id: String) {
        self.init(svgString: asset?.icon ?? "")
        image = WalletUX.fallbackIcon(for: id)
    }

    func loadImage(with completionBlock: @escaping (UIImage?, Error?) -> Void) {
        if svgString.isEmpty, let image {
            completionBlock(image, nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let icon = RemoteSerializer.shared.image(with: self.svgString)
            DispatchQueue.main.async {
                // An undecodable SVG can return an empty UIImage.
                if let fallback = self.image, icon?.size.width ?? 0 == 0 {
                    completionBlock(fallback, nil)
                } else {
                    completionBlock(icon, nil)
                }
            }
        }
    }

    func cancel() {

    }
}
