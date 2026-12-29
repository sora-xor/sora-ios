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

enum TokenIconDecoder {
    static func data(from source: String) -> Data? {
        // Raw SVG can contain percentages like width="100%". URL decoding those
        // fails, and it can also change literal sequences such as "%20" in text.
        if source.first(where: { !$0.isWhitespace }) == "<" {
            return Data(source.utf8)
        }
        guard let value = source.removingPercentEncoding, !value.isEmpty else {
            // Some token lists prefix unescaped SVG with a data URL header.
            guard let comma = source.firstIndex(of: ",") else { return nil }
            let fields = source[..<comma].lowercased().split(separator: ";")
            let payload = source[source.index(after: comma)...]
            guard fields.first == "data:image/svg+xml", fields.last != "base64",
                  payload.first(where: { !$0.isWhitespace }) == "<" else { return nil }
            return Data(payload.utf8)
        }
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
}

final class RemoteSerializer: CacheSerializer {
    static let shared = RemoteSerializer()

    func data(with _: KFCrossPlatformImage, original: Data?) -> Data? {
        original
    }

    func image(with string: String) -> KFCrossPlatformImage? {
        guard let data = TokenIconDecoder.data(from: string) else { return nil }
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

    func image(with data: Data, options _: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        if let uiImage = UIImage(data: data) {
            return uiImage
        } else {
            return TokenIconDecoder.svg(from: data)?.uiImage
        }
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
