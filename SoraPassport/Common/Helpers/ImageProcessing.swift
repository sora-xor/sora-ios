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
import ImageIO
import UIKit
import Kingfisher
import SVGKit

enum TokenIconDecoder {
    // A token icon is inline artwork. Keep decoding and rendering bounded
    // even for custom assets outside the bundled list.
    static let maximumBytes = 256 * 1024
    static let maximumSide: CGFloat = 256

    static func data(from source: String) -> Data? {
        guard !source.isEmpty, source.utf8.count <= maximumBytes else { return nil }
        guard let value = source.removingPercentEncoding, !value.isEmpty else { return nil }
        guard let comma = value.firstIndex(of: ","), !value[..<comma].contains("<") else {
            return Data(value.utf8)
        }
        let header = value[..<comma]
        let payload = value[value.index(after: comma)...]
        guard !payload.isEmpty else { return nil }
        if header.split(separator: ";").last?.lowercased() == "base64" {
            return Data(base64Encoded: String(payload))
        }
        return Data(payload.utf8)
    }

    static func svg(from data: Data) -> SVGKImage? {
        // SVGKit initializes length units during the first parse. With assertions
        // enabled an unlisted device (including a simulator) can fail that parse.
        SVGKImage(data: data) ?? SVGKImage(data: data)
    }

    /// SVGKit cannot paint patterns: an SVG that is only a picture filling a shape (RMRK's logo) comes out as a
    /// black disc. In such a file the picture is the whole logo.
    static func onlyPicture(in data: Data) -> Data? {
        guard data.first == UInt8(ascii: "<") else { return nil }
        let svg = String(decoding: data, as: UTF8.self)
        guard svg.contains("<pattern"),
              svg.range(of: "<(path|circle|ellipse|polygon|polyline|line|text)[ />]", options: .regularExpression) == nil,
              let start = svg.range(of: "data:image/(png|jpeg);base64,", options: .regularExpression)?.upperBound,
              let end = svg[start...].firstIndex(where: { $0 == "'" || $0 == "\"" }) else { return nil }
        return Data(base64Encoded: String(svg[start..<end]), options: .ignoreUnknownCharacters)
    }

    static func image(from source: Data, diameter: CGFloat?) -> UIImage? {
        guard !source.isEmpty, source.count <= maximumBytes else { return nil }
        let data = onlyPicture(in: source) ?? source
        if let diameter, !(1...maximumSide).contains(diameter) { return nil }
        let image: UIImage
        if let bitmap = UIImage(data: data) {
            // Preserve the source orientation when reducing a large bitmap.
            let maxPixels = maximumSide * 3
            if max(bitmap.size.width, bitmap.size.height) * bitmap.scale > maxPixels {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(maxPixels)
                ]
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                else { return nil }
                image = UIImage(cgImage: thumbnail)
            } else {
                image = bitmap
            }
        } else {
            guard let svg = svg(from: data) else { return nil }
            if let diameter {
                svg.size = CGSize(width: diameter, height: diameter)
            } else {
                // SVGKit asserts on export without a viewport. Limit the
                // raster surface before SVGKit allocates it at screen scale.
                guard svg.hasSize() else { return nil }
                let size = svg.size
                guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
                let side = max(size.width, size.height)
                if side > maximumSide {
                    let ratio = maximumSide / side
                    svg.size = CGSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
                }
            }
            guard let rendered = svg.uiImage else { return nil }
            image = rendered
        }
        guard let diameter else { return image }
        let rect = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        return UIGraphicsImageRenderer(size: rect.size).image { _ in
            UIBezierPath(ovalIn: rect).addClip()
            image.draw(in: rect)
        }
    }
}

/// The original image and each round portfolio size are distinct renders.
/// Keep the complete source in the key so changed artwork cannot reuse a
/// different token's image, even if their hashes collide.
final class TokenIconCache {
    static let shared = TokenIconCache()

    private final class Key: NSObject {
        let source: String
        let diameter: CGFloat?

        init(_ source: String, _ diameter: CGFloat?) {
            self.source = source
            self.diameter = diameter
        }

        override var hash: Int { source.hashValue ^ diameter.hashValue }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return diameter == other.diameter && source.utf8.elementsEqual(other.source.utf8)
        }
    }

    private let images = NSCache<Key, UIImage>()
    private let decode: (Data, CGFloat?) -> UIImage?

    init(decode: @escaping (Data, CGFloat?) -> UIImage? = TokenIconDecoder.image) {
        self.decode = decode
        images.countLimit = 384
        images.totalCostLimit = 16 * 1024 * 1024
    }

    func cachedImage(for source: String) -> UIImage? {
        guard !source.isEmpty, source.utf8.count <= TokenIconDecoder.maximumBytes else { return nil }
        return images.object(forKey: Key(source, nil))
    }

    func image(for source: String, diameter: CGFloat? = nil) -> UIImage? {
        guard !source.isEmpty, source.utf8.count <= TokenIconDecoder.maximumBytes else { return nil }
        let key = Key(source, diameter)
        if let image = images.object(forKey: key) { return image }
        guard let data = TokenIconDecoder.data(from: source), let image = decode(data, diameter),
              image.size.width > 0, image.size.height > 0 else { return nil }
        if let pixels = image.cgImage {
            let cost = source.utf8.count + pixels.bytesPerRow * pixels.height
            images.setObject(image, forKey: key, cost: cost)
        }
        return image
    }
}

final class RemoteSerializer: CacheSerializer {
    static let shared = RemoteSerializer()

    func data(with _: KFCrossPlatformImage, original: Data?) -> Data? {
        original
    }

    func image(with string: String) -> KFCrossPlatformImage? {
        TokenIconCache.shared.image(for: string)
    }

    func image(with data: Data, options _: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        TokenIconDecoder.image(from: data, diameter: nil)
    }
}
