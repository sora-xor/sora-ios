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
        .target(name: "NexusTransferCodec", dependencies: [
            .product(name: "secp256k1", package: "secp256k1.swift")
        ]),
        .testTarget(name: "NexusTransferCodecTests", dependencies: ["NexusTransferCodec"],
                    resources: [.copy("transfer.json"), .copy("transfer-ml-dsa.json"), .copy("taira-transfers.json"),
                                .copy("account-ids.json"), .copy("faucet-prepared.json"), .copy("faucet-prepared-existing.json")])
    ]
)
