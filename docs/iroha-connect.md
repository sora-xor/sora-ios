# Uranai trades in SORA Wallet for iOS

The Uranai flow uses the reset Taira network at
`https://taira.sora.org`. It needs iOS 26 or newer for
CryptoKit ML-KEM-768, an Ed25519 controller and a registered off-chain key.
The wire format follows Iroha revision
`62e814e6766f34e40692cf2e38c753e23c4ff565`.

## Connect and register

The wallet checks the 1,184-byte app public key, network, session identifier
and Open frame. A version 1 link must carry the key as `app_pk`. A version 2
link, which websites show as a QR code because it is much shorter, must not.
For both versions the wallet uses only the key in the Open frame, and only if
the frame names the link's network and `sid` is BLAKE2b-256 of
`iroha-connect|sid|ml-kem-768|`, the network, that key and the nonce. A relay
therefore cannot put in a key of its own, and no approval is sent before this
check.

A version 2 link must carry `s`, a pairing secret of 16 bytes as unpadded
base64url. A version 1 link must not. The approval of a version 2 link proves
that the wallet read this link. The wallet builds the approval preimage as for
version 1 and takes its HMAC-SHA256 under the secret, with
`iroha-connect|pairing|v1|` before the preimage. The result goes into the
sign-in proof of the approval as `nonce`, with `domain`
`iroha-connect|pairing|v1` and `-` for the other texts. The signed preimage
then holds the BLAKE2b-256 hash of that proof as `proof`, directly before
`relay_auth`. The secret stays in memory. No frame, log or error holds it.
`Fixtures/Modernization/pairing_vectors.json` comes from Iroha and fixes every
byte.

"Connect" and "Sign" are enabled once the request has been in front for a
second. A second link does not replace an open request. A request opens only
above the main page, or above the page with the other networks when SORA2
cannot be reached. A link that arrives while the wallet starts, asks for the
PIN, sends something, still shows a closed connection or shows a page that
must stay open waits until that is done, for two minutes at most. The wallet
does not keep a waiting link when it goes to the background. An open request
ends then as well, also while the wallet asks for the PIN. After a link was
dropped, the wallet says so the next time it is in front and free. The
welcome and recovery pages have no open wallet, so a link is refused there at
once.

Uranai requests `sign_transaction` then `sign_raw`, with
no events and only the resource `iroha:torii:canonical-request:v1`. A
raw-only permission cannot request Torii authentication. Separate,
explicitly scoped text-message grants for other apps retain their own
signature purpose.

After approval the Connect screen displays the public key for registration.
It remains selectable if the browser disconnects after account lookup.
The key uses HKDF-SHA256 on the controller seed, with the 32 network bytes
as salt and UTF-8 `sora-wallet:connect:offchain:v1` as info. The public key
must be registered separately on Taira using `SetAccountSigningKeyV1`.
Connect never installs or replaces a registration. Each approved request
reads the public key and generation from
`GET /v1/accounts/{account_id}/signing-key` without following redirects.
Missing, unreadable or mismatched registrations prevent signing. If Taira has
no key for the account, the wallet says so and that it cannot register one.

The wallet reviews network-bound POST authentication for
`/v1/contracts/view`, `/v1/contracts/call`,
`/v1/contracts/call/batch/prepare` and `/v1/fees/quote`. The review shows
the body digest. The wallet receives no body contents in this request.
Confirming an authentication request uses the registered key and purpose 2.
A subsequent trade requires fresh review and authentication.

## Review a buy

Check the displayed contract address against the exact release, then
review the vault, market, outcome index, transfer, minimum shares, fee
limits, gas and expiry. Each XOR cap uses at most nine decimal places.
The supported transaction has two ordered items.
The controller transfers the stated asset and amount to the vault derived
from the universal contract address, then calls Uranai's `buy`. The decoder
checks the controller commitment, pinned code and ABI hashes, typed
arguments, batch metadata and fee policy. The controller signs the marked
BLAKE2b-256 digest of the reviewed unsigned payload. Generic transaction
blobs, standalone transaction digests and other calls are unavailable.
The same code can have more than one deployment address.

## Review a sale

A sale must contain exactly one contract call to `sell`. The wallet rejects
a transfer, any additional call, a zero minimum or an unsigned hint. Review
the number of shares, the minimum XOR proceeds before fees, the exact
contract address, the market and the outcome index. Fee caps use the same
policy as purchases. The wallet verifies the separate sell schema and the
canonical batch binding before requesting approval.

Orders preserve the full positive signed 512-bit range for shares and
minimum proceeds. A purchase still caps the XOR input at 2^53 − 1.

## Bridge transfers

The TONSWAP bridge will lock XOR and KUSD on the next Taira network, which is not
founded yet. `TairaClient.hasBridge` in
`VendorPackages/NexusTransferCodec/Sources/NexusTransferCodec/TairaClient.swift` says
whether the wallet's network has the bridge. It is `false`, and the wallet refuses every
bridge transfer. Set it to `true` together with the id and the address of the new network,
which stand next to it. Connect has no id or address of its own, so nothing else changes.

With the bridge the wallet signs Uranai orders and bridge transfers on the same network.
Each has its own reader, which accepts only a whole transaction of its kind: an order is
a batch of instructions and calls, and a transfer a list with one instruction. Anything
that is not exactly one of the two is refused, a mixture too. The title of the review
says which one it is.

A bridge transfer is a transaction with exactly one `RecordSccpMessage`. The route's
tag decides the token and the destination, so no request can show another one:

| Tag | Token | Destination | Recipient |
| --- | --- | --- | --- |
| 69 | XOR | TON Testnet | workchain 0, not bounceable |
| 70 | KUSD | TON Testnet | workchain 0, not bounceable |
| 71 | XOR | Solana Testnet | Base58 |
| 72 | XOR | Ethereum Sepolia Testnet | EIP-55 |

The wallet decodes the bytes that it signs and shows the amount, token, destination,
recipient and largest fee. It refuses every other tag, a second instruction, metadata,
a sponsor, a wrong checksum, any missing or extra byte, an amount that the
destination cannot count in 10^-9 and a recipient that the bridge cannot pay. The first
limit of 1,000 for one transfer is only mentioned, because the SORA Parliament can change it.
`bridge-transfer.json` in the codec's tests holds transfers from the website's own encoder with
a made-up network id.

## Offline tests

With the pinned packages installed, set `SIMULATOR_ID` to an available
iOS 26 simulator identifier and run from this repository.

```sh
xcodebuild test -project SoraPassport.xcodeproj -scheme SoraPassportTests \
  -disableAutomaticPackageResolution -skipPackageUpdates \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -only-testing:SoraPassportTests/IrohaConnectTests \
  -only-testing:SoraPassportTests/IrohaConnectScreenFlowTests \
  -only-testing:SoraPassportTests/IrohaConnectBridgeTests \
  -only-testing:SoraPassportTests/IrohaConnectSessionBoundaryTests \
  -only-testing:SoraPassportTests/IrohaConnectTransportBoundaryTests \
  CODE_SIGNING_ALLOWED=NO
swift test --package-path VendorPackages/NexusTransferCodec
```

The sibling Uranai repository also has `npm run verify:mobile`. The
offline replay uses a fixed public test account and the production
protocol and session engine with a test transport, clock and key provider.
It does not send a transaction to Taira.
