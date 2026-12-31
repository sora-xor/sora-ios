# Sora-iOS
iOS client application to interact with SORA v2 substrate network.
Supported features:
- XOR, VAL, and PSWAP tokens on SORA v2 network are supported in this first release
- Asset management: show, hide and change the order of assets in the app
- Send XOR, VAL, PSWAP to other accounts in the SORA Network

## SORA Nexus

Taira is the live testnet at `https://taira.sora.org` (Torii MCP at `/v1/mcp`).
The wallet uses stateless MCP `2026-07-28`, discovers tool schemas, reads XOR balances,
and loads finalized activity with opaque cursors. Pending-send reconciliation filters by the
exact transaction hash rather than loading an account's entire history.

SORA Nexus production is not deployed. Users can create or import a wallet and derive
production addresses offline. Production balances, explorer links, and sends are unavailable.

Open a Nexus network's XOR page and choose **Signing key** to compare the options.
Each wallet has one active address per network. A switch leaves balances and history at
the old address. To recover that address, restore the same phrase and select the same
network and algorithm. Existing wallets and fresh phrase imports default to Ed25519.
Only the public account and its derivation version are saved for the selection.

| Algorithm | Hardened suffix | Key / signature bytes | Availability |
| --- | --- | --- | --- |
| Ed25519 | None | 32 / 64 | Default on both networks. Required for Iroha Connect |
| secp256k1 | `/1'` | 33 / 64 | Available on both networks. Compressed key and compact low-S ECDSA |
| ML-DSA-65 | `/4'` | 1,952 / 3,309 | iOS 26+. Available on Taira. Offline production address |
| ML-DSA-87 | `/11'` | 2,592 / 4,627 | iOS 26+. Available on Taira. Offline production address |

The wallet uses the original BIP-39 and SLIP-0010 Ed25519 derivation with base path
`m/44'/617'/0'/0'` for production and `m/44'/617'/1'/0'` for Taira. Append the suffix
before deriving the child. Ed25519 and secp256k1 use the 32 child bytes directly.
For ML-DSA, both apps use Iroha's HKDF-SHA512 expansion to a 32-byte FIPS 204 seed,
with salt `iroha:ml-dsa:keygen:v1` and info `iroha:ml-dsa:fips204:keypair` (65)
or `iroha:ml-dsa-87:fips204:keypair` (87). Cross-platform address vectors are in
[NexusSigningKeyTests](SoraPassportTests/Common/Modernization/NexusSigningKeyTests.swift).

Taira enabled ML-DSA-65 at [block 21,758](https://taira.sora.org/v1/pipeline/transactions/status?hash=e6899d51d7d2865adfb11974c597bd2d20e3ec856f6c909645a9556baad2f6b3)
and ML-DSA-87 at [block 21,765](https://taira.sora.org/v1/pipeline/transactions/status?hash=72c6e76837de6372997cfe218bb3de2bc3d893a2469223b8c83655d8e73e7fc3).
Before selecting an ML-DSA key on Taira, the wallet checks the serving node's
capabilities and the chain's signing policy. Both must admit the specific variant.
The wallet checks again at confirmation, when requesting funds and before sending.
If support changes, the saved address remains identifiable and you can switch back
to Ed25519. Use text sharing for long ML-DSA addresses. Wait for confirmed network
support before funding a production address.

To check the public deployment without sending a transaction, set
`TEST_RUNNER_SORA_LIVE_TAIRA_READS=1` in the xcodebuild environment. Run
`NexusSigningKeyTests/testLiveTairaSigningPolicy` to verify all four wallet
algorithms and `NexusSigningKeyTests/testLiveTairaMLDSAAccountReads` to read
XOR balances and activity for both long test addresses on iOS 26 or later.

The policy check reads `iroha.node.capabilities` and `iroha.parameters.get`. ML-DSA-65 maps to
`ml-dsa` and curve 2. ML-DSA-87 maps to `ml-dsa-87` and curve 16.
The explicit `crypto_admission_policy_v1` governs once installed. The original
`crypto_manifest_meta` may remain in the ledger. The wallet consults that
manifest only when V1 is absent and always checks the serving node as well.
A change of genesis requires a separate review of the pinned network identity.

Taira transfers use locally encoded current-protocol Norito transactions and the
active signing key. The exact fee quote comes from authenticated Torii
`/v1/fees/quote`. The same quoted payload and fee limits are signed. Keys remain
in the wallet. The signing domain is the pinned genesis-derived NetworkId.

Taira confirmations trust the canonical HTTPS node. A fresh challenge and the pinned
genesis bind applied-height checks, and the transaction hash, transfer history, and balance
are reconciled without automatic resubmission. This testnet policy does not claim independent
consensus-proof verification and does not enable production sending. Taira remains independent
of production rollout qualification; Nexus visibility and the user's Taira setting still apply.

`VendorPackages/NexusTransferCodec` contains the small current-protocol codec and transport,
with upstream golden vectors and focused tests (`swift test --package-path VendorPackages/NexusTransferCodec`).
On Taira an account is a 50-byte commitment to its public key, and its address has 69 characters for
every algorithm (`testR…` for ML-DSA-87, `testQ…` for the other three). The key travels in the
transaction's authority witness. Addresses from before 2026-12-11 (`testu…`) held the key itself; the
network refuses them, so the app shows and pays the current address of the same key instead. Minamoto
still uses the older layout. `UPSTREAM.json` names the Iroha revision whose vectors the tests compare.
A [controlled 2026-10-13 transfer](Fixtures/Modernization/taira-https-transfer-canary-v1.json)
of 0.001 XOR with a 0.01 XOR fee reached Applied at block 74:
`4a48384ad05a8e1669baf4cd0ed83773f006f178e486ad421bcf2abcadd658a1`.
The exact outgoing history and 24999.989 XOR remaining from 25000 faucet XOR were verified.

Live UI testing on 2026-10-13 also completed one 0.001 XOR send in each app,
using fresh simulator/emulator wallets and public faucet funds. iOS reached Applied at
block 78 and Android at block 76, each with a 0.01 XOR fee. Both apps showed the
completed transfer and 24999.989 XOR after relaunch, with no duplicate submission.
Public transaction evidence is in [the UI test results](Fixtures/Modernization/taira-ui-e2e-20261013.json).

Authenticated iOS users can choose a Nexus network while SORA2 services are unavailable.
Recovery-required and account-not-ready states still require wallet verification first.
The UI follow-up passed 15 iOS 27 startup/recovery tests and 36 Android PIN tests.

The app adopts a single UIWindowScene lifecycle, including cold-start links, foreground
recovery, and scene-bound overlay windows, for iOS 27 launch compatibility.
Validation on 2026-10-13 passed the integrated Debug build, 54 focused iOS 27 app/lifecycle
tests, and nine portable codec tests. A normal launch with Xcode-equivalent simulator
entitlements reached account creation/import on a clean iOS 27 simulator.

## Local build and test

Jenkins and GitHub Actions are retired. Run validation on the local build machine
with an installed Xcode 26 or 27 and a matching iOS simulator. Use the same Xcode
version for validation and release archives, and retain the local results.

The build gate, `verify-modernization-dependencies.sh`, is the first build phase of both
app targets and takes seconds: source lints, the migration test inventory, the reviewed
dependency pins and a scan for prebuilt binaries. `scripts/archive-app-store.sh` runs it in
lint mode for every App Store archive; any other Release build stops at its end.

```sh
xcodebuild -version
/bin/sh SoraPassport/Scripts/verify-modernization-dependencies.sh --lint-ios-migration-release-source-gate
xcodebuild test -project SoraPassport.xcodeproj -scheme SoraPassport \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=latest' \
  -only-testing:SoraPassportTests -onlyUsePackageVersionsFromResolvedFile \
  -parallel-testing-enabled NO

```

The complete production line-coverage gate runs the app unit, integration, and UI
test targets, plus the app-owned NexusTransferCodec package. Use a disposable
simulator and an output directory that does not already exist:

```sh
/bin/sh SoraPassport/Scripts/run-ios-code-coverage.sh \
  SIMULATOR_UDID /absolute/path/DerivedData /absolute/path/SourcePackages \
  /absolute/path/new-coverage-result
```

The gate requires at least **90.01% of executable production source lines**. It
includes unexecuted app UI and debug code and the first-party codec; it excludes
test targets, third-party dependencies, and generated `R.swift` output. Each
executable source line counts once, including lines that appear in overlapping
Swift closure/function ranges. `production-summary.json` contains the numerator,
denominator, percentage, and every file's counts. The original `.xcresult`, logs,
source hashes, raw line data, and codec report remain beside it for review.

A test failure or missing/incompatible coverage fails the command. A passing test
suite below 90.01% also returns a failing exit status. Keep production sources frozen
during measurement; the runner compares their hashes after the app and codec runs.
Use the `test` action for complete Xcode metadata; `test-without-building` can omit it.

The integration target includes three read-only live-node tests: both
`AssetsInfoProviderTests` cases and `JSONRPCTests.testNeedsMigration`. They use
`wss://mof2.sora.org` and require a reachable node with the expected RPC methods;
they do not require funds or submit transactions, and failures fail the run. The
scheme retains its six existing `JSONRPCPoolXYKTests` exclusions because those
fixtures depend on a historical funded account and storage layout.

Existing live-network, visual-fixture, simulator-upgrade, and physical-device
evidence tests retain their explicit admission requirements. Without opt-in
environment settings, the UI target runs its ordinary launch test and records
four setup-dependent skips. The two visual tests require separately prepared
empty or sample-wallet simulators; the historical upgrade test requires its
public-fixture prepare/launch/verify harness. Physical migration evidence requires
the protected controller and a production-IPA-derived installation and cannot be
qualified by this simulator coverage run.

Choose an available simulator name if yours differs. Debug simulator signing uses
Xcode's local ad-hoc identity so tests can access Keychain.

The Debug suite covers the optional sample and migration-evidence helpers, which
ordinary Release hosts exclude. Eleven durable-write fault-injection cases explicitly
skip ordinary Release hosts because their checkpoint observer is absent; the other
wallet storage and screen tests remain enabled in Release.

For the complete Release suite, use the existing local wrapper with fresh output
paths outside the checkout:

```sh
release_test_root="$(mktemp -d /private/tmp/sora-local-release-tests.XXXXXX)"
chmod 700 "${release_test_root}"
/bin/sh SoraPassport/Scripts/run-ios-release-tests.sh --test \
  --destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=latest,arch=arm64' \
  --derived-data-path "${release_test_root}/DerivedData" \
  --result-bundle-path "${release_test_root}/Release.xcresult"
```

These commands do not upload or publish a release. See [the release checklist](docs/release-3.9.0/RELEASE-CHECKLIST.md)
for archive, signing, and physical-device checks.

The local source dependency audit is available before release review:

```sh
python3 SoraPassport/Scripts/test-swiftpm-advisories.py
python3 SoraPassport/Scripts/audit-swiftpm-advisories.py --output /absolute/path/swiftpm-advisories.json
```

It checks the app, R.swift and standalone NexusTransferCodec lockfiles. The
build gate also verifies that the codec's pins match the app's resolution.
Prebuilt binaries are kept out of the
tree by the build gate's repository scan (`SoraPassport/Scripts/scan-repository-binaries.py`).
An incomplete scan fails.

## License

Polka Biome and Soramitsu-owned source is available under the
[Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for retained copyright,
third-party licensing and historical provenance exceptions.
