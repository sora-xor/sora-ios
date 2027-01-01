// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NexusTransferCodec",
    platforms: [.iOS(.v16), .macOS(.v12)],
    products: [.library(name: "NexusTransferCodec", targets: ["NexusTransferCodec"])],
    dependencies: [
        // Same build already linked by shared-features-spm.
        .package(url: "https://github.com/Boilertalk/secp256k1.swift.git", exact: "0.1.7")
    ],
    targets: [
        // The library itself is VendorPackages/NexusSigning, which the apps build and link.
        .target(name: "CNexusSigning"),
        .target(name: "NexusTransferCodec", dependencies: [
            "CNexusSigning",
            .product(name: "secp256k1", package: "secp256k1.swift")
        ]),
        // The apps compile this file themselves. `swift test` needs `-Xlinker -L<folder of libnexus_signing.a>`.
        .target(name: "NexusSigningRegistration", dependencies: ["CNexusSigning"], publicHeadersPath: ".",
                linkerSettings: [.linkedLibrary("nexus_signing")]),
        .testTarget(name: "NexusTransferCodecTests", dependencies: ["NexusTransferCodec", "NexusSigningRegistration"],
                    resources: [.copy("transfer.json"), .copy("transfer-ml-dsa.json"), .copy("taira-transfers.json"),
                                .copy("account-ids.json"), .copy("faucet-prepared.json"), .copy("faucet-prepared-existing.json"), .copy("iroha-signatures.json"),
                                .copy("bridge-transfer.json"), .copy("uranai-orders.json")])
    ]
)
