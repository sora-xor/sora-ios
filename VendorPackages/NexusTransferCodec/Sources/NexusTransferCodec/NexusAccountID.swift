// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The account ID of Taira since 2026-12-11: 50 bytes that commit to the account's
/// key and do not contain it. A transaction carries the key beside its payload.
/// Rules: `specs/account_id_commitment.md` in the Iroha repository.
public struct NexusAccountID: Hashable, Sendable {
    /// Checked in the order the network checks them.
    public enum Failure: Error, Equatable {
        case invalidLength, unexpectedExtensionFlag, unknownAddressClass, invalidHeaderVersion
        /// The layout before 2026-12-11, which held the whole key.
        case retiredLayout
        case invalidCurveByte
    }

    public enum Controller: Equatable, Sendable {
        /// One key of the curve with this identifier.
        case singleKey(curve: UInt8)
        case multisig
        /// Owned by the network's own rules. No key can sign for it.
        case protocolOwned
    }

    public static let size = 50
    private static let personalization = Data("iroha:acct:id:v1".utf8)

    public let bytes: Data

    /// The account of a single key.
    public init(publicKey: Data) throws {
        guard let algorithm = NexusKeyAlgorithm(publicKeySize: publicKey.count),
              algorithm.accepts(publicKey) else { throw NexusTransferCodec.Error.invalidKey }
        let header = Data([0x04])
        let size = publicKey.count
        let controller = size <= 255
            ? Data([0, algorithm.curveID, UInt8(size)])
            : Data([2, algorithm.curveID, UInt8(size >> 8), UInt8(size & 255)])
        bytes = header + [algorithm.curveID]
            + Blake2b.hash384(header + controller + publicKey, personal: Self.personalization)
    }

    public init(bytes: Data) throws {
        guard let header = bytes.first else { throw Failure.invalidLength }
        guard header & 1 == 0 else { throw Failure.unexpectedExtensionFlag }
        let accountClass = (header >> 3) & 0b11
        guard accountClass != 3 else { throw Failure.unknownAddressClass }
        guard header >> 5 == 0 else { throw Failure.invalidHeaderVersion }
        guard (header >> 1) & 0b11 == 2 else { throw Failure.retiredLayout }
        guard bytes.count == Self.size else { throw Failure.invalidLength }
        guard (bytes[bytes.startIndex + 1] != 0) == (accountClass == 0) else { throw Failure.invalidCurveByte }
        self.bytes = Data(bytes)
    }

    public var controller: Controller {
        switch bytes[0] {
        case 0x0C: return .multisig
        case 0x14: return .protocolOwned
        default: return .singleKey(curve: bytes[1])
        }
    }

    /// The algorithm when the account has a single key the wallet can also hold. The
    /// curve is in the ID, so a recipient's algorithm is known without its key.
    public var algorithm: NexusKeyAlgorithm? {
        guard case let .singleKey(curve) = controller else { return nil }
        return NexusKeyAlgorithm.allCases.first { $0.curveID == curve }
    }
}
