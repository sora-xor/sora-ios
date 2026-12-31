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

    /// Cancels this caller's request when a cell stops displaying the item.
    func requestImage(_ completion: @escaping (UIImage?, Error?) -> Void) -> () -> Void
}

public extension WalletImageViewModelProtocol {
    func requestImage(_ completion: @escaping (UIImage?, Error?) -> Void) -> () -> Void {
        loadImage(with: completion)
        return { [weak self] in self?.cancel() }
    }
}

final class WalletSvgImageViewModel: WalletImageViewModelProtocol {
    private static let workQueue = DispatchQueue(label: "sora.token-icons", qos: .userInitiated)
    private let queue: DispatchQueue
    private let cache: TokenIconCache
    private let fallback: UIImage?
    let svgString: String

    private typealias Completion = (UIImage?, Error?) -> Void
    private final class Load {
        var callbacks: [UUID: Completion] = [:]
    }

    private let lock = NSLock()
    private var loading: Load?

    var image: UIImage? { cache.cachedImage(for: svgString) ?? fallback }

    init(svgString: String, fallback: UIImage? = nil, cache: TokenIconCache = .shared,
         queue: DispatchQueue = WalletSvgImageViewModel.workQueue) {
        self.svgString = svgString
        self.fallback = fallback
        self.cache = cache
        self.queue = queue
    }

    convenience init(reviewing asset: AssetInfo?, id: String) {
        self.init(svgString: asset?.icon ?? "", fallback: WalletUX.fallbackIcon(for: id))
    }

    func loadImage(with completionBlock: @escaping (UIImage?, Error?) -> Void) {
        _ = requestImage(completionBlock)
    }

    func requestImage(_ completion: @escaping (UIImage?, Error?) -> Void) -> () -> Void {
        if Thread.isMainThread {
            let cached = cache.cachedImage(for: svgString)
            if svgString.isEmpty || cached != nil {
                completion(cached ?? fallback, nil)
                return {}
            }
        }

        let id = UUID()
        let start: Load? = lock.withLock {
            if let loading {
                loading.callbacks[id] = completion
                return nil
            }
            let load = Load()
            load.callbacks[id] = completion
            loading = load
            return load
        }
        if let start {
            queue.async { [self, weak start] in
                guard start != nil else { return }
                let icon = cache.image(for: svgString) ?? fallback
                DispatchQueue.main.async { [self, weak start] in
                    guard let start else { return }
                    let callbacks: [Completion] = lock.withLock {
                        guard loading === start else { return [] }
                        loading = nil
                        return Array(start.callbacks.values)
                    }
                    for callback in callbacks { callback(icon, nil) }
                }
            }
        }

        // A second cell can still be displaying this very same model.
        return { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.loading?.callbacks[id] = nil
                if self.loading?.callbacks.isEmpty == true { self.loading = nil }
            }
        }
    }

    func cancel() {
        lock.withLock { loading = nil }
    }
}

/// Lifetime matches a single cell binding. A late callback from a replaced
/// binding cannot paint the previous token over the current review.
@MainActor
final class WalletImageBinding {
    private var cancel: (() -> Void)?

    init(_ model: WalletImageViewModelProtocol?, to view: UIImageView, placeholder: UIImage? = nil) {
        view.image = model?.image ?? placeholder
        cancel = model?.requestImage { [weak self, weak view] image, _ in
            guard self != nil else { return }
            view?.image = image ?? placeholder
        }
    }

    deinit { cancel?() }
}
