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
import Kingfisher
import SVGKit


final class RemoteSerializer: CacheSerializer {
    static let shared = RemoteSerializer()

    func data(with _: KFCrossPlatformImage, original: Data?) -> Data? {
        original
    }

    func image(with string: String) -> KFCrossPlatformImage? {

        guard var str = string.removingPercentEncoding else { return nil }
        // Only the part before the comma says how the rest is encoded: an SVG can hold a base64 picture of its own.
        let base64: Bool = str.prefix { $0 != "," }.contains("base64")
        if let index = str.firstIndex(of: ",") {
            str.removeSubrange(...index)
        }

        guard let data = base64 ? Data(base64Encoded: str) : Data(str.utf8) else { return nil }
        let targetSize = CGSize(width: 24, height: 24)
        let processor = SVGProcessor()
            |> DownsamplingImageProcessor(size: targetSize)
            |> RoundCornerImageProcessor(cornerRadius: targetSize.height / 2.0)
        let options: KingfisherOptionsInfo = [
            .processor(processor),
            .scaleFactor(UIScreen.main.scale),
            .cacheSerializer(RemoteSerializer.shared),
            .cacheOriginalImage,
            .diskCacheExpiration(.days(1))
        ]

        return image(with: data, options: KingfisherParsedOptionsInfo(options))
    }

    func image(with source: Data, options _: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        let data = TokenIconDecoder.onlyPicture(in: source) ?? source
        if let uiImage = UIImage(data: data) {
            return uiImage
        } else {
            let imsvg = SVGKImage(data: data)
            return imsvg?.uiImage ?? UIImage()
        }
    }
}

enum TokenIconDecoder {
    /// A token icon is small inline artwork; anything larger is not searched.
    private static let maximumBytes = 256 * 1024

    /// SVGKit cannot paint patterns: an SVG that is only a picture filling a shape (RMRK's logo) comes out as a
    /// black disc. In such a file the picture is the whole logo.
    static func onlyPicture(in data: Data) -> Data? {
        guard data.first == UInt8(ascii: "<"), data.count <= maximumBytes else { return nil }
        let svg = String(decoding: data, as: UTF8.self)
        guard svg.contains("<pattern"),
              svg.range(of: "<(path|circle|ellipse|polygon|polyline|line|text)[ />]", options: .regularExpression) == nil,
              let start = svg.range(of: "data:image/(png|jpeg);base64,", options: .regularExpression)?.upperBound,
              let end = svg[start...].firstIndex(where: { $0 == "'" || $0 == "\"" }) else { return nil }
        return Data(base64Encoded: String(svg[start..<end]), options: .ignoreUnknownCharacters)
    }
}

private final class SVGProcessor: ImageProcessor {
    let identifier: String = "jp.co.soramitsu.sora.kf.svg.processor"

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        switch item {
        case let .image(image):
            return image
        case let .data(data):
            return RemoteSerializer.shared.image(with: data, options: options)
        }
    }
}
