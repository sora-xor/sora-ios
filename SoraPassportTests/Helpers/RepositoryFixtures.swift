// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest

/// The test runner may be on a device without a mount of the build machine's checkout.
final class RepositoryFixtures {
    static let root = Bundle(for: RepositoryFixtures.self).bundleURL
        .appendingPathComponent("RepositoryFixtures", isDirectory: true)

    static func runtimeTypes(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }
}
