// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import IrohaCrypto
import NexusTransferCodec
import RobinHood
import SoraKeystore
import SSFCrypto
import SSFUtils

/// Normalizes only Foundation's reviewed file-protection values. Callers must
/// treat missing, malformed, or future unknown metadata as a verification
/// failure instead of allowing two absent attributes to compare as equal.
enum FileProtectionMetadata {
    enum Failure: Error {
        case unavailable
    }

    private static let reviewedRawValues: Set<String> = [
        FileProtectionType.none.rawValue,
        FileProtectionType.complete.rawValue,
        FileProtectionType.completeUnlessOpen.rawValue,
        FileProtectionType.completeUntilFirstUserAuthentication.rawValue,
    ]

    #if targetEnvironment(simulator)
        /// CoreSimulator's host-backed filesystem does not expose
        /// `NSFileProtectionKey`, even after Foundation accepts the requested
        /// class. Keep a test-only inode xattr so simulator tests can exercise
        /// the same rename, hard-link, rollback, and mismatch state machine.
        /// Device builds never compile this fallback and still require the
        /// actual Foundation protection attribute.
        private static let simulatorAttributeName =
            "com.soramitsu.sora.simulator-file-protection"
        private static let maximumSimulatorAttributeBytes = 128
    #endif

    static func normalized(_ value: Any?) -> FileProtectionType? {
        let candidate: FileProtectionType
        if let typed = value as? FileProtectionType {
            candidate = typed
        } else if let rawValue = value as? String {
            candidate = FileProtectionType(rawValue: rawValue)
        } else {
            return nil
        }
        guard reviewedRawValues.contains(candidate.rawValue) else {
            return nil
        }
        return candidate
    }

    static func protectionClass(
        at url: URL,
        fileManager: FileManager
    ) throws -> FileProtectionType {
        let attributes = try fileManager.attributesOfItem(
            atPath: url.path
        )
        if let rawProtection = attributes[.protectionKey] {
            guard let protection = normalized(rawProtection) else {
                throw Failure.unavailable
            }
            return protection
        }
        #if targetEnvironment(simulator)
            return try simulatorProtectionClass(at: url)
        #else
            throw Failure.unavailable
        #endif
    }

    static func setProtectionClass(
        _ protection: FileProtectionType,
        at url: URL,
        fileManager: FileManager
    ) throws {
        guard reviewedRawValues.contains(protection.rawValue) else {
            throw Failure.unavailable
        }
        try fileManager.setAttributes(
            [.protectionKey: protection],
            ofItemAtPath: url.path
        )
        #if targetEnvironment(simulator)
            let encoded = Data(protection.rawValue.utf8)
            let result = encoded.withUnsafeBytes { bytes -> Int32 in
                guard let baseAddress = bytes.baseAddress else {
                    return -1
                }
                return simulatorAttributeName.withCString { name in
                    url.withUnsafeFileSystemRepresentation { path in
                        guard let path else {
                            return -1
                        }
                        return Darwin.setxattr(
                            path,
                            name,
                            baseAddress,
                            bytes.count,
                            0,
                            XATTR_NOFOLLOW
                        )
                    }
                }
            }
            guard result == 0 else {
                throw Failure.unavailable
            }
        #endif
    }

    #if targetEnvironment(simulator)
        private static func simulatorProtectionClass(
            at url: URL
        ) throws -> FileProtectionType {
            let byteCount = simulatorAttributeName.withCString { name in
                url.withUnsafeFileSystemRepresentation { path in
                    guard let path else {
                        return ssize_t(-1)
                    }
                    return Darwin.getxattr(
                        path,
                        name,
                        nil,
                        0,
                        0,
                        XATTR_NOFOLLOW
                    )
                }
            }
            guard
                byteCount > 0,
                byteCount <= maximumSimulatorAttributeBytes
            else {
                throw Failure.unavailable
            }
            var encoded = Data(count: byteCount)
            let actualCount = encoded.withUnsafeMutableBytes { bytes in
                simulatorAttributeName.withCString { name in
                    url.withUnsafeFileSystemRepresentation { path in
                        guard let path, let baseAddress = bytes.baseAddress else {
                            return ssize_t(-1)
                        }
                        return Darwin.getxattr(
                            path,
                            name,
                            baseAddress,
                            bytes.count,
                            0,
                            XATTR_NOFOLLOW
                        )
                    }
                }
            }
            guard
                actualCount == byteCount,
                let rawValue = String(data: encoded, encoding: .utf8),
                let protection = normalized(rawValue)
            else {
                throw Failure.unavailable
            }
            return protection
        }
    #endif
}

/// Admission for a terminal Core Data migration attempt: exactly the five
/// expected entries, each of the expected kind. Any other entry makes the
/// attempt unresolved, with one exception: the hidden files `DurableFileWriter`
/// itself leaves beside a target when the process dies inside a write. Those
/// are swept (or, while they cannot be swept, ignored) before the entries are
/// compared, because the published files alone carry the attempt's state.
enum WalletMigrationSafetyNamespaceAdmission {
    enum Failure: Error {
        case invalidAttemptNamespace
    }

    private static let expectedActivatedAttemptRootNames: Set<String> = [
        "account-manifest.json",
        "journal.json",
        "legacy-store",
        "settings-backup.plist",
        "staging",
    ]
    private static let expectedRegularFileNames: Set<String> = [
        "account-manifest.json",
        "journal.json",
        "settings-backup.plist",
    ]
    private static let expectedDirectoryNames: Set<String> = [
        "legacy-store",
        "staging",
    ]

    static func isExactActivatedAttemptRoot(
        at attemptURL: URL,
        fileManager: FileManager
    ) throws -> Bool {
        guard try entryKindNoFollow(at: attemptURL) == mode_t(S_IFDIR) else {
            return false
        }
        let entries = try DurableFileWriter.contentsIgnoringLeftovers(
            of: attemptURL,
            fileManager: fileManager,
            includingPropertiesForKeys: nil
        )
        guard
            entries.count == expectedActivatedAttemptRootNames.count,
            Set(entries.map(\.lastPathComponent)) ==
                expectedActivatedAttemptRootNames
        else {
            return false
        }
        for entry in entries {
            let name = entry.lastPathComponent
            let expectedKind: mode_t
            if expectedRegularFileNames.contains(name) {
                expectedKind = mode_t(S_IFREG)
            } else if expectedDirectoryNames.contains(name) {
                expectedKind = mode_t(S_IFDIR)
            } else {
                return false
            }
            guard try entryKindNoFollow(at: entry) == expectedKind else {
                return false
            }
        }
        return true
    }

    static func isRegularFileNoFollow(at url: URL) throws -> Bool {
        try entryKindNoFollow(at: url) == mode_t(S_IFREG)
    }

    private static func entryKindNoFollow(at url: URL) throws -> mode_t {
        var metadata = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                return -1
            }
            return Darwin.lstat(path, &metadata)
        }
        guard result == 0 else {
            throw Failure.invalidAttemptNamespace
        }
        return metadata.st_mode & mode_t(S_IFMT)
    }
}

/// Crash-durable publication for small migration records and activation
/// pointers. The replacement is prepared in the target directory, synced,
/// renamed atomically, and followed by directory and bounded ancestor syncs.
/// Existing targets are
/// accepted only when they are regular files; their protection class and
/// POSIX permissions are carried onto the replacement.
///
/// While a write runs, the target's directory also holds hidden helper files
/// (see `LeftoverKind`). The published file is the only state: it always names
/// either the complete old content or the complete new content. The helper
/// files are removed before `write` returns, whether it succeeds or throws. A
/// process that dies inside a write cannot remove them, so they are swept
/// later (`sweepLeftovers`) and never count as wallet data or as evidence.
enum DurableFileWriter {
    enum Failure: LocalizedError {
        case invalidTarget
        case fileSystemFailure

        var errorDescription: String? {
            switch self {
            case .invalidTarget:
                return "The durable wallet file target is invalid."
            case .fileSystemFailure:
                return "The durable wallet file could not be committed."
            }
        }
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private struct FileState: Equatable {
        let identity: FileIdentity
        let permissions: mode_t
    }

    /// The hidden names one write creates beside its target.
    private struct HelperNames {
        let temporary = ".durable-\(UUID().uuidString).tmp"
        let rollback = ".durable-rollback-\(UUID().uuidString).anchor"
        let safety = ".durable-rollback-\(UUID().uuidString).safety-anchor"
        let withdrawn = ".durable-failed-\(UUID().uuidString).withdrawn"

        var all: [String] { [temporary, rollback, safety, withdrawn] }
    }

    /// What every check of one write compares against: the open directory,
    /// the target, the protection class the target keeps, and the file
    /// manager.
    private struct PublicationScope {
        let context: DirectoryContext
        let targetURL: URL
        let retainedProtection: FileProtectionType
        let fileManager: FileManager
    }

    /// A hidden name beside the target, with its URL computed once.
    private struct HiddenEntry {
        let name: String
        let url: URL
    }

    /// The hidden entries one write works with. After an exchange the
    /// temporary name holds the displaced original.
    private struct WriteEntries {
        let temporary: HiddenEntry
        let rollback: HiddenEntry
        let safetyName: String
        let withdrawnName: String
    }

    static func write(
        _ data: Data,
        to targetURL: URL,
        fileManager: FileManager,
        protection: FileProtectionType,
        afterAtomicPublication: ((URL) throws -> Void)? = nil
    ) throws {
        let context = try openValidatedDirectory(
            containing: targetURL
        )
        defer { _ = Darwin.close(context.descriptor) }
        // From here until this call returns, a sweep leaves this directory
        // alone: the hidden names below belong to a write in progress.
        let activeDirectory = try beginWrite(in: context.descriptor)
        defer { endWrite(in: activeDirectory) }

        let originalState = try regularFileState(
            named: context.targetName,
            in: context.descriptor
        )
        let originalProtection = try verifiedOriginalProtection(
            of: originalState,
            at: targetURL,
            context: context,
            fileManager: fileManager
        )

        let helperNames = HelperNames()
        let temporaryName = helperNames.temporary
        let rollbackName = helperNames.rollback
        let temporaryURL = context.directoryURL
            .appendingPathComponent(temporaryName)
        let rollbackURL = context.directoryURL
            .appendingPathComponent(rollbackName)
        let descriptor = Darwin.openat(
            context.descriptor,
            temporaryName,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            mode_t(0o600)
        )
        guard descriptor >= 0 else {
            throw Failure.fileSystemFailure
        }

        var temporaryIdentity: FileIdentity?
        var rollbackIdentity: FileIdentity?
        var wasRenamed = false
        // Declared before the defer below, so it runs after it: the last step
        // of every exit, successful or not, removes the hidden names this
        // call created and still finds. An I/O error inside a write therefore
        // leaves nothing behind for a later directory check to trip over.
        defer {
            removeOwnHelperFiles(
                helperNames,
                preparedIdentity: temporaryIdentity,
                originalIdentity: originalState?.identity,
                context: context
            )
        }
        defer {
            _ = Darwin.close(descriptor)
            removeUnpublishedTemporary(
                named: temporaryName,
                preparedIdentity: temporaryIdentity,
                wasRenamed: wasRenamed,
                context: context
            )
        }

        let openedState = try regularDescriptorState(descriptor)
        temporaryIdentity = openedState.identity
        try reach(.temporaryFileCreated, context)
        let permissions = originalState?.permissions ?? mode_t(0o600)
        let retainedProtection = originalProtection ?? protection
        let scope = PublicationScope(
            context: context,
            targetURL: targetURL,
            retainedProtection: retainedProtection,
            fileManager: fileManager
        )
        let entries = WriteEntries(
            temporary: HiddenEntry(name: temporaryName, url: temporaryURL),
            rollback: HiddenEntry(name: rollbackName, url: rollbackURL),
            safetyName: helperNames.safety,
            withdrawnName: helperNames.withdrawn
        )
        try stageReplacement(
            entries.temporary,
            descriptor: descriptor,
            preparedIdentity: temporaryIdentity,
            permissions: permissions,
            scope: scope
        )

        try writeAll(data, to: descriptor)
        try synchronize(descriptor)
        try reach(.temporaryFileWritten, context)

        try verifyUnchangedBeforePublication(
            temporaryName: temporaryName,
            preparedIdentity: temporaryIdentity,
            originalState: originalState,
            scope: scope
        )

        // Keep the exact old inode under a random, exclusive hidden name until
        // the atomically published replacement has passed its final identity
        // and protection checks, so a failed publication can be rolled back
        // to exactly the old file. The anchor is a helper, not a backup:
        // committed-success cleanup or an identity-verified rollback consumes
        // it, and the final cleanup of this call removes it otherwise, but
        // only while the target still names a file this call knows (the old
        // or the new one). After a concurrent change of the target it is left
        // for the later sweep.
        if let originalState {
            try linkRollbackAnchor(named: rollbackName, context: context)
            rollbackIdentity = originalState.identity
            try reach(.rollbackAnchorLinked, context)
            try verifyRollbackAnchor(
                entries.rollback,
                originalState: originalState,
                scope: scope
            )
        }
        do {
            if let originalState {
                // Exchange the prepared inode with the existing target instead
                // of overwriting a name after a racy identity precheck. The
                // displaced inode remains under the random temporary name and
                // must be the exact old inode already retained by rollbackName.
                // If another writer won the name, exchange it back and preserve
                // every name. Every throwing step after this exchange is also
                // enclosed by the publication recovery catch below.
                try verifyPreparedReplacement(
                    entries.temporary,
                    preparedIdentity: temporaryIdentity,
                    scope: scope
                )
                guard
                    Darwin.renameatx_np(
                        context.descriptor,
                        temporaryName,
                        context.descriptor,
                        context.targetName,
                        UInt32(RENAME_SWAP)
                    ) == 0
                else {
                    throw Failure.fileSystemFailure
                }
                wasRenamed = true
                try verifyExchangedPublication(
                    entries,
                    originalState: originalState,
                    publishedIdentity: temporaryIdentity,
                    scope: scope
                )
            } else {
                // A concurrently created target must never be overwritten when
                // the initial inventory observed no file.
                try verifyPreparedReplacement(
                    entries.temporary,
                    preparedIdentity: temporaryIdentity,
                    scope: scope
                )
                guard
                    Darwin.renameatx_np(
                        context.descriptor,
                        temporaryName,
                        context.descriptor,
                        context.targetName,
                        UInt32(RENAME_EXCL)
                    ) == 0
                else {
                    throw Failure.fileSystemFailure
                }
                wasRenamed = true
                try reach(.published, context)
            }
            try afterAtomicPublication?(targetURL)
            try synchronize(context.descriptor)
            try synchronizeAncestorDirectoryEntries(
                from: context.descriptor,
                maximumDepth: 4
            )
            try reach(.publicationSynchronized, context)
            try verifyPublishedTarget(
                publishedIdentity: temporaryIdentity,
                scope: scope
            )
            if
                let originalState,
                let retainedRollbackIdentity = rollbackIdentity,
                let publishedIdentity = temporaryIdentity
            {
                // The new target is already identity/protection verified and
                // its publication is directory/ancestor synced. Anchor cleanup
                // is therefore non-failing: an exact old anchor is removed
                // best-effort, and a cleanup or sync failure must not turn a
                // committed write into an ambiguous thrown failure. What this
                // step cannot remove, the final cleanup of this call or the
                // later sweep removes.
                let didRemoveDisplacedOriginal =
                    discardRollbackAnchorAfterCommit(
                        entries.temporary,
                        originalState: originalState,
                        rollbackIdentity: retainedRollbackIdentity,
                        publishedIdentity: publishedIdentity,
                        scope: scope
                    )
                if didRemoveDisplacedOriginal {
                    // Nothing after this point may throw: the write is
                    // committed. The checkpoint is an observer only.
                    try? reach(.displacedOriginalRemoved, context)
                    let didRemoveRollback =
                        discardRollbackAnchorAfterCommit(
                            entries.rollback,
                            originalState: originalState,
                            rollbackIdentity: retainedRollbackIdentity,
                            publishedIdentity: publishedIdentity,
                            scope: scope
                        )
                    if didRemoveRollback {
                        rollbackIdentity = nil
                    }
                }
            }
        } catch {
            recoverFailedPublication(
                entries,
                originalState: originalState,
                publishedIdentity: temporaryIdentity,
                rollbackIdentity: &rollbackIdentity,
                scope: scope
            )
            throw Failure.fileSystemFailure
        }
    }

    /// The protection class of an existing target, read while the target
    /// still names the file first observed. Nil when there is no target.
    private static func verifiedOriginalProtection(
        of originalState: FileState?,
        at targetURL: URL,
        context: DirectoryContext,
        fileManager: FileManager
    ) throws -> FileProtectionType? {
        let originalProtection: FileProtectionType?
        if let originalState {
            do {
                originalProtection = try FileProtectionMetadata
                    .protectionClass(
                        at: targetURL,
                        fileManager: fileManager
                    )
            } catch {
                throw Failure.invalidTarget
            }
            guard
                try regularFileState(
                    named: context.targetName,
                    in: context.descriptor
                ) == originalState
            else {
                throw Failure.invalidTarget
            }
            guard originalProtection != nil else {
                throw Failure.invalidTarget
            }
        } else {
            originalProtection = nil
        }
        return originalProtection
    }

    /// Run by every exit of a write: a prepared file that was never renamed
    /// into place is removed while its name still holds that exact inode.
    private static func removeUnpublishedTemporary(
        named temporaryName: String,
        preparedIdentity: FileIdentity?,
        wasRenamed: Bool,
        context: DirectoryContext
    ) {
        if !wasRenamed, let temporaryIdentity = preparedIdentity {
            let retained = try? regularFileState(
                named: temporaryName,
                in: context.descriptor
            )
            if retained?.identity == temporaryIdentity {
                let result = Darwin.unlinkat(
                    context.descriptor,
                    temporaryName,
                    0
                )
                if result == 0 {
                    _ = Darwin.fsync(context.descriptor)
                }
            }
        }
    }

    /// Gives the prepared file the kept permissions and protection class,
    /// then checks that its name still holds the inode this write created.
    private static func stageReplacement(
        _ temporary: HiddenEntry,
        descriptor: Int32,
        preparedIdentity temporaryIdentity: FileIdentity?,
        permissions: mode_t,
        scope: PublicationScope
    ) throws {
        let retainedProtection = scope.retainedProtection
        let fileManager = scope.fileManager
        guard Darwin.fchmod(descriptor, permissions) == 0 else {
            throw Failure.fileSystemFailure
        }
        do {
            try FileProtectionMetadata.setProtectionClass(
                retainedProtection,
                at: temporary.url,
                fileManager: fileManager
            )
            guard
                try FileProtectionMetadata.protectionClass(
                    at: temporary.url,
                    fileManager: fileManager
                ) == retainedProtection
            else {
                throw Failure.fileSystemFailure
            }
        } catch {
            throw Failure.fileSystemFailure
        }
        guard Darwin.fchmod(descriptor, permissions) == 0 else {
            throw Failure.fileSystemFailure
        }
        guard
            let stagedState = try regularFileState(
                named: temporary.name,
                in: scope.context.descriptor
            ),
            stagedState.identity == temporaryIdentity,
            stagedState.permissions == permissions
        else {
            throw Failure.invalidTarget
        }
    }

    /// Checks, once the prepared file is written, that its name still holds
    /// it and that the target is still what the write first observed.
    private static func verifyUnchangedBeforePublication(
        temporaryName: String,
        preparedIdentity temporaryIdentity: FileIdentity?,
        originalState: FileState?,
        scope: PublicationScope
    ) throws {
        let context = scope.context
        guard try regularFileState(
            named: temporaryName,
            in: context.descriptor
        )?.identity == temporaryIdentity else {
            throw Failure.invalidTarget
        }
        let currentTargetState = try regularFileState(
            named: context.targetName,
            in: context.descriptor
        )
        guard currentTargetState == originalState else {
            throw Failure.invalidTarget
        }
        if originalState != nil {
            do {
                guard
                    try FileProtectionMetadata.protectionClass(
                        at: scope.targetURL,
                        fileManager: scope.fileManager
                    ) == scope.retainedProtection
                else {
                    throw Failure.invalidTarget
                }
            } catch {
                throw Failure.invalidTarget
            }
        }
    }

    private static func linkRollbackAnchor(
        named rollbackName: String,
        context: DirectoryContext
    ) throws {
        guard
            Darwin.linkat(
                context.descriptor,
                context.targetName,
                context.descriptor,
                rollbackName,
                0
            ) == 0
        else {
            throw Failure.fileSystemFailure
        }
    }

    /// Checks that the new rollback anchor and the target both hold the old
    /// file with the kept protection class, then makes the anchor durable.
    private static func verifyRollbackAnchor(
        _ rollback: HiddenEntry,
        originalState: FileState,
        scope: PublicationScope
    ) throws {
        let context = scope.context
        let fileManager = scope.fileManager
        let retainedProtection = scope.retainedProtection
        do {
            guard
                try regularFileState(
                    named: rollback.name,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: rollback.url,
                    fileManager: fileManager
                ) == retainedProtection,
                try regularFileState(
                    named: context.targetName,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: scope.targetURL,
                    fileManager: fileManager
                ) == retainedProtection
            else {
                throw Failure.invalidTarget
            }
            try synchronize(context.descriptor)
            try synchronizeAncestorDirectoryEntries(
                from: context.descriptor,
                maximumDepth: 4
            )
            try reach(.rollbackAnchorSynchronized, context)
        } catch {
            throw Failure.invalidTarget
        }
    }

    /// The last check before the prepared file is renamed into place.
    private static func verifyPreparedReplacement(
        _ temporary: HiddenEntry,
        preparedIdentity temporaryIdentity: FileIdentity?,
        scope: PublicationScope
    ) throws {
        guard
            let preparedIdentity = temporaryIdentity,
            try regularFileState(
                named: temporary.name,
                in: scope.context.descriptor
            )?.identity == preparedIdentity,
            try FileProtectionMetadata.protectionClass(
                at: temporary.url,
                fileManager: scope.fileManager
            ) == scope.retainedProtection
        else {
            throw Failure.fileSystemFailure
        }
    }

    /// Checks the names right after the exchange: the temporary name holds
    /// the old file, the rollback anchor still does, and the target holds
    /// the new file. Otherwise the exchange is reversed when that can be
    /// proved, and the write fails.
    private static func verifyExchangedPublication(
        _ entries: WriteEntries,
        originalState: FileState,
        publishedIdentity temporaryIdentity: FileIdentity?,
        scope: PublicationScope
    ) throws {
        let context = scope.context
        let fileManager = scope.fileManager
        let retainedProtection = scope.retainedProtection
        let displacedIdentity = try entryIdentity(
            named: entries.temporary.name,
            in: context.descriptor
        )
        do {
            try reach(.published, context)
            guard
                displacedIdentity == originalState.identity,
                try regularFileState(
                    named: entries.temporary.name,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: entries.temporary.url,
                    fileManager: fileManager
                ) == retainedProtection,
                try regularFileState(
                    named: entries.rollback.name,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: entries.rollback.url,
                    fileManager: fileManager
                ) == retainedProtection,
                try regularFileState(
                    named: context.targetName,
                    in: context.descriptor
                )?.identity == temporaryIdentity
            else {
                throw Failure.invalidTarget
            }
        } catch {
            if let displacedIdentity,
               let temporaryIdentity
            {
                _ = reverseRejectedAtomicSwap(
                    displacedName: entries.temporary.name,
                    displacedIdentity: displacedIdentity,
                    targetName: context.targetName,
                    publishedIdentity: temporaryIdentity,
                    context: context
                )
            }
            // Never unlink either the displaced name or rollback anchor
            // after a rejected exchange. They are the only bounded way
            // to preserve both the concurrent target and the old wallet
            // inode when reversal cannot be proved.
            throw Failure.fileSystemFailure
        }
    }

    /// Checks, after the publication is synced, that the target holds the
    /// new file with the kept protection class.
    private static func verifyPublishedTarget(
        publishedIdentity temporaryIdentity: FileIdentity?,
        scope: PublicationScope
    ) throws {
        guard try regularFileState(
            named: scope.context.targetName,
            in: scope.context.descriptor
        )?.identity == temporaryIdentity else {
            throw Failure.fileSystemFailure
        }
        guard
            try FileProtectionMetadata.protectionClass(
                at: scope.targetURL,
                fileManager: scope.fileManager
            ) == scope.retainedProtection
        else {
            throw Failure.fileSystemFailure
        }
    }

    /// The recovery a failed publication runs before the write throws: put
    /// the old file back, or withdraw a new file that had no predecessor,
    /// then protect or remove the hidden copies of the failed new file.
    private static func recoverFailedPublication(
        _ entries: WriteEntries,
        originalState: FileState?,
        publishedIdentity temporaryIdentity: FileIdentity?,
        rollbackIdentity: inout FileIdentity?,
        scope: PublicationScope
    ) {
        if let originalState, rollbackIdentity != nil {
            do {
                try restoreOriginalAfterFailedPublication(
                    entries,
                    originalState: originalState,
                    publishedIdentity: temporaryIdentity,
                    scope: scope
                )
                rollbackIdentity = nil
            } catch {
                // The rollback could not be proved. The target names
                // either the old file or the complete new one, which is
                // exactly what a process death at this point would leave;
                // every caller already treats a thrown write as "may have
                // been published". The helper names are removed by the
                // final cleanup or the later sweep.
            }
        } else if originalState == nil {
            try? removeFailedNewPublication(
                withdrawnName: entries.withdrawnName,
                publishedIdentity: temporaryIdentity,
                retainedProtection: scope.retainedProtection,
                context: scope.context,
                fileManager: scope.fileManager
            )
        }
        if let publishedIdentity = temporaryIdentity {
            try? protectOrRemoveHiddenFailedPublication(
                named: entries.temporary.name,
                at: entries.temporary.url,
                publishedIdentity: publishedIdentity,
                retainedProtection: scope.retainedProtection,
                context: scope.context,
                fileManager: scope.fileManager
            )
            try? protectOrRemoveHiddenFailedPublication(
                named: entries.rollback.name,
                at: entries.rollback.url,
                publishedIdentity: publishedIdentity,
                retainedProtection: scope.retainedProtection,
                context: scope.context,
                fileManager: scope.fileManager
            )
        }
    }

    private static func restoreOriginalAfterFailedPublication(
        _ entries: WriteEntries,
        originalState: FileState,
        publishedIdentity: FileIdentity?,
        scope: PublicationScope
    ) throws {
        let rollbackName = entries.rollback.name
        let rollbackURL = entries.rollback.url
        let safetyName = entries.safetyName
        // After the exchange the temporary name holds the displaced original.
        let displacedOriginalName = entries.temporary.name
        let displacedOriginalURL = entries.temporary.url
        let targetURL = scope.targetURL
        let retainedProtection = scope.retainedProtection
        let context = scope.context
        let fileManager = scope.fileManager
        let safetyURL = context.directoryURL
            .appendingPathComponent(safetyName)
        guard
            let publishedIdentity,
            try regularFileState(
                named: rollbackName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: rollbackURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: displacedOriginalName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: displacedOriginalURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: context.targetName,
                in: context.descriptor
            )?.identity == publishedIdentity
        else {
            throw Failure.fileSystemFailure
        }

        // The rollback exchange consumes rollbackName. First create a second
        // exclusive hard link to the exact old inode, then make both names and
        // their typed protection metadata durable. Any later error leaves the
        // old inode reachable through safetyName or displacedOriginalName.
        guard
            Darwin.linkat(
                context.descriptor,
                rollbackName,
                context.descriptor,
                safetyName,
                0
            ) == 0
        else {
            throw Failure.fileSystemFailure
        }
        try reach(.safetyAnchorLinked, context)
        do {
            guard
                try regularFileState(
                    named: rollbackName,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: rollbackURL,
                    fileManager: fileManager
                ) == retainedProtection,
                try regularFileState(
                    named: safetyName,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: safetyURL,
                    fileManager: fileManager
                ) == retainedProtection,
                try regularFileState(
                    named: displacedOriginalName,
                    in: context.descriptor
                ) == originalState,
                try FileProtectionMetadata.protectionClass(
                    at: displacedOriginalURL,
                    fileManager: fileManager
                ) == retainedProtection,
                try regularFileState(
                    named: context.targetName,
                    in: context.descriptor
                )?.identity == publishedIdentity
            else {
                throw Failure.fileSystemFailure
            }
            try synchronize(context.descriptor)
            try synchronizeAncestorDirectoryEntries(
                from: context.descriptor,
                maximumDepth: 4
            )
        } catch {
            throw Failure.fileSystemFailure
        }

        guard
            Darwin.renameatx_np(
                context.descriptor,
                rollbackName,
                context.descriptor,
                context.targetName,
                UInt32(RENAME_SWAP)
            ) == 0
        else {
            throw Failure.fileSystemFailure
        }
        let displacedIdentity = try entryIdentity(
            named: rollbackName,
            in: context.descriptor
        )
        guard displacedIdentity == publishedIdentity else {
            if let displacedIdentity {
                _ = reverseRejectedAtomicSwap(
                    displacedName: rollbackName,
                    displacedIdentity: displacedIdentity,
                    targetName: context.targetName,
                    publishedIdentity: originalState.identity,
                    context: context
                )
            }
            // Whether reversal succeeds or not, the concurrently displaced
            // inode remains named by rollbackName or targetName, and the old
            // wallet inode remains named by safetyName/displacedOriginalName.
            throw Failure.fileSystemFailure
        }
        try reach(.rolledBack, context)

        guard
            try regularFileState(
                named: context.targetName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: targetURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: safetyName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: safetyURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: displacedOriginalName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: displacedOriginalURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: rollbackName,
                in: context.descriptor
            )?.identity == publishedIdentity
        else {
            throw Failure.fileSystemFailure
        }
        try synchronize(context.descriptor)
        try synchronizeAncestorDirectoryEntries(
            from: context.descriptor,
            maximumDepth: 4
        )
        guard
            try regularFileState(
                named: context.targetName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: targetURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: safetyName,
                in: context.descriptor
            ) == originalState,
            try FileProtectionMetadata.protectionClass(
                at: safetyURL,
                fileManager: fileManager
            ) == retainedProtection,
            try regularFileState(
                named: displacedOriginalName,
                in: context.descriptor
            ) == originalState,
            try regularFileState(
                named: rollbackName,
                in: context.descriptor
            )?.identity == publishedIdentity
        else {
            throw Failure.fileSystemFailure
        }

        try protectOrRemoveHiddenFailedPublication(
            named: rollbackName,
            at: rollbackURL,
            publishedIdentity: publishedIdentity,
            retainedProtection: retainedProtection,
            context: context,
            fileManager: fileManager
        )

        // Rollback is already identity/protection verified and synced. Every
        // following cleanup is exact-identity and non-throwing, so a redundant
        // hidden name is retained rather than turning restoration into an
        // ambiguous failure.
        // rollbackName now either names the exact failed-new inode with the
        // intended protection class durably re-established, or that inode was
        // removed and its absence was proved.
        let didRemoveDisplacedOriginal =
            discardRollbackAnchorAfterCommit(
                HiddenEntry(
                    name: displacedOriginalName,
                    url: displacedOriginalURL
                ),
                originalState: originalState,
                rollbackIdentity: originalState.identity,
                publishedIdentity: originalState.identity,
                scope: scope
            )
        if didRemoveDisplacedOriginal {
            _ = discardRollbackAnchorAfterCommit(
                HiddenEntry(name: safetyName, url: safetyURL),
                originalState: originalState,
                rollbackIdentity: originalState.identity,
                publishedIdentity: originalState.identity,
                scope: scope
            )
        }
    }

    private static func reverseRejectedAtomicSwap(
        displacedName: String,
        displacedIdentity: FileIdentity,
        targetName: String,
        publishedIdentity: FileIdentity,
        context: DirectoryContext
    ) -> Bool {
        guard
            (try? entryIdentity(
                named: displacedName,
                in: context.descriptor
            )) == displacedIdentity,
            (try? entryIdentity(
                named: targetName,
                in: context.descriptor
            )) == publishedIdentity,
            Darwin.renameatx_np(
                context.descriptor,
                displacedName,
                context.descriptor,
                targetName,
                UInt32(RENAME_SWAP)
            ) == 0,
            (try? entryIdentity(
                named: displacedName,
                in: context.descriptor
            )) == publishedIdentity,
            (try? entryIdentity(
                named: targetName,
                in: context.descriptor
            )) == displacedIdentity
        else {
            return false
        }
        do {
            try synchronize(context.descriptor)
            try synchronizeAncestorDirectoryEntries(
                from: context.descriptor,
                maximumDepth: 4
            )
            guard
                try entryIdentity(
                    named: displacedName,
                    in: context.descriptor
                ) == publishedIdentity,
                try entryIdentity(
                    named: targetName,
                    in: context.descriptor
                ) == displacedIdentity
            else {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private static func discardRollbackAnchorAfterCommit(
        _ anchor: HiddenEntry,
        originalState: FileState,
        rollbackIdentity: FileIdentity,
        publishedIdentity: FileIdentity,
        scope: PublicationScope
    ) -> Bool {
        let rollbackName = anchor.name
        let rollbackURL = anchor.url
        let targetURL = scope.targetURL
        let retainedProtection = scope.retainedProtection
        let context = scope.context
        let fileManager = scope.fileManager
        guard
            rollbackIdentity == originalState.identity,
            (try? regularFileState(
                named: rollbackName,
                in: context.descriptor
            ))?.identity == rollbackIdentity,
            (try? FileProtectionMetadata.protectionClass(
                at: rollbackURL,
                fileManager: fileManager
            )) == retainedProtection,
            (try? regularFileState(
                named: context.targetName,
                in: context.descriptor
            ))?.identity == publishedIdentity,
            (try? FileProtectionMetadata.protectionClass(
                at: targetURL,
                fileManager: fileManager
            )) == retainedProtection,
            Darwin.unlinkat(
                context.descriptor,
                rollbackName,
                0
            ) == 0
        else {
            return false
        }
        // Durability of removing a redundant old-inode anchor is desirable,
        // but it is not part of the already committed replacement result.
        try? synchronize(context.descriptor)
        try? synchronizeAncestorDirectoryEntries(
            from: context.descriptor,
            maximumDepth: 4
        )
        return true
    }

    private static func protectOrRemoveHiddenFailedPublication(
        named name: String,
        at url: URL,
        publishedIdentity: FileIdentity,
        retainedProtection: FileProtectionType,
        context: DirectoryContext,
        fileManager: FileManager
    ) throws {
        guard let initialState = try regularFileState(
            named: name,
            in: context.descriptor
        ) else {
            return
        }
        guard initialState.identity == publishedIdentity else {
            throw Failure.fileSystemFailure
        }

        do {
            try FileProtectionMetadata.setProtectionClass(
                retainedProtection,
                at: url,
                fileManager: fileManager
            )
            guard
                try regularFileState(
                    named: name,
                    in: context.descriptor
                )?.identity == publishedIdentity,
                try FileProtectionMetadata.protectionClass(
                    at: url,
                    fileManager: fileManager
                ) == retainedProtection
            else {
                throw Failure.fileSystemFailure
            }

            let descriptor = Darwin.openat(
                context.descriptor,
                name,
                O_RDONLY | O_NOFOLLOW | O_CLOEXEC
            )
            guard descriptor >= 0 else {
                throw Failure.fileSystemFailure
            }
            defer { _ = Darwin.close(descriptor) }
            guard
                try regularDescriptorState(descriptor).identity ==
                    publishedIdentity
            else {
                throw Failure.fileSystemFailure
            }
            try synchronize(descriptor)
            guard
                try regularFileState(
                    named: name,
                    in: context.descriptor
                )?.identity == publishedIdentity,
                try FileProtectionMetadata.protectionClass(
                    at: url,
                    fileManager: fileManager
                ) == retainedProtection
            else {
                throw Failure.fileSystemFailure
            }
            try synchronize(context.descriptor)
            try synchronizeAncestorDirectoryEntries(
                from: context.descriptor,
                maximumDepth: 4
            )
            guard
                try regularFileState(
                    named: name,
                    in: context.descriptor
                )?.identity == publishedIdentity,
                try FileProtectionMetadata.protectionClass(
                    at: url,
                    fileManager: fileManager
                ) == retainedProtection
            else {
                throw Failure.fileSystemFailure
            }
        } catch {
            try removeHiddenFailedPublicationIfExact(
                named: name,
                publishedIdentity: publishedIdentity,
                context: context
            )
        }
    }

    private static func removeHiddenFailedPublicationIfExact(
        named name: String,
        publishedIdentity: FileIdentity,
        context: DirectoryContext
    ) throws {
        guard
            try regularFileState(
                named: name,
                in: context.descriptor
            )?.identity == publishedIdentity
        else {
            throw Failure.fileSystemFailure
        }
        let unlinkResult = Darwin.unlinkat(
            context.descriptor,
            name,
            0
        )
        if unlinkResult != 0 {
            guard
                try entryIdentity(
                    named: name,
                    in: context.descriptor
                ) == nil
            else {
                throw Failure.fileSystemFailure
            }
        }
        guard
            try entryIdentity(
                named: name,
                in: context.descriptor
            ) == nil
        else {
            throw Failure.fileSystemFailure
        }
        try synchronize(context.descriptor)
        try synchronizeAncestorDirectoryEntries(
            from: context.descriptor,
            maximumDepth: 4
        )
        guard
            try entryIdentity(
                named: name,
                in: context.descriptor
            ) == nil
        else {
            throw Failure.fileSystemFailure
        }
    }

    private static func removeFailedNewPublication(
        withdrawnName: String,
        publishedIdentity: FileIdentity?,
        retainedProtection: FileProtectionType,
        context: DirectoryContext,
        fileManager: FileManager
    ) throws {
        let withdrawnURL = context.directoryURL.appendingPathComponent(
            withdrawnName
        )
        guard
            let publishedIdentity,
            try entryIdentity(
                named: context.targetName,
                in: context.descriptor
            ) == publishedIdentity,
            try entryIdentity(
                named: withdrawnName,
                in: context.descriptor
            ) == nil,
            Darwin.renameatx_np(
                context.descriptor,
                context.targetName,
                context.descriptor,
                withdrawnName,
                UInt32(RENAME_EXCL)
            ) == 0
        else {
            throw Failure.fileSystemFailure
        }

        let withdrawnIdentity = try entryIdentity(
            named: withdrawnName,
            in: context.descriptor
        )
        try reach(.failedPublicationWithdrawn, context)
        guard withdrawnIdentity == publishedIdentity else {
            // The target changed between observation and withdrawal. Restore
            // that exact concurrent entry only when the target is still absent;
            // otherwise preserve both names and let recovery/support decide.
            if
                let withdrawnIdentity,
                try entryIdentity(
                    named: context.targetName,
                    in: context.descriptor
                ) == nil,
                Darwin.renameatx_np(
                    context.descriptor,
                    withdrawnName,
                    context.descriptor,
                    context.targetName,
                    UInt32(RENAME_EXCL)
                ) == 0
            {
                try? synchronize(context.descriptor)
                try? synchronizeAncestorDirectoryEntries(
                    from: context.descriptor,
                    maximumDepth: 4
                )
                guard
                    try entryIdentity(
                        named: context.targetName,
                        in: context.descriptor
                    ) == withdrawnIdentity,
                    try entryIdentity(
                        named: withdrawnName,
                        in: context.descriptor
                    ) == nil
                else {
                    throw Failure.fileSystemFailure
                }
            }
            throw Failure.fileSystemFailure
        }
        try protectOrRemoveHiddenFailedPublication(
            named: withdrawnName,
            at: withdrawnURL,
            publishedIdentity: publishedIdentity,
            retainedProtection: retainedProtection,
            context: context,
            fileManager: fileManager
        )
        guard
            try entryIdentity(
                named: context.targetName,
                in: context.descriptor
            ) != publishedIdentity
        else {
            throw Failure.fileSystemFailure
        }
        if let retainedState = try regularFileState(
            named: withdrawnName,
            in: context.descriptor
        ) {
            guard
                retainedState.identity == publishedIdentity,
                try FileProtectionMetadata.protectionClass(
                    at: withdrawnURL,
                    fileManager: fileManager
                ) == retainedProtection
            else {
                throw Failure.fileSystemFailure
            }
        }
    }

    // MARK: - Helper files of an interrupted write

    /// The hidden names `write` creates beside its target. Each carries a
    /// random UUID, so the four patterns identify this writer's files exactly.
    enum LeftoverKind: Equatable {
        /// `.durable-<UUID>.tmp`: the new content before publication, or the
        /// old file displaced by the atomic exchange.
        case temporary
        /// `.durable-rollback-<UUID>.anchor`: a second name of the old file.
        case rollbackAnchor
        /// `.durable-rollback-<UUID>.safety-anchor`: a third name of the old
        /// file, held while a failed publication is rolled back.
        case safetyAnchor
        /// `.durable-failed-<UUID>.withdrawn`: a new file taken back from its
        /// target name after its publication failed.
        case withdrawn
    }

    /// Classifies an entry name. Only the exact names `write` generates
    /// match: fixed prefix, the canonical upper-case UUID, fixed suffix.
    static func leftoverKind(ofEntryNamed name: String) -> LeftoverKind? {
        func matches(prefix: String, suffix: String) -> Bool {
            guard
                name.hasPrefix(prefix),
                name.hasSuffix(suffix),
                name.utf8.count ==
                    prefix.utf8.count + 36 + suffix.utf8.count
            else {
                return false
            }
            let identifier = String(
                name.dropFirst(prefix.count).dropLast(suffix.count)
            )
            return UUID(uuidString: identifier)?.uuidString == identifier
        }
        if matches(prefix: ".durable-rollback-", suffix: ".safety-anchor") {
            return .safetyAnchor
        }
        if matches(prefix: ".durable-rollback-", suffix: ".anchor") {
            return .rollbackAnchor
        }
        if matches(prefix: ".durable-failed-", suffix: ".withdrawn") {
            return .withdrawn
        }
        if matches(prefix: ".durable-", suffix: ".tmp") {
            return .temporary
        }
        return nil
    }

    /// What a name that only this writer creates holds right now.
    private enum LeftoverEntryState {
        /// The name is not one of the writer's.
        case notALeftoverName
        /// A regular file: a helper file.
        case helperFile
        /// Nothing: the write that owned the name removed it a moment ago.
        case gone
        /// A link, a directory, or an entry that cannot be examined. The
        /// writer creates regular files only, so this is not its own.
        case foreign
    }

    private static func leftoverEntryState(at url: URL) -> LeftoverEntryState {
        guard leftoverKind(ofEntryNamed: url.lastPathComponent) != nil else {
            return .notALeftoverName
        }
        var status = stat()
        var failure: Int32 = 0
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                failure = EINVAL
                return -1
            }
            let outcome = Darwin.lstat(path, &status)
            if outcome != 0 {
                failure = errno
            }
            return outcome
        }
        guard result == 0 else {
            return failure == ENOENT ? .gone : .foreign
        }
        return (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
            ? .helperFile
            : .foreign
    }

    /// True for a regular file (not a link, not a directory) whose name only
    /// this writer creates.
    static func isLeftoverFile(at url: URL) -> Bool {
        leftoverEntryState(at: url) == .helperFile
    }

    struct LeftoverSweep: Equatable {
        /// Helper files removed by this sweep.
        var removed = 0
        /// Entries with a helper name that were left in place (not a regular
        /// file, or the removal failed).
        var kept = 0
        /// A write is in progress in this directory in this process, so
        /// nothing was touched. The next sweep takes care of it.
        var deferredToActiveWrite = false
    }

    private struct DirectoryIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private static let activityLock = NSLock()
    private static var activeWriteCounts: [DirectoryIdentity: Int] = [:]

    private static func beginWrite(
        in directoryDescriptor: Int32
    ) throws -> DirectoryIdentity {
        var status = stat()
        guard Darwin.fstat(directoryDescriptor, &status) == 0 else {
            throw Failure.invalidTarget
        }
        let identity = DirectoryIdentity(
            device: status.st_dev,
            inode: status.st_ino
        )
        // A sweep holds this lock for its whole run, so a write can never
        // begin in a directory while that directory is being swept.
        activityLock.lock()
        activeWriteCounts[identity, default: 0] += 1
        activityLock.unlock()
        return identity
    }

    private static func endWrite(in identity: DirectoryIdentity) {
        activityLock.lock()
        if let count = activeWriteCounts[identity], count > 1 {
            activeWriteCounts[identity] = count - 1
        } else {
            activeWriteCounts[identity] = nil
        }
        activityLock.unlock()
    }

    /// Removes the helper files an interrupted write left in `directoryURL`.
    ///
    /// Safe by construction:
    /// - only regular files whose name matches `leftoverKind` are removed, so
    ///   a published file (a journal, a snapshot, a pointer, a store copy) can
    ///   never be removed;
    /// - nothing is removed while a write is in progress in the same
    ///   directory in this process, and no write can begin there during the
    ///   sweep;
    /// - a helper file is never the only copy of published state. `write`
    ///   publishes with one atomic rename, so the target name holds the whole
    ///   old file or the whole new file at every instant. A helper holds an
    ///   extra name of the old file, the old file that was just replaced, or
    ///   new content that was never published (the caller was not told it was
    ///   saved).
    ///
    /// Never throws: a directory that cannot be read or an entry that cannot
    /// be removed is reported, and the directory's own check then ignores the
    /// helper names (`contentsIgnoringLeftovers`).
    @discardableResult
    static func sweepLeftovers(in directoryURL: URL) -> LeftoverSweep {
        var result = LeftoverSweep()
        let descriptor = Darwin.open(
            directoryURL.path,
            O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY
        )
        guard descriptor >= 0 else {
            return result
        }
        defer { _ = Darwin.close(descriptor) }
        var status = stat()
        guard
            Darwin.fstat(descriptor, &status) == 0,
            (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
        else {
            return result
        }
        let identity = DirectoryIdentity(
            device: status.st_dev,
            inode: status.st_ino
        )

        activityLock.lock()
        defer { activityLock.unlock() }
        guard activeWriteCounts[identity] == nil else {
            result.deferredToActiveWrite = true
            return result
        }
        guard let names = entryNames(inDirectory: descriptor) else {
            return result
        }
        for name in names where leftoverKind(ofEntryNamed: name) != nil {
            var entry = stat()
            guard
                Darwin.fstatat(
                    descriptor,
                    name,
                    &entry,
                    AT_SYMLINK_NOFOLLOW
                ) == 0
            else {
                if errno != ENOENT {
                    result.kept += 1
                }
                continue
            }
            guard (entry.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
                // The writer creates regular files only. Anything else with
                // such a name is not its own and is left for the directory's
                // strict check to judge.
                result.kept += 1
                continue
            }
            if Darwin.unlinkat(descriptor, name, 0) == 0 {
                result.removed += 1
            } else if errno != ENOENT {
                result.kept += 1
            }
        }
        if result.removed > 0 {
            _ = Darwin.fsync(descriptor)
        }
        return result
    }

    /// The entries of a wallet directory as its strict check must see them:
    /// the writer's helper files are swept first and, where a sweep cannot
    /// remove them now (a write is in progress, or the removal failed),
    /// left out of the result. Every other entry is returned unchanged, so
    /// an unexpected name still fails the caller's check.
    ///
    /// A helper name that the listing saw and that is gone when it is
    /// examined is left out too: a write of another file in this directory
    /// finished in between and removed it. Only a link or a directory with
    /// such a name is returned, for the caller's check to reject.
    static func contentsIgnoringLeftovers(
        of directoryURL: URL,
        fileManager: FileManager,
        includingPropertiesForKeys keys: [URLResourceKey]?
    ) throws -> [URL] {
        let entries = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: []
        )
        guard entries.contains(where: {
            leftoverKind(ofEntryNamed: $0.lastPathComponent) != nil
        }) else {
            return entries
        }
        sweepLeftovers(in: directoryURL)
        return try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: []
        ).filter {
            switch leftoverEntryState(at: $0) {
            case .helperFile, .gone:
                return false
            case .notALeftoverName, .foreign:
                return true
            }
        }
    }

    private static func entryNames(
        inDirectory descriptor: Int32
    ) -> [String]? {
        let duplicate = Darwin.dup(descriptor)
        guard duplicate >= 0 else {
            return nil
        }
        guard let stream = Darwin.fdopendir(duplicate) else {
            _ = Darwin.close(duplicate)
            return nil
        }
        defer { _ = Darwin.closedir(stream) }
        Darwin.rewinddir(stream)
        var names: [String] = []
        while let entry = Darwin.readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(
                    to: CChar.self,
                    capacity: Int(entry.pointee.d_namlen) + 1
                ) { String(cString: $0) }
            }
            if name != ".", name != ".." {
                names.append(name)
            }
        }
        return names
    }

    /// Last step of every `write`: removes the hidden names this call created
    /// and still finds. A name is removed only when it holds a file this call
    /// knows:
    /// - the file it created itself, under a hidden name. That file was not
    ///   published, or it was published and taken back; the caller is told
    ///   the write failed;
    /// - the old file, while the target still names the old or the new file.
    ///   Then the hidden name is an extra name of the published old file, or
    ///   the old file that the new one has replaced.
    /// Anything else (another writer changed the target, or the name holds an
    /// unknown file) is left alone and is the later sweep's to judge.
    private static func removeOwnHelperFiles(
        _ names: HelperNames,
        preparedIdentity: FileIdentity?,
        originalIdentity: FileIdentity?,
        context: DirectoryContext
    ) {
        // `try?` would not tell an absent target from an unreadable one.
        let targetIdentity: FileIdentity?
        do {
            targetIdentity = try entryIdentity(
                named: context.targetName,
                in: context.descriptor
            )
        } catch {
            return
        }
        let targetIsKnown = targetIdentity != nil &&
            (targetIdentity == preparedIdentity ||
                targetIdentity == originalIdentity)
        var didRemove = false
        for name in names.all {
            guard
                let state = try? regularFileState(
                    named: name,
                    in: context.descriptor
                )
            else {
                continue
            }
            let holdsPrepared = preparedIdentity != nil &&
                state.identity == preparedIdentity &&
                targetIdentity != preparedIdentity
            let holdsOriginal = originalIdentity != nil &&
                state.identity == originalIdentity &&
                targetIsKnown
            guard holdsPrepared || holdsOriginal else {
                continue
            }
            if Darwin.unlinkat(context.descriptor, name, 0) == 0 {
                didRemove = true
            }
        }
        if didRemove {
            _ = Darwin.fsync(context.descriptor)
        }
    }

    // MARK: - Checkpoints (tests)

    /// The steps of a write, in order, at which a process death leaves a
    /// different set of files.
    enum Checkpoint: String, CaseIterable {
        case temporaryFileCreated
        case temporaryFileWritten
        case rollbackAnchorLinked
        case rollbackAnchorSynchronized
        case published
        case publicationSynchronized
        case displacedOriginalRemoved
        case safetyAnchorLinked
        case rolledBack
        case failedPublicationWithdrawn
    }

    #if DEBUG || WALLET_TESTING
        /// Tests observe the directory at a checkpoint (to copy what a kill at
        /// that instant leaves) or throw from it (an I/O error at that step).
        /// Opt-in test host only; absent from ordinary Release builds.
        static var checkpointObserver: ((Checkpoint, URL) throws -> Void)?
    #endif

    private static func reach(
        _ checkpoint: Checkpoint,
        _ context: DirectoryContext
    ) throws {
        #if DEBUG || WALLET_TESTING
            try checkpointObserver?(checkpoint, context.directoryURL)
        #endif
    }

    /// Makes a newly copied immutable backup durable before a journal can
    /// advertise it. The copy remains unpublished on any failure, while the
    /// live legacy source is never removed or rewritten.
    static func synchronizeRegularFileAndContainingDirectory(
        at targetURL: URL
    ) throws {
        let context = try openValidatedDirectory(
            containing: targetURL
        )
        defer { _ = Darwin.close(context.descriptor) }
        guard
            let expectedState = try regularFileState(
                named: context.targetName,
                in: context.descriptor
            )
        else {
            throw Failure.invalidTarget
        }
        let descriptor = Darwin.openat(
            context.descriptor,
            context.targetName,
            O_RDONLY | O_NOFOLLOW | O_CLOEXEC
        )
        guard descriptor >= 0 else {
            throw Failure.fileSystemFailure
        }
        defer { _ = Darwin.close(descriptor) }
        guard
            try regularDescriptorState(descriptor).identity ==
                expectedState.identity
        else {
            throw Failure.invalidTarget
        }
        try synchronize(descriptor)
        guard
            try regularFileState(
                named: context.targetName,
                in: context.descriptor
            ) == expectedState
        else {
            throw Failure.invalidTarget
        }
        try synchronize(context.descriptor)
        try synchronizeAncestorDirectoryEntries(
            from: context.descriptor,
            maximumDepth: 4
        )
    }

    private struct DirectoryContext {
        let directoryURL: URL
        let targetName: String
        let descriptor: Int32
    }

    private static func openValidatedDirectory(
        containing targetURL: URL
    ) throws -> DirectoryContext {
        let directoryURL = targetURL.deletingLastPathComponent()
        let targetName = targetURL.lastPathComponent
        guard
            targetURL.isFileURL,
            !targetName.isEmpty,
            targetName != ".",
            targetName != "..",
            !targetName.contains("\0"),
            targetName.utf8.count <= 255,
            targetURL.standardizedFileURL
                .deletingLastPathComponent().path ==
                directoryURL.standardizedFileURL.path
        else {
            throw Failure.invalidTarget
        }
        let descriptor = Darwin.open(
            directoryURL.path,
            O_RDONLY | O_NOFOLLOW | O_CLOEXEC
        )
        guard descriptor >= 0 else {
            throw Failure.invalidTarget
        }
        do {
            var status = stat()
            guard
                Darwin.fstat(descriptor, &status) == 0,
                (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
            else {
                throw Failure.invalidTarget
            }
            return DirectoryContext(
                directoryURL: directoryURL,
                targetName: targetName,
                descriptor: descriptor
            )
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
    }

    private static func regularFileState(
        named name: String,
        in directoryDescriptor: Int32
    ) throws -> FileState? {
        var status = stat()
        guard
            Darwin.fstatat(
                directoryDescriptor,
                name,
                &status,
                AT_SYMLINK_NOFOLLOW
            ) == 0
        else {
            if errno == ENOENT {
                return nil
            }
            throw Failure.fileSystemFailure
        }
        guard
            (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
        else {
            throw Failure.invalidTarget
        }
        return FileState(
            identity: FileIdentity(
                device: status.st_dev,
                inode: status.st_ino
            ),
            permissions: status.st_mode & mode_t(0o7777)
        )
    }

    /// Returns an identity without following the final component. This is used
    /// only to reverse an atomic exchange: even if a concurrent writer placed a
    /// non-regular entry, the displaced entry can be preserved and exchanged
    /// back instead of being overwritten or unlinked.
    private static func entryIdentity(
        named name: String,
        in directoryDescriptor: Int32
    ) throws -> FileIdentity? {
        var status = stat()
        guard
            Darwin.fstatat(
                directoryDescriptor,
                name,
                &status,
                AT_SYMLINK_NOFOLLOW
            ) == 0
        else {
            if errno == ENOENT {
                return nil
            }
            throw Failure.fileSystemFailure
        }
        return FileIdentity(
            device: status.st_dev,
            inode: status.st_ino
        )
    }

    private static func regularDescriptorState(
        _ descriptor: Int32
    ) throws -> FileState {
        var status = stat()
        guard
            Darwin.fstat(descriptor, &status) == 0,
            (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
        else {
            throw Failure.invalidTarget
        }
        return FileState(
            identity: FileIdentity(
                device: status.st_dev,
                inode: status.st_ino
            ),
            permissions: status.st_mode & mode_t(0o7777)
        )
    }

    private static func writeAll(
        _ data: Data,
        to descriptor: Int32
    ) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let baseAddress = bytes.baseAddress else {
                return
            }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    bytes.count - offset
                )
                if written < 0, errno == EINTR {
                    continue
                }
                guard written > 0 else {
                    throw Failure.fileSystemFailure
                }
                offset += written
            }
        }
    }

    private static func synchronize(_ descriptor: Int32) throws {
        while Darwin.fsync(descriptor) != 0 {
            guard errno == EINTR else {
                throw Failure.fileSystemFailure
            }
        }
    }

    /// A file's directory sync does not make a newly-created directory entry
    /// durable in its own parent. Synchronize through the app container's
    /// bounded namespace (for example Library/Application Support/SORA/
    /// WalletNetworks) before advertising a successful commit.
    static func synchronizeAncestorDirectoryEntries(
        from directoryDescriptor: Int32,
        maximumDepth: Int,
        containerURL: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
        openParent: (Int32) -> Int32 = {
            Darwin.openat($0, "..", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
    ) throws {
        guard maximumDepth >= 0, containerURL.isFileURL else {
            throw Failure.invalidTarget
        }
        // Documents/CoreData is only two levels below the app container.
        // A fixed four-parent walk otherwise attempts to open Apple's shared
        // Containers/Data/Application directory, which the device sandbox
        // denies. The container is created by iOS; its parent is not ours to
        // synchronize. Identify that boundary by inode, including /var aliases.
        let containerDescriptor = Darwin.open(
            containerURL.resolvingSymlinksInPath().path,
            O_RDONLY | O_NOFOLLOW | O_CLOEXEC
        )
        guard containerDescriptor >= 0 else { throw Failure.fileSystemFailure }
        defer { _ = Darwin.close(containerDescriptor) }
        var containerState = stat()
        guard Darwin.fstat(containerDescriptor, &containerState) == 0,
              (containerState.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
        else { throw Failure.invalidTarget }

        var currentDescriptor = Darwin.dup(directoryDescriptor)
        guard currentDescriptor >= 0 else {
            throw Failure.fileSystemFailure
        }
        defer { _ = Darwin.close(currentDescriptor) }

        for _ in 0 ..< maximumDepth {
            var currentState = stat()
            guard Darwin.fstat(currentDescriptor, &currentState) == 0,
                  (currentState.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
            else { throw Failure.invalidTarget }
            if currentState.st_dev == containerState.st_dev,
               currentState.st_ino == containerState.st_ino {
                return
            }
            let parentDescriptor = openParent(currentDescriptor)
            guard parentDescriptor >= 0 else {
                throw Failure.fileSystemFailure
            }
            do {
                var status = stat()
                guard
                    Darwin.fstat(parentDescriptor, &status) == 0,
                    (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
                else {
                    throw Failure.invalidTarget
                }
                try synchronize(parentDescriptor)
            } catch {
                _ = Darwin.close(parentDescriptor)
                throw error
            }
            _ = Darwin.close(currentDescriptor)
            currentDescriptor = parentDescriptor
        }
    }
}

enum NetworkId: String, Codable, CaseIterable, Sendable {
    case sora2
    case minamoto
    case taira
}

enum WalletSecretSource: String, Codable {
    case mnemonicEntropy
    case legacyMnemonicEntropy
    case rawSeed
    case legacySecret
    case watchOnly
    /// The account row exists, but no signing material on this device proves
    /// its address (keys missing, for example on a new iPhone, or keys that do
    /// not match). The account stays visible and read-only; its Keychain items,
    /// if any, are left untouched. Restoring its keys upgrades the source.
    case signingUnavailable

    var supportsNexusDerivation: Bool {
        self == .mnemonicEntropy
    }
}

enum WalletMnemonicWordPolicy {
    /// Nexus derivation (new-network child accounts) uses 12 or 24 words only.
    static let userImportWordCounts: Set<Int> = [12, 24]
    /// SORA2 import and restore accept every BIP39 length that released apps
    /// created or imported.
    static let retainedSoraWordCounts: Set<Int> = [12, 15, 18, 21, 24]
    /// Entropy lengths `IRMnemonicCreator.mnemonic(fromEntropy:)` accepts.
    /// App Store 3.8.6 also imported 3/6/9-word phrases (4/8/12 bytes); those
    /// entropy records are kept, but they are proven through the stored seed or
    /// secret instead.
    static let derivableEntropyByteCounts: Set<Int> = [16, 20, 24, 28, 32]
    /// 3/6/9-word phrases App Store 3.8.6 accepted. They are never accepted
    /// without a known identity; they are accepted only to restore a wallet
    /// whose address is explicitly supplied, in a Google Drive backup, or
    /// already in the wallet, and only after the phrase derives that address.
    /// Such wallets are SORA2-only (`rawSeed`): the seed and secret are stored
    /// beside the short entropy, as 3.8.6 did.
    static let retainedShortWordCounts: Set<Int> = [3, 6, 9]
    /// Every length a restore of a known address accepts.
    static let knownAddressRestoreWordCounts = retainedSoraWordCounts.union(retainedShortWordCounts)

    static func isUserImportWordCount(_ count: Int) -> Bool {
        userImportWordCounts.contains(count)
    }

    static func isDerivableEntropy(_ entropy: Data) -> Bool {
        derivableEntropyByteCounts.contains(entropy.count)
    }

    static func retainedSecretSource(
        forWordCount count: Int
    ) -> WalletSecretSource? {
        switch count {
        case 12, 24:
            return .mnemonicEntropy
        case 15, 18, 21:
            // Released importers accepted every valid BIP39 phrase length.
            // Preserve those SORA2 identities even when their phrase length
            // is outside the Nexus derivation contract.
            return .legacyMnemonicEntropy
        default:
            return nil
        }
    }
}

struct WalletIdentity: Codable, Equatable, Swift.Identifiable {
    /// The existing SORA2 address is a stable local identifier. It is never
    /// sent as migration telemetry.
    let id: String
    let displayName: String
    let existingSoraAddress: String
    let secretSource: WalletSecretSource
}

struct NetworkAccount: Codable, Hashable, Swift.Identifiable, Sendable {
    var id: String { "\(walletId):\(networkId.rawValue)" }

    let walletId: String
    let networkId: NetworkId
    let derivationVersion: Int
    let publicKey: Data
    let address: String
}

extension NetworkAccount {
    /// Accounts saved before 2026-12-11 hold a Taira address with the whole key in it, which
    /// the network no longer takes. The key is saved beside it, so the current address is
    /// known as soon as the account is read. The file changes with its next ordinary save.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let networkId = try values.decode(NetworkId.self, forKey: .networkId)
        let publicKey = try values.decode(Data.self, forKey: .publicKey)
        let address = try values.decode(String.self, forKey: .address)
        self.init(
            walletId: try values.decode(String.self, forKey: .walletId), networkId: networkId,
            derivationVersion: try values.decode(Int.self, forKey: .derivationVersion), publicKey: publicKey,
            address: networkId == .taira
                ? IrohaAddressCodec.currentTairaAddress(address, publicKey: publicKey) : address
        )
    }
}

struct WalletNetworkSnapshot: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let selectedWalletId: String?
    let wallets: [WalletIdentity]
    let accounts: [NetworkAccount]
    let createdAt: Date
    /// Absent in older snapshots: the algorithm is unknown, never inferred
    /// from an address/public key that Ed25519 and Sr25519 can share.
    var soraCryptoTypes: [String: CryptoType]? = nil

    static func cryptoTypes(from accounts: [AccountItem]) -> [String: CryptoType] {
        // Inventory verification rejects duplicate addresses separately.
        accounts.reduce(into: [:]) { result, account in
            result[account.address] = account.cryptoType
        }
    }
}

enum WalletAccountCommitStage: String, Codable {
    case prepared
    case secretsPersisted
    case coreDataCommitted
    case networkModelActivated
    case activated
    /// An interrupted create or import whose account row never reached Core
    /// Data, or whose row was removed afterwards by a version that knows no
    /// journal (App Store 3.8.6). Nothing is deleted: any Keychain items it
    /// wrote stay in place and a later import of the same phrase adopts them.
    case abandoned

    /// Activated and abandoned journals need no further recovery.
    var isTerminal: Bool {
        self == .activated || self == .abandoned
    }
}

struct WalletAccountCommitJournal: Codable, Equatable {
    let id: UUID
    let walletId: String
    let expectedExistingWalletIds: [String]
    var stage: WalletAccountCommitStage
    let createdAt: Date
    var updatedAt: Date
    // Optional for journals written before restart recovery was supported.
    var recoveryMarker: WalletMigrationRecoveryMarker? = nil
}

/// Non-secret interruption journal for new/imported wallets. An unfinished
/// record forces recovery; it is never interpreted as permission to delete
/// Keychain or Core Data material.
///
/// The directory may hold journals only. The hidden helper files of a journal
/// write that the process did not survive are not journals and are removed
/// before the directory is read; any other unexpected entry still fails.
final class WalletAccountCommitJournalStore {
    private static let lock = NSLock()
    private static let retainedActivatedJournals = 8
    private static let maximumJournalFiles = 16
    private static let maximumJournalBytes = 64 * 1_024
    private static let maximumJournalNamespaceBytes =
        maximumJournalFiles * maximumJournalBytes
    private static let maximumWalletsPerJournal = 4_096

    private let directoryURL: URL
    private let fileManager: FileManager
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(
        fileManager: FileManager = .default,
        baseURL: URL? = nil,
        recoveryGate: WalletRecoveryCapabilityGate = .shared
    ) throws {
        self.fileManager = fileManager
        self.recoveryGate = recoveryGate
        let base: URL
        if let baseURL {
            base = baseURL
        } else {
            base = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }
        directoryURL = base
            .appendingPathComponent("SORA", isDirectory: true)
            .appendingPathComponent(
                "WalletAccountCommits",
                isDirectory: true
            )
        encoder = JSONEncoder()
        decoder = JSONDecoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try validateDirectory()
    }

    func begin(
        walletId: String,
        existingWalletIds: [String]
    ) throws -> WalletAccountCommitJournal {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let existingJournals = try loadUnlocked()
        guard
            existingJournals.count < Self.maximumJournalFiles,
            existingJournals.allSatisfy({
                $0.stage.isTerminal
            })
        else {
            throw WalletNetworkMigrationError
                .snapshotVerificationFailed
        }
        let now = Date()
        let journal = WalletAccountCommitJournal(
            id: UUID(),
            walletId: walletId,
            expectedExistingWalletIds: existingWalletIds.sorted(),
            stage: .prepared,
            createdAt: now,
            updatedAt: now
        )
        guard
            !fileManager.fileExists(
                atPath: journalURL(journal.id).path
            )
        else {
            throw WalletNetworkMigrationError
                .snapshotVerificationFailed
        }
        try writeUnlocked(journal)
        return journal
    }

    func advance(
        _ journal: WalletAccountCommitJournal,
        to stage: WalletAccountCommitStage
    ) throws -> WalletAccountCommitJournal {
        try advance(journal, to: stage, rowRemovedOutsideThisVersion: false)
    }

    /// Closes a journal whose account row reached Core Data and is no longer
    /// there while other accounts are: the account was removed afterwards by
    /// a version that knows no journal (App Store 3.8.6, which runs over
    /// this data again when a TestFlight build expires). Only the recovery
    /// that read the database and found the row gone calls this. No key
    /// material is read, written or deleted.
    func abandonAfterRemovalOutsideThisVersion(
        _ journal: WalletAccountCommitJournal
    ) throws -> WalletAccountCommitJournal {
        try advance(
            journal,
            to: .abandoned,
            rowRemovedOutsideThisVersion: true
        )
    }

    private func advance(
        _ journal: WalletAccountCommitJournal,
        to stage: WalletAccountCommitStage,
        rowRemovedOutsideThisVersion: Bool
    ) throws -> WalletAccountCommitJournal {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }
        do {
            let journals = try loadUnlocked()
            guard
                let current = journals.first(where: {
                    $0.id == journal.id
                }),
                Self.journalsMatch(current, journal),
                Self.canAdvance(
                    from: current.stage,
                    to: stage,
                    rowRemovedOutsideThisVersion:
                        rowRemovedOutsideThisVersion
                )
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            var next = current
            next.stage = stage
            next.updatedAt = Date()
            if stage.isTerminal {
                // Cleanup completed evidence before the terminal transition.
                // If cleanup fails, this journal remains unresolved. Any
                // terminal error is also latched because an atomic replace
                // may have succeeded before its verification read failed.
                try pruneActivatedUnlocked(
                    retaining: Self.retainedActivatedJournals - 1
                )
            }
            try writeUnlocked(next)
            if stage.isTerminal {
                let verified = try loadUnlocked()
                guard
                    verified.count <= Self.retainedActivatedJournals,
                    verified.allSatisfy({ $0.stage.isTerminal }),
                    verified.contains(where: {
                        Self.journalsMatch($0, next)
                    })
                else {
                    throw WalletNetworkMigrationError
                        .snapshotVerificationFailed
                }
            }
            return next
        } catch {
            if stage.isTerminal {
                recoveryGate
                    .latchRecoveryAfterAmbiguousWalletCommit()
            }
            throw error
        }
    }

    func journalsForLegacyRecovery() throws -> [WalletAccountCommitJournal] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try loadUnlocked()
    }

    func requireCurrentForLegacyRecovery(_ journal: WalletAccountCommitJournal) throws {
        try withCurrentForLegacyRecovery(journal) {}
    }

    func withCurrentForLegacyRecovery<T>(
        _ journal: WalletAccountCommitJournal,
        _ body: () throws -> T
    ) throws -> T {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let journals = try loadUnlocked()
        guard journals.count == 1, Self.journalsMatch(journals[0], journal) else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        return try body()
    }

    func bindLegacyRecoveryMarker(
        _ journal: WalletAccountCommitJournal,
        marker: WalletMigrationRecoveryMarker
    ) throws -> WalletAccountCommitJournal {
        try recoveryGate.requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let journals = try loadUnlocked()
        guard journals.count == 1, Self.journalsMatch(journals[0], journal),
              journal.expectedExistingWalletIds.isEmpty,
              journal.recoveryMarker == nil || journal.recoveryMarker == marker
        else { throw WalletNetworkMigrationError.snapshotVerificationFailed }
        if journal.recoveryMarker == marker { return journals[0] }
        var bound = journals[0]
        bound.recoveryMarker = marker
        bound.updatedAt = Date()
        try writeUnlocked(bound)
        return bound
    }

    func unresolved() throws -> [WalletAccountCommitJournal] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try loadUnlocked().filter { !$0.stage.isTerminal }
    }

    private func loadUnlocked() throws -> [WalletAccountCommitJournal] {
        try validateDirectory()
        let journalURLs: [URL]
        do {
            // Helper files of a journal write that was cut short are swept
            // (or ignored) here. Every caller holds the store lock, so no
            // journal write of this store is in progress.
            journalURLs = try DurableFileWriter.contentsIgnoringLeftovers(
                of: directoryURL,
                fileManager: fileManager,
                includingPropertiesForKeys: [
                    .fileSizeKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        guard journalURLs.count <= Self.maximumJournalFiles else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        var remainingBytes = Self.maximumJournalNamespaceBytes
        for url in journalURLs {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(
                    forKeys: [
                        .fileSizeKey,
                        .isRegularFileKey,
                        .isSymbolicLinkKey,
                    ]
                )
            } catch {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            guard
                Self.canonicalJournalID(
                    from: url.lastPathComponent
                ) != nil,
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                let fileSize = values.fileSize,
                fileSize > 0,
                fileSize <= Self.maximumJournalBytes,
                fileSize <= remainingBytes
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            remainingBytes -= fileSize
        }
        let journals = try journalURLs.map { url in
            guard let journal = try loadJournalUnlocked(at: url) else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            guard
                url.lastPathComponent ==
                    journalURL(journal.id).lastPathComponent
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            return journal
        }
        guard Set(journals.map(\.id)).count == journals.count else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        return journals
    }

    private func validateDirectory() throws {
        let values: URLResourceValues
        do {
            values = try directoryURL.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ]
            )
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        guard
            values.isDirectory == true,
            values.isSymbolicLink != true
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    private static func canonicalJournalID(
        from fileName: String
    ) -> UUID? {
        let prefix = "wallet-account-"
        let suffix = ".json"
        guard
            fileName.hasPrefix(prefix),
            fileName.hasSuffix(suffix),
            fileName.count > prefix.count + suffix.count
        else {
            return nil
        }
        let value = String(
            fileName
                .dropFirst(prefix.count)
                .dropLast(suffix.count)
        )
        guard
            let id = UUID(uuidString: value),
            fileName == "\(prefix)\(id.uuidString)\(suffix)"
        else {
            return nil
        }
        return id
    }

    private func loadJournalUnlocked(
        at url: URL
    ) throws -> WalletAccountCommitJournal? {
        do {
            let values = try url.resourceValues(
                forKeys: [
                    .fileSizeKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
            guard
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                let fileSize = values.fileSize,
                fileSize > 0,
                fileSize <= Self.maximumJournalBytes
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            let data = try Data(contentsOf: url)
            guard data.count == fileSize else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            let journal = try decoder.decode(
                WalletAccountCommitJournal.self,
                from: data
            )
            try validate(journal)
            return journal
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    private func writeUnlocked(
        _ journal: WalletAccountCommitJournal
    ) throws {
        try validate(journal)
        let data = try encoder.encode(journal)
        guard data.count <= Self.maximumJournalBytes else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        try DurableFileWriter.write(
            data,
            to: journalURL(journal.id),
            fileManager: fileManager,
            protection: .completeUntilFirstUserAuthentication
        )
        guard
            let stored = try loadJournalUnlocked(
                at: journalURL(journal.id)
            ),
            Self.journalsMatch(stored, journal)
        else {
            throw WalletNetworkMigrationError
                .snapshotVerificationFailed
        }
    }

    private func journalURL(_ id: UUID) -> URL {
        directoryURL.appendingPathComponent(
            "wallet-account-\(id.uuidString).json"
        )
    }

    private func validate(
        _ journal: WalletAccountCommitJournal
    ) throws {
        let expectedWalletIds = journal.expectedExistingWalletIds
        guard
            !journal.walletId.isEmpty,
            journal.walletId.utf8.count <= 512,
            expectedWalletIds.count <= Self.maximumWalletsPerJournal,
            Set(expectedWalletIds).count == expectedWalletIds.count,
            expectedWalletIds == expectedWalletIds.sorted(),
            !expectedWalletIds.contains(journal.walletId),
            expectedWalletIds.allSatisfy({
                !$0.isEmpty && $0.utf8.count <= 512
            }),
            journal.createdAt.timeIntervalSince1970.isFinite,
            journal.updatedAt.timeIntervalSince1970.isFinite,
            journal.updatedAt >= journal.createdAt
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    private func pruneActivatedUnlocked(
        retaining maximumCount: Int
    ) throws {
        guard maximumCount >= 0 else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let activated = try loadUnlocked()
            .filter { $0.stage.isTerminal }
            .sorted { $0.updatedAt > $1.updatedAt }
        for journal in activated.dropFirst(
            maximumCount
        ) {
            try fileManager.removeItem(at: journalURL(journal.id))
        }
    }

    private static func canAdvance(
        from current: WalletAccountCommitStage,
        to next: WalletAccountCommitStage,
        rowRemovedOutsideThisVersion: Bool
    ) -> Bool {
        let order: [WalletAccountCommitStage] = [
            .prepared,
            .secretsPersisted,
            .coreDataCommitted,
            .networkModelActivated,
            .activated,
        ]
        if next == .abandoned {
            // Only a recovery that proved the account row never reached Core
            // Data abandons a journal, or one that found the committed row
            // removed again by a version that knows no journal. It writes no
            // key material.
            if rowRemovedOutsideThisVersion {
                return [.coreDataCommitted, .networkModelActivated]
                    .contains(current)
            }
            return [.prepared, .secretsPersisted].contains(current)
        }
        guard
            let currentIndex = order.firstIndex(of: current),
            let nextIndex = order.firstIndex(of: next)
        else {
            return false
        }
        return nextIndex == currentIndex + 1
    }

    private static func journalsMatch(
        _ lhs: WalletAccountCommitJournal,
        _ rhs: WalletAccountCommitJournal
    ) -> Bool {
        lhs.id == rhs.id &&
            lhs.walletId == rhs.walletId &&
            lhs.expectedExistingWalletIds ==
                rhs.expectedExistingWalletIds &&
            lhs.stage == rhs.stage &&
            lhs.recoveryMarker == rhs.recoveryMarker &&
            Int64(lhs.createdAt.timeIntervalSince1970) ==
                Int64(rhs.createdAt.timeIntervalSince1970) &&
            Int64(lhs.updatedAt.timeIntervalSince1970) ==
                Int64(rhs.updatedAt.timeIntervalSince1970)
    }
}

/// Legacy deployment-manifest projection retained for migration decoding and
/// focused compatibility tests. The first-release runtime contract below is
/// fixed independently of these bundle fields.
struct TairaDeploymentBinding: Equatable {
    static let canonicalChainId = UUID(
        uuidString: "fc56984b-2be7-431d-840e-21514d1883f0"
    )!
    static let canonicalToriiBaseURL = URL(
        string: "https://taira.sora.org"
    )!
    static let canonicalPublicMcpEndpoint = URL(
        string: "https://taira.sora.org/v1/mcp"
    )!
    static let canonicalExplorerBaseURL = URL(
        string: "https://taira.sora.org"
    )!
    static let knownChainIds: Set<UUID> = [canonicalChainId]

    let manifestSha256: String
    let manifestSequenceNumber: UInt64
    let admissionSha256: String
    let currentChainId: UUID
    let retiredChainId: UUID
    let currentGenesisHash: String
    let retiredGenesisHash: String
    let currentDeploymentEpoch: UInt64
    let retiredDeploymentEpoch: UInt64
    let canonicalToriiBaseURL: URL
    let publicMcpEndpoint: URL
    let explorerBaseURL: URL

    static func admitted(
        infoDictionary: [String: Any]?
    ) -> TairaDeploymentBinding? {
        guard let values = infoDictionary else {
            return nil
        }
        func exactString(_ key: String) -> String? {
            guard
                let value = values[key] as? String,
                !value.isEmpty,
                value.utf8.count <= 2_048,
                value.unicodeScalars.allSatisfy({
                    $0.value >= 0x20 && !((0x7F ... 0x9F).contains($0.value))
                })
            else {
                return nil
            }
            return value
        }
        func digest(_ key: String) -> String? {
            guard
                let value = exactString(key),
                value != String(repeating: "0", count: 64),
                value.range(
                    of: "^[0-9a-f]{64}$",
                    options: .regularExpression
                ) != nil
            else {
                return nil
            }
            return value
        }
        func epoch(_ key: String) -> UInt64? {
            guard
                let value = exactString(key),
                value.range(
                    of: "^[1-9][0-9]{0,18}$",
                    options: .regularExpression
                ) != nil,
                let parsed = UInt64(value),
                parsed > 0,
                parsed <= 9_007_199_254_740_991
            else {
                return nil
            }
            return parsed
        }
        guard
            exactString("SoraTairaDeploymentAdmissionContractId") ==
                "sora-ios-taira-deployment-admission-v2",
            exactString("SoraTairaPendingRowPolicy") ==
                "schema-77:preserve-exact-uuid:quarantine-recovery-only:no-reinterpretation",
            let manifestSha256 = digest(
                "SoraTairaDeploymentManifestSha256"
            ),
            let manifestSequenceNumber = epoch(
                "SoraTairaDeploymentManifestSequenceNumber"
            ),
            let admissionSha256 = digest(
                "SoraTairaDeploymentAdmissionSha256"
            ),
            manifestSha256 != admissionSha256,
            let currentChainText = exactString(
                "SoraTairaCurrentChainId"
            ),
            let retiredChainText = exactString(
                "SoraTairaRetiredChainId"
            ),
            let currentChainId = UUID(uuidString: currentChainText),
            let retiredChainId = UUID(uuidString: retiredChainText),
            currentChainText == currentChainText.lowercased(),
            retiredChainText == retiredChainText.lowercased(),
            currentChainId == canonicalChainId,
            currentChainId != retiredChainId,
            let currentGenesisHash = digest(
                "SoraTairaCurrentGenesisHash"
            ),
            let retiredGenesisHash = digest(
                "SoraTairaRetiredGenesisHash"
            ),
            currentGenesisHash != retiredGenesisHash,
            let currentDeploymentEpoch = epoch(
                "SoraTairaCurrentDeploymentEpoch"
            ),
            let retiredDeploymentEpoch = epoch(
                "SoraTairaRetiredDeploymentEpoch"
            ),
            currentDeploymentEpoch > retiredDeploymentEpoch,
            let baseText = exactString(
                "SoraTairaCanonicalToriiBaseUrl"
            ),
            let endpointText = exactString(
                "SoraTairaPublicMcpEndpoint"
            ),
            baseText == Self.canonicalToriiBaseURL.absoluteString,
            endpointText == Self.canonicalPublicMcpEndpoint.absoluteString,
            let explorerText = exactString(
                "SoraTairaExplorerBaseUrl"
            ),
            explorerText == Self.canonicalExplorerBaseURL.absoluteString,
            canonicalPublicOrigin(explorerText) != nil
        else {
            return nil
        }
        return TairaDeploymentBinding(
            manifestSha256: manifestSha256,
            manifestSequenceNumber: manifestSequenceNumber,
            admissionSha256: admissionSha256,
            currentChainId: currentChainId,
            retiredChainId: retiredChainId,
            currentGenesisHash: currentGenesisHash,
            retiredGenesisHash: retiredGenesisHash,
            currentDeploymentEpoch: currentDeploymentEpoch,
            retiredDeploymentEpoch: retiredDeploymentEpoch,
            canonicalToriiBaseURL: Self.canonicalToriiBaseURL,
            publicMcpEndpoint: Self.canonicalPublicMcpEndpoint,
            explorerBaseURL: Self.canonicalExplorerBaseURL
        )
    }

    static var admittedFromBundle: TairaDeploymentBinding? {
        admitted(infoDictionary: Bundle.main.infoDictionary)
    }

    func authorizesTransport(to url: URL) -> Bool {
        guard
            let requested = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            ),
            let admitted = URLComponents(
                url: Self.canonicalToriiBaseURL,
                resolvingAgainstBaseURL: false
            ),
            requested.scheme == "https",
            requested.user == nil,
            requested.password == nil,
            requested.host?.lowercased() == admitted.host?.lowercased(),
            requested.port == nil,
            requested.fragment == nil,
            url.path.hasPrefix("/")
        else {
            return false
        }
        if url.path.hasSuffix("/v1/mcp") {
            return url == Self.canonicalPublicMcpEndpoint
        }
        return true
    }

    private static func canonicalPublicOrigin(_ value: String) -> URL? {
        guard
            value.utf8.count <= 512,
            let components = URLComponents(string: value),
            components.scheme == "https",
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil,
            components.path.isEmpty,
            let host = components.host,
            host == host.lowercased(),
            host.contains("."),
            host.range(
                of: "^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$",
                options: .regularExpression
            ) != nil,
            components.port == nil,
            let url = components.url,
            url.absoluteString == value
        else {
            return nil
        }
        return url
    }
}

struct NexusDerivationProfile: Equatable {
    let networkId: NetworkId
    let derivationPath: String
    let i105Discriminant: Int

    static let minamoto = NexusDerivationProfile(
        networkId: .minamoto,
        derivationPath: "m/44'/617'/0'/0'",
        i105Discriminant: 753
    )

    static let taira = NexusDerivationProfile(
        networkId: .taira,
        derivationPath: "m/44'/617'/1'/0'",
        i105Discriminant: 369
    )

    static func persisted(networkId: NetworkId) -> NexusDerivationProfile? {
        switch networkId {
        case .sora2:
            return nil
        case .minamoto:
            return .minamoto
        case .taira:
            return .taira
        }
    }
}

/// Runtime topology policy. The first Taira release is part of the canonical
/// product topology and no longer depends on an operator-selected bundle epoch.
/// The injectable binding remains only for focused migration compatibility tests.
struct NexusNetworkAdmissionPolicy: Equatable {
    let tairaDeployment: TairaDeploymentBinding?
    private let admitsCanonicalTaira: Bool

    init(tairaDeployment: TairaDeploymentBinding?) {
        self.tairaDeployment = tairaDeployment
        admitsCanonicalTaira = tairaDeployment != nil
    }

    private init(admitsCanonicalTaira: Bool) {
        tairaDeployment = nil
        self.admitsCanonicalTaira = admitsCanonicalTaira
    }

    static var current: NexusNetworkAdmissionPolicy {
        NexusNetworkAdmissionPolicy(admitsCanonicalTaira: true)
    }

    var admittedDerivationProfiles: [NexusDerivationProfile] {
        [.minamoto] + (admitsCanonicalTaira ? [.taira] : [])
    }

    var admittedWalletNetworkIds: Set<NetworkId> {
        Set([NetworkId.sora2]).union(
            admittedDerivationProfiles.map(\.networkId)
        )
    }

    var isTairaAdmitted: Bool {
        admitsCanonicalTaira
    }

    static func persistedMnemonicNetworkIdsAreValid(
        _ networkIds: Set<NetworkId>
    ) -> Bool {
        let required: Set<NetworkId> = [.sora2, .minamoto]
        return networkIds == required ||
            networkIds == required.union([.taira])
    }
}

struct NexusNetworkConfiguration: Codable, Equatable {
    let networkId: NetworkId
    let displayName: String
    let chainId: UUID
    let i105Discriminant: Int
    let toriiURL: URL
    let explorerURL: URL
    let derivationPath: String
    let isTestnet: Bool

    /// Production identities can be created offline before the network launches.
    /// Only Taira currently admits network I/O or transaction capabilities.
    var isLive: Bool { networkId == .taira }

    var derivationProfile: NexusDerivationProfile {
        NexusDerivationProfile(
            networkId: networkId,
            derivationPath: derivationPath,
            i105Discriminant: i105Discriminant
        )
    }

    static let minamoto = NexusNetworkConfiguration(
        networkId: .minamoto,
        displayName: "SORA Nexus Production",
        chainId: UUID(uuidString: "00000000-0000-0000-0000-000000000753")!,
        i105Discriminant: NexusDerivationProfile.minamoto.i105Discriminant,
        toriiURL: URL(string: "https://minamoto.sora.org")!,
        explorerURL: URL(string: "https://minamoto-explorer.sora.org")!,
        derivationPath: NexusDerivationProfile.minamoto.derivationPath,
        isTestnet: false
    )

    private static let canonicalTaira = NexusNetworkConfiguration(
        networkId: .taira,
        displayName: "Taira Testnet",
        chainId: TairaDeploymentBinding.canonicalChainId,
        i105Discriminant: NexusDerivationProfile.taira.i105Discriminant,
        toriiURL: TairaDeploymentBinding.canonicalToriiBaseURL,
        explorerURL: TairaDeploymentBinding.canonicalExplorerBaseURL,
        derivationPath: NexusDerivationProfile.taira.derivationPath,
        isTestnet: true
    )

    static var taira: NexusNetworkConfiguration? { canonicalTaira }

    static var admittedWalletNetworkIds: Set<NetworkId> {
        NexusNetworkAdmissionPolicy.current.admittedWalletNetworkIds
    }

    static func admittedWalletNetworkIds(
        deployment: TairaDeploymentBinding?
    ) -> Set<NetworkId> {
        NexusNetworkAdmissionPolicy(
            tairaDeployment: deployment
        ).admittedWalletNetworkIds
    }

    static func taira(
        deployment: TairaDeploymentBinding
    ) -> NexusNetworkConfiguration {
        precondition(
            deployment.currentChainId == TairaDeploymentBinding.canonicalChainId &&
                deployment.canonicalToriiBaseURL ==
                    TairaDeploymentBinding.canonicalToriiBaseURL &&
                deployment.publicMcpEndpoint ==
                    TairaDeploymentBinding.canonicalPublicMcpEndpoint,
            "TAIRA_FIRST_RELEASE_CONTRACT_MISMATCH"
        )
        return canonicalTaira
    }

    static func configuration(for networkId: NetworkId) -> NexusNetworkConfiguration? {
        switch networkId {
        case .sora2:
            return nil
        case .minamoto:
            return .minamoto
        case .taira:
            return taira
        }
    }

    var satisfiesCurrentTairaContract: Bool {
        switch networkId {
        case .taira:
            return chainId == TairaDeploymentBinding.canonicalChainId &&
                toriiURL == TairaDeploymentBinding.canonicalToriiBaseURL &&
                explorerURL ==
                    TairaDeploymentBinding.canonicalExplorerBaseURL &&
                derivationPath == NexusDerivationProfile.taira.derivationPath &&
                i105Discriminant ==
                    NexusDerivationProfile.taira.i105Discriminant &&
                isTestnet
        case .minamoto:
            return self == .minamoto
        case .sora2:
            return false
        }
    }

    static func transportIsAdmitted(for url: URL) -> Bool {
        guard
            let tairaOrigin = URLComponents(
                url: TairaDeploymentBinding.canonicalToriiBaseURL,
                resolvingAgainstBaseURL: false
            ),
            let requested = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            )
        else {
            return false
        }
        return requested.scheme == "https" &&
            requested.host?.lowercased() == tairaOrigin.host?.lowercased() &&
            requested.port == nil &&
            requested.user == nil &&
            requested.password == nil &&
            requested.fragment == nil
    }

    func validate(address: String) throws {
        // Wire validity is independent of the current network policy. Check
        // live admission separately at the point of use, including for recipients.
        let details = try IrohaAddressCodec.parse(address, expectedDiscriminant: i105Discriminant)
        // History can name accounts no wallet key can own. None is used here.
        guard let algorithm = details.algorithm else {
            throw IrohaAddressError(code: .unknownCurve)
        }
        // Where an address holds its key, the codec still decodes an all-zero Ed25519
        // key (history rows can name one); its algorithm must accept a key used here.
        guard try details.publicKeyHex.map({ algorithm.accepts(try Data(hex: $0)) }) ?? true else {
            throw IrohaAddressError(code: .invalidHexAddress)
        }
    }
}

enum WalletNetworkMigrationError: LocalizedError {
    case invalidMnemonic
    case invalidDerivationPath
    case nonHardenedDerivationComponent
    case invalidDerivationIndex
    case keyDerivationFailed
    case invalidPrivateKey
    case snapshotVerificationFailed
    case missingSnapshot
    case missingSelectedWallet
    case explicitRemovalTargetMissing(String)
    case explicitRemovalInventoryMismatch
    case explicitRemovalSelectionMismatch
    case lifecycleMutationBusy
    case walletRecoveryRequired
    case legacyIdentityMismatch(String)

    var errorDescription: String? {
        switch self {
        case .invalidMnemonic:
            return "The encrypted recovery phrase could not be reconstructed."
        case .invalidDerivationPath:
            return "An unsupported Nexus derivation path was requested."
        case .nonHardenedDerivationComponent:
            return "Nexus derivation accepts hardened components only."
        case .invalidDerivationIndex:
            return "A Nexus derivation index is invalid."
        case .keyDerivationFailed:
            return "The Nexus key derivation failed."
        case .invalidPrivateKey:
            return "The derived Nexus private key is invalid."
        case .snapshotVerificationFailed:
            return "The staged wallet network model did not verify."
        case .missingSnapshot:
            return "The active wallet network model is unavailable."
        case .missingSelectedWallet:
            return "Existing wallet accounts were found, but the selected wallet setting is unavailable."
        case .explicitRemovalTargetMissing:
            return "The confirmed wallet is not present in the active wallet network model."
        case .explicitRemovalInventoryMismatch:
            return "The wallet database and active wallet network model do not contain the same accounts."
        case .explicitRemovalSelectionMismatch:
            return "The selected wallet changed before the confirmed wallet removal could be committed."
        case .lifecycleMutationBusy:
            return "Another wallet lifecycle operation is still being committed."
        case .walletRecoveryRequired:
            return "Wallet signing and account changes are unavailable until the preserved wallet state has been recovered."
        case .legacyIdentityMismatch:
            return "A legacy SORA2 wallet identity did not match its encrypted signing material."
        }
    }
}

struct WalletRecoveryVerifiedSourceFile: Equatable {
    let url: URL
    let fileName: String
    let byteCount: Int
    let sha256: String
}

struct WalletRecoveryVerifiedMigrationBackup: Equatable {
    let migrationID: UUID
    let updatedAt: Date
    let settingsFile: WalletRecoveryVerifiedSourceFile
    let databaseFiles: [WalletRecoveryVerifiedSourceFile]
}

/// A bounded, read-only probe used before any signing or wallet mutation can
/// begin. The full storage migrator performs deeper Core Data verification at
/// startup; this probe also protects background and deep-link entry points
/// that might otherwise race startup routing.
enum WalletRecoveryMigrationJournalProbe {
    private final class VerificationBudget {
        private var remainingBytes: Int

        init(maximumBytes: Int) {
            remainingBytes = maximumBytes
        }

        func consume(_ byteCount: Int) -> Bool {
            guard
                byteCount > 0,
                byteCount <= remainingBytes
            else {
                return false
            }
            remainingBytes -= byteCount
            return true
        }
    }

    private struct ArtifactRecord: Decodable {
        let fileName: String
        let byteCount: Int
        let sha256: String
    }

    private struct Journal: Decodable {
        let migrationID: UUID
        let sourceVersion: String
        let destinationVersion: String
        let state: String
        let updatedAt: Date
        let failureReason: String?
        let safetyArtifacts: [ArtifactRecord]?
    }

    private static let maximumAttempts = 16
    private static let maximumNamespaceEntries = 64
    private static let maximumJournalBytes = 64 * 1_024
    private static let maximumManifestBytes = 4 * 1_024 * 1_024
    private static let maximumSettingsBytes = 16 * 1_024 * 1_024
    private static let maximumBackupManifestBytes = 64 * 1_024
    private static let maximumRetainedDatabaseFileBytes =
        512 * 1_024 * 1_024
    private static let maximumRetainedNamespaceBytes =
        2 * 1_024 * 1_024 * 1_024

    /// Returns only an independently re-hashed legacy-store snapshot. A
    /// pre-activation or failed migration may still contain the best recovery
    /// copy once every recorded artifact verifies; staging is never returned.
    /// A newest candidate whose artifacts no longer verify is corruption
    /// rather than permission to fall back silently.
    static func newestVerifiedLegacyStoreBackup(
        storeURL: URL,
        fileManager: FileManager = .default
    ) throws -> WalletRecoveryVerifiedMigrationBackup? {
        let safetyDirectory = storeURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                "WalletMigrationSafety",
                isDirectory: true
            )
        guard fileManager.fileExists(atPath: safetyDirectory.path) else {
            return nil
        }

        let directoryValues = try safetyDirectory.resourceValues(
            forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ]
        )
        guard
            directoryValues.isDirectory == true,
            directoryValues.isSymbolicLink != true
        else {
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }

        let entries = try fileManager.contentsOfDirectory(
            at: safetyDirectory,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ],
            options: []
        )
        guard
            entries.count <= maximumNamespaceEntries,
            entries.count <= maximumAttempts
        else {
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }

        let verificationBudget = VerificationBudget(
            maximumBytes: maximumRetainedNamespaceBytes
        )
        var candidates: [(attempt: URL, journal: Journal)] = []
        for attempt in entries {
            let values = try attempt.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ]
            )
            guard
                values.isDirectory == true,
                values.isSymbolicLink != true,
                UUID(uuidString: attempt.lastPathComponent) != nil
            else {
                throw WalletNetworkMigrationError.walletRecoveryRequired
            }

            let journal: Journal = try decode(
                Journal.self,
                at: attempt.appendingPathComponent("journal.json"),
                maximumBytes: maximumJournalBytes,
                verificationBudget: verificationBudget
            )
            guard
                journal.migrationID.uuidString ==
                    attempt.lastPathComponent,
                UserStorageVersion(rawValue: journal.sourceVersion) != nil,
                UserStorageVersion(
                    rawValue: journal.destinationVersion
                ) != nil,
                journal.updatedAt.timeIntervalSince1970.isFinite
            else {
                throw WalletNetworkMigrationError.walletRecoveryRequired
            }
            switch journal.state {
            case "inventoryVerified", "stagingVerified":
                guard journal.failureReason == nil else {
                    throw WalletNetworkMigrationError
                        .walletRecoveryRequired
                }
            case "activated":
                guard journal.failureReason == nil else {
                    throw WalletNetworkMigrationError
                        .walletRecoveryRequired
                }
            case "failed":
                guard journal.failureReason?.isEmpty == false else {
                    throw WalletNetworkMigrationError
                        .walletRecoveryRequired
                }
            default:
                throw WalletNetworkMigrationError.walletRecoveryRequired
            }
            if journal.safetyArtifacts != nil {
                candidates.append((attempt, journal))
            }
        }

        let newest = candidates.sorted { lhs, rhs in
            if lhs.journal.updatedAt != rhs.journal.updatedAt {
                return lhs.journal.updatedAt > rhs.journal.updatedAt
            }
            return lhs.attempt.lastPathComponent >
                rhs.attempt.lastPathComponent
        }.first
        guard let newest else {
            return nil
        }
        guard
            let verified = try verifiedSafetyBackupAttempt(
                newest.attempt,
                storeURL: storeURL,
                journal: newest.journal,
                fileManager: fileManager,
                requiresActivatedState: false,
                verificationBudget: verificationBudget
            )
        else {
            // Never conceal a tampered newest verified backup by exporting an
            // older snapshot or by switching to the live store.
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }
        return verified
    }

    static func hasUnresolvedMigration(
        storeURL: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let safetyDirectory = storeURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                "WalletMigrationSafety",
                isDirectory: true
            )
        guard fileManager.fileExists(atPath: safetyDirectory.path) else {
            return false
        }

        do {
            let directoryValues = try safetyDirectory.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ]
            )
            guard
                directoryValues.isDirectory == true,
                directoryValues.isSymbolicLink != true
            else {
                return true
            }

            let entries = try fileManager.contentsOfDirectory(
                at: safetyDirectory,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ],
                options: []
            )
            guard entries.count <= maximumNamespaceEntries else {
                return true
            }

            var attempts: [URL] = []
            for entry in entries {
                let values = try entry.resourceValues(
                    forKeys: [
                        .isDirectoryKey,
                        .isSymbolicLinkKey,
                    ]
                )
                guard values.isSymbolicLink != true else {
                    return true
                }
                guard
                    values.isDirectory == true,
                    UUID(uuidString: entry.lastPathComponent) != nil
                else {
                    // Hidden files, regular files, and non-attempt
                    // directories are all unexpected in this private
                    // namespace and therefore fail closed.
                    return true
                }
                attempts.append(entry)
            }
            guard attempts.count <= maximumAttempts else {
                return true
            }

            let verificationBudget = VerificationBudget(
                maximumBytes: maximumRetainedNamespaceBytes
            )
            return try attempts.contains { attempt in
                try !isVerifiedActivatedAttempt(
                    attempt,
                    storeURL: storeURL,
                    fileManager: fileManager,
                    verificationBudget: verificationBudget
                )
            }
        } catch {
            // An unreadable recovery namespace is never evidence that signing
            // or wallet mutation is safe.
            return true
        }
    }

    private static func isVerifiedActivatedAttempt(
        _ attempt: URL,
        storeURL: URL,
        fileManager: FileManager,
        verificationBudget: VerificationBudget
    ) throws -> Bool {
        guard
            try WalletMigrationSafetyNamespaceAdmission
                .isExactActivatedAttemptRoot(
                    at: attempt,
                    fileManager: fileManager
                )
        else {
            return false
        }
        let journalURL = attempt.appendingPathComponent("journal.json")
        let journal: Journal = try decode(
            Journal.self,
            at: journalURL,
            maximumBytes: maximumJournalBytes,
            verificationBudget: verificationBudget
        )
        return try verifiedSafetyBackupAttempt(
            attempt,
            storeURL: storeURL,
            journal: journal,
            fileManager: fileManager,
            requiresActivatedState: true,
            verificationBudget: verificationBudget
        ) != nil
    }

    private static func verifiedSafetyBackupAttempt(
        _ attempt: URL,
        storeURL: URL,
        journal: Journal,
        fileManager: FileManager = .default,
        requiresActivatedState: Bool,
        verificationBudget: VerificationBudget
    ) throws -> WalletRecoveryVerifiedMigrationBackup? {
        guard
            journal.migrationID.uuidString == attempt.lastPathComponent,
            UserStorageVersion(rawValue: journal.sourceVersion) != nil,
            UserStorageVersion(rawValue: journal.destinationVersion) != nil,
            journal.updatedAt.timeIntervalSince1970.isFinite,
            let artifacts = journal.safetyArtifacts,
            artifacts.count == 3,
            Set(artifacts.map(\.fileName)).count == artifacts.count
        else {
            return nil
        }
        if requiresActivatedState {
            guard
                journal.state == "activated",
                journal.failureReason == nil
            else {
                return nil
            }
        }

        let legacyDirectory = attempt.appendingPathComponent(
            "legacy-store",
            isDirectory: true
        )
        let legacyValues = try legacyDirectory.resourceValues(
            forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ]
        )
        guard
            legacyValues.isDirectory == true,
            legacyValues.isSymbolicLink != true
        else {
            return nil
        }

        let expectedArtifacts: [String: (URL, Int)] = [
            "account-manifest.json": (
                attempt.appendingPathComponent(
                    "account-manifest.json"
                ),
                maximumManifestBytes
            ),
            "settings-backup.plist": (
                attempt.appendingPathComponent(
                    "settings-backup.plist"
                ),
                maximumSettingsBytes
            ),
            "backup-manifest.json": (
                legacyDirectory.appendingPathComponent(
                    "backup-manifest.json"
                ),
                maximumBackupManifestBytes
            ),
        ]
        guard Set(artifacts.map(\.fileName)) == Set(expectedArtifacts.keys) else {
            return nil
        }
        for artifact in artifacts {
            guard
                let expected = expectedArtifacts[artifact.fileName],
                try record(
                    artifact,
                    matches: expected.0,
                    maximumBytes: expected.1,
                    verificationBudget: verificationBudget
                )
            else {
                return nil
            }
        }

        let backupManifestURL = legacyDirectory.appendingPathComponent(
            "backup-manifest.json"
        )
        let backupRecords: [ArtifactRecord] = try decode(
            [ArtifactRecord].self,
            at: backupManifestURL,
            maximumBytes: maximumBackupManifestBytes,
            verificationBudget: verificationBudget
        )
        let databaseName = storeURL.lastPathComponent
        let allowedDatabaseFiles = Set([
            databaseName,
            "\(databaseName)-wal",
            "\(databaseName)-shm",
        ])
        guard
            (1 ... 3).contains(backupRecords.count),
            Set(backupRecords.map(\.fileName)).count ==
                backupRecords.count,
            Set(backupRecords.map(\.fileName))
                .isSubset(of: allowedDatabaseFiles),
            backupRecords.contains(where: {
                $0.fileName == databaseName
            })
        else {
            return nil
        }
        for record in backupRecords {
            guard
                try self.record(
                    record,
                    matches: legacyDirectory.appendingPathComponent(
                        record.fileName
                    ),
                    maximumBytes:
                        maximumRetainedDatabaseFileBytes,
                    verificationBudget: verificationBudget
                )
            else {
                return nil
            }
        }

        let expectedLegacyEntries = Set(
            backupRecords.map(\.fileName)
        ).union(["backup-manifest.json"])
        // The gate's check sweeps the helper files of an interrupted write
        // of backup-manifest.json before it compares the entries. The export
        // below only reads: it lists the directory as it is.
        let legacyEntries = requiresActivatedState
            ? try DurableFileWriter.contentsIgnoringLeftovers(
                of: legacyDirectory,
                fileManager: fileManager,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
            : try fileManager.contentsOfDirectory(
                at: legacyDirectory,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ],
                options: []
            )
        let retainedLegacyEntryNames = Set(
            legacyEntries.map(\.lastPathComponent)
        )
        let excludedRecoveryEvidence = retainedLegacyEntryNames.subtracting(
            expectedLegacyEntries
        )
        guard
            expectedLegacyEntries.isSubset(of: allowedDatabaseFiles.union([
                "backup-manifest.json",
            ])),
            expectedLegacyEntries.isSubset(of: retainedLegacyEntryNames),
            legacyEntries.count <= expectedLegacyEntries.count + 16
        else {
            return nil
        }
        if requiresActivatedState {
            guard excludedRecoveryEvidence.isEmpty else {
                return nil
            }
        } else {
            // Recovery export uses only the independently hashed canonical
            // backup files. Helper files of an interrupted DurableFileWriter
            // write are left untouched and excluded. Arbitrary unexpected
            // entries still fail.
            guard excludedRecoveryEvidence.allSatisfy({
                $0.hasPrefix(".durable-")
            }) else {
                return nil
            }
        }
        for entry in legacyEntries {
            guard try WalletMigrationSafetyNamespaceAdmission
                .isRegularFileNoFollow(at: entry)
            else {
                return nil
            }
        }

        guard let settingsArtifact = artifacts.first(where: {
            $0.fileName == "settings-backup.plist"
        }) else {
            return nil
        }
        let settingsURL = attempt.appendingPathComponent(
            "settings-backup.plist"
        )
        let databaseFiles = backupRecords
            .sorted { $0.fileName < $1.fileName }
            .map {
                WalletRecoveryVerifiedSourceFile(
                    url: legacyDirectory.appendingPathComponent(
                        $0.fileName
                    ),
                    fileName: $0.fileName,
                    byteCount: $0.byteCount,
                    sha256: $0.sha256
                )
            }
        return WalletRecoveryVerifiedMigrationBackup(
            migrationID: journal.migrationID,
            updatedAt: journal.updatedAt,
            settingsFile: WalletRecoveryVerifiedSourceFile(
                url: settingsURL,
                fileName: settingsArtifact.fileName,
                byteCount: settingsArtifact.byteCount,
                sha256: settingsArtifact.sha256
            ),
            databaseFiles: databaseFiles
        )
    }

    private static func record(
        _ record: ArtifactRecord,
        matches url: URL,
        maximumBytes: Int,
        verificationBudget: VerificationBudget
    ) throws -> Bool {
        guard
            record.fileName ==
                (record.fileName as NSString).lastPathComponent,
            record.byteCount > 0,
            record.byteCount <= maximumBytes,
            verificationBudget.consume(record.byteCount),
            isLowercaseSHA256(record.sha256)
        else {
            return false
        }
        let values = try url.resourceValues(
            forKeys: [
                .fileSizeKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ]
        )
        guard
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            values.fileSize == record.byteCount
        else {
            return false
        }
        return try sha256File(
            at: url,
            expectedByteCount: record.byteCount
        ) == record.sha256
    }

    private static func decode<T: Decodable>(
        _ type: T.Type,
        at url: URL,
        maximumBytes: Int,
        verificationBudget: VerificationBudget
    ) throws -> T {
        let values = try url.resourceValues(
            forKeys: [
                .fileSizeKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ]
        )
        guard
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            let byteCount = values.fileSize,
            byteCount > 0,
            byteCount <= maximumBytes,
            verificationBudget.consume(byteCount)
        else {
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }
        let data = try Data(contentsOf: url)
        guard
            data.count == byteCount,
            data.count <= maximumBytes
        else {
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    private static func sha256File(
        at url: URL,
        expectedByteCount: Int
    ) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var consumedBytes = 0
        while true {
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            guard !data.isEmpty else {
                break
            }
            consumedBytes += data.count
            guard consumedBytes <= expectedByteCount else {
                throw WalletNetworkMigrationError
                    .walletRecoveryRequired
            }
            hasher.update(data: data)
        }
        guard consumedBytes == expectedByteCount else {
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }
        return Data(hasher.finalize())
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func isLowercaseSHA256(_ value: String) -> Bool {
        value.count == 64 &&
            value.unicodeScalars.allSatisfy {
                (48 ... 57).contains($0.value) ||
                    (97 ... 102).contains($0.value)
            }
    }
}

/// Process-wide capability boundary for signing and wallet lifecycle writes.
/// It never clears recovery state and never mutates wallet material. Any
/// unreadable or unfinished journal latches the existing recovery route.
final class WalletRecoveryCapabilityGate: @unchecked Sendable {
    static let shared = WalletRecoveryCapabilityGate(
        settings: SettingsManager.shared,
        unresolvedMigrationJournal: {
            WalletRecoveryMigrationJournalProbe
                .hasUnresolvedMigration(
                    storeURL: UserStorageParams.storageURL
                )
        },
        unresolvedWalletCommitJournal: {
            try !WalletAccountCommitJournalStore()
                .unresolved()
                .isEmpty
        }
    )

    private let settings: SettingsManagerProtocol
    private let unresolvedMigrationJournal: () -> Bool
    private let unresolvedWalletCommitJournal: () throws -> Bool
    private let credentialRepairPending: () throws -> Bool
    private let stateLock = NSLock()
    private var didVerifyMigrationNamespace = false
    private let migrationRecoveryMarker: WalletMigrationRecoveryMarker?
    private let legacyAccountRecoveryMarker: WalletMigrationRecoveryMarker?
    private let startupVerificationMarker: WalletMigrationRecoveryMarker?
    private var addOnlyPreservationCheck: (() throws -> Void)?

    /// Private to the add-only downgrade-preservation operation. Its marker
    /// remains set and ordinary signing/authentication gates remain blocked.
    static func forAddOnlyPreservation(settings: SettingsManagerProtocol,
                                       marker: WalletMigrationRecoveryMarker) -> WalletRecoveryCapabilityGate {
        let gate = WalletRecoveryCapabilityGate(settings: settings,
            unresolvedMigrationJournal: { false }, unresolvedWalletCommitJournal: { false })
        gate.addOnlyPreservationCheck = {
            guard marker.required, WalletMigrationRecoveryMarker.capture(settings) == marker else {
                throw WalletNetworkMigrationError.walletRecoveryRequired
            }
        }
        return gate
    }

    /// Private to the automatic database repair at startup: it proves that
    /// retained keys match account addresses while a marker may still be set.
    /// Proof only: this gate is never handed to anything that writes wallet
    /// material, and the ordinary gates stay as they are until the repair ends.
    static func forStartupSelfRepairProof(settings: SettingsManagerProtocol) -> WalletRecoveryCapabilityGate {
        let gate = WalletRecoveryCapabilityGate(settings: settings,
            unresolvedMigrationJournal: { false }, unresolvedWalletCommitJournal: { false },
            credentialRepairPending: { false })
        gate.addOnlyPreservationCheck = {}
        return gate
    }

    init(
        settings: SettingsManagerProtocol,
        unresolvedMigrationJournal: @escaping () -> Bool,
        unresolvedWalletCommitJournal: @escaping () throws -> Bool,
        migrationRecoveryMarker: WalletMigrationRecoveryMarker? = nil,
        legacyAccountRecoveryMarker: WalletMigrationRecoveryMarker? = nil,
        startupVerificationMarker: WalletMigrationRecoveryMarker? = nil,
        credentialRepairPending: @escaping () throws -> Bool = {
            try Keychain().checkKey(for: WalletCredentialRepair.pendingTag)
        }
    ) {
        self.settings = settings
        self.unresolvedMigrationJournal = unresolvedMigrationJournal
        self.unresolvedWalletCommitJournal =
            unresolvedWalletCommitJournal
        self.migrationRecoveryMarker = migrationRecoveryMarker
        self.legacyAccountRecoveryMarker = legacyAccountRecoveryMarker
        self.startupVerificationMarker = startupVerificationMarker
        self.credentialRepairPending = credentialRepairPending
    }

    func requireMutableWalletAccess() throws {
        try requireMutableWalletAccess(allowPendingCredentialRepair: false)
    }

    /// A repair may resume its own durable intent, but never bypass another
    /// migration or account transaction that is still using the same storage.
    func requireCredentialRepairAccess() throws {
        try requireMutableWalletAccess(allowPendingCredentialRepair: true)
    }

    private func requireMutableWalletAccess(allowPendingCredentialRepair: Bool) throws {
        try requireAuthorizedLifecycleContinuation()
        guard try allowPendingCredentialRepair || !credentialRepairPending() else {
            throw WalletCredentialRepair.Failure.persistenceFailed
        }

        stateLock.lock()
        let shouldVerifyMigration = !didVerifyMigrationNamespace
        stateLock.unlock()
        if shouldVerifyMigration {
            guard !unresolvedMigrationJournal() else {
                throw latchRecovery(
                    "An unfinished or unverifiable wallet database migration blocks signing and wallet changes."
                )
            }
            stateLock.lock()
            didVerifyMigrationNamespace = true
            stateLock.unlock()
        }

        let hasUnresolvedCommit: Bool
        do {
            hasUnresolvedCommit =
                try unresolvedWalletCommitJournal()
        } catch {
            throw latchRecovery(
                "The wallet account commit journal could not be verified. Existing wallet material was preserved."
            )
        }
        guard !hasUnresolvedCommit else {
            throw latchRecovery(
                "An unfinished wallet account commit blocks signing and wallet changes. Existing wallet material was preserved."
            )
        }

        // Close the race with another integrity check latching recovery while
        // the bounded journal probes above were running.
        try requireAuthorizedLifecycleContinuation()
        guard try allowPendingCredentialRepair || !credentialRepairPending() else {
            throw WalletCredentialRepair.Failure.persistenceFailed
        }
    }

    /// Recheck used only after a lifecycle lease was fully recovery-gated
    /// before the operation began. It intentionally ignores that operation's
    /// own expected in-flight commit journal, but a sticky recovery marker
    /// still aborts the next write phase.
    func requireAuthorizedLifecycleContinuation() throws {
        if let addOnlyPreservationCheck { try addOnlyPreservationCheck(); return }
        if let startupVerificationMarker {
            try startupVerificationMarker.requireUnchangedForStartupVerification(settings)
            return
        }
        if let legacyAccountRecoveryMarker {
            try legacyAccountRecoveryMarker.requireUnchangedForLegacyAccountRecovery(settings)
            return
        }
        if let migrationRecoveryMarker {
            // A private startup verifier may read/prove the exact interrupted
            // attempt while its marker continues to block all ordinary gates.
            try migrationRecoveryMarker.requireUnchanged(settings)
            return
        }
        guard !settings.walletMigrationRecoveryRequired else {
            throw WalletNetworkMigrationError.walletRecoveryRequired
        }
    }

    func requireLegacyAccountRecoveryVerification(pending: Bool = false) throws {
        guard let legacyAccountRecoveryMarker,
              !pending || legacyAccountRecoveryMarker.required
        else { throw WalletNetworkMigrationError.walletRecoveryRequired }
        if let startupVerificationMarker {
            guard legacyAccountRecoveryMarker == startupVerificationMarker else {
                throw WalletNetworkMigrationError.walletRecoveryRequired
            }
            try startupVerificationMarker.requireUnchangedForStartupVerification(settings)
        } else {
            try legacyAccountRecoveryMarker.requireUnchangedForLegacyAccountRecovery(settings)
        }
    }

    /// A terminal journal write may have reached durable storage even when
    /// its verification read reports an error. Latch recovery immediately;
    /// a later successful read is not proof that the multi-store commit was
    /// observed as successful by its caller.
    func latchRecoveryAfterAmbiguousWalletCommit() {
        _ = latchRecovery(
            "A terminal wallet account commit could not be verified. Existing wallet material was preserved."
        )
    }

    private func latchRecovery(
        _ reason: String
    ) -> WalletNetworkMigrationError {
        settings.setWalletMigrationRecovery(reason: reason, preservingExistingReason: true)
        return .walletRecoveryRequired
    }
}

/// A process-wide lease spanning wallet lifecycle changes across Keychain,
/// Core Data, selected-account settings, and the copy-on-write network model.
/// Unlike an NSLock, a lease can safely be released by an asynchronous
/// completion running on a different thread.
final class WalletLifecycleLease: @unchecked Sendable {
    fileprivate let token: UUID
    private weak var coordinator: WalletLifecycleCoordinator?
    private let stateLock = NSLock()
    private var isReleased = false
    private var releaseRequested = false
    private var borrowCount = 0

    fileprivate init(
        token: UUID,
        coordinator: WalletLifecycleCoordinator
    ) {
        self.token = token
        self.coordinator = coordinator
    }

    func release() {
        stateLock.lock()
        guard !isReleased, !releaseRequested else {
            stateLock.unlock()
            return
        }
        if borrowCount > 0 {
            releaseRequested = true
            stateLock.unlock()
            return
        }
        isReleased = true
        let retainedCoordinator = coordinator
        stateLock.unlock()
        retainedCoordinator?.release(token: token)
    }

    fileprivate func withBorrow<T>(
        _ body: () throws -> T
    ) throws -> T {
        stateLock.lock()
        guard !isReleased, !releaseRequested else {
            stateLock.unlock()
            throw WalletNetworkMigrationError.lifecycleMutationBusy
        }
        borrowCount += 1
        stateLock.unlock()
        defer { finishBorrow() }
        return try body()
    }

    private func finishBorrow() {
        var retainedCoordinator: WalletLifecycleCoordinator?
        stateLock.lock()
        borrowCount -= 1
        if borrowCount == 0, releaseRequested, !isReleased {
            isReleased = true
            retainedCoordinator = coordinator
        }
        stateLock.unlock()
        retainedCoordinator?.release(token: token)
    }

    deinit {
        release()
    }
}

final class WalletLifecycleCoordinator: @unchecked Sendable {
    private final class SyncWaiter {
        let semaphore = DispatchSemaphore(value: 0)
        var lease: WalletLifecycleLease?
    }

    private enum Waiter {
        case synchronous(SyncWaiter)
        case asynchronous(
            CheckedContinuation<WalletLifecycleLease, Never>
        )
    }

    static let shared = WalletLifecycleCoordinator()

    private let recoveryGate: WalletRecoveryCapabilityGate
    private let stateLock = NSLock()
    private var activeToken: UUID?
    private var waiters: [Waiter] = []
    private let acquisitionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "co.jp.soramitsu.sora.wallet-lifecycle-acquisition"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(
        recoveryGate: WalletRecoveryCapabilityGate = .shared
    ) {
        self.recoveryGate = recoveryGate
    }

    /// Raw blocking acquisition is private to lifecycle coordination. Public
    /// signing and mutation entry points must pass the recovery capability
    /// gate before obtaining or using a lease.
    func acquire() -> WalletLifecycleLease {
        let waiter = SyncWaiter()
        stateLock.lock()
        if activeToken == nil, waiters.isEmpty {
            let token = UUID()
            activeToken = token
            stateLock.unlock()
            return WalletLifecycleLease(token: token, coordinator: self)
        }
        waiters.append(.synchronous(waiter))
        stateLock.unlock()
        waiter.semaphore.wait()
        return waiter.lease!
    }

    func tryAcquire() -> WalletLifecycleLease? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard activeToken == nil, waiters.isEmpty else {
            return nil
        }
        let token = UUID()
        activeToken = token
        return WalletLifecycleLease(token: token, coordinator: self)
    }

    func tryAcquireForMutableWalletAccess() throws
        -> WalletLifecycleLease?
    {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        guard let lease = tryAcquire() else {
            return nil
        }
        do {
            try recoveryGate
                .requireMutableWalletAccess()
            return lease
        } catch {
            lease.release()
            throw error
        }
    }

    /// Swift-concurrency callers must not block a cooperative executor while
    /// an account import, selection, or explicit removal owns the lease.
    func acquireAsync() async -> WalletLifecycleLease {
        await withCheckedContinuation { continuation in
            stateLock.lock()
            guard activeToken != nil || !waiters.isEmpty else {
                let token = UUID()
                activeToken = token
                stateLock.unlock()
                continuation.resume(
                    returning: WalletLifecycleLease(
                        token: token,
                        coordinator: self
                    )
                )
                return
            }
            waiters.append(.asynchronous(continuation))
            stateLock.unlock()
        }
    }

    func acquireForMutableWalletAccessAsync() async throws
        -> WalletLifecycleLease
    {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        let lease = await acquireAsync()
        do {
            try Task.checkCancellation()
            try recoveryGate
                .requireMutableWalletAccess()
            return lease
        } catch {
            lease.release()
            throw error
        }
    }

    func makeAcquireOperation(
        using suppliedLease: WalletLifecycleLease? = nil
    ) -> BaseOperation<WalletLifecycleLease> {
        if let suppliedLease {
            return ClosureOperation {
                try self.recoveryGate
                    .requireAuthorizedLifecycleContinuation()
                return try self.withExclusiveAccess(using: suppliedLease) {
                    suppliedLease
                }
            }
        }
        return WalletLifecycleAcquireOperation(coordinator: self)
    }

    /// Owned acquisition operations run on a dedicated serial queue. They
    /// therefore cannot occupy every worker needed by the current lease
    /// holder's dependent Core Data operations.
    func enqueueOwnedAcquireOperation(
        _ operation: BaseOperation<WalletLifecycleLease>
    ) {
        acquisitionQueue.addOperation(operation)
    }

    func withExclusiveAccess<T>(
        using suppliedLease: WalletLifecycleLease? = nil,
        _ body: () throws -> T
    ) throws -> T {
        let lease: WalletLifecycleLease
        let ownsLease: Bool
        if let suppliedLease {
            return try suppliedLease.withBorrow {
                guard isActive(suppliedLease) else {
                    throw WalletNetworkMigrationError.lifecycleMutationBusy
                }
                try recoveryGate
                    .requireAuthorizedLifecycleContinuation()
                return try body()
            }
        } else {
            try recoveryGate
                .requireAuthorizedLifecycleContinuation()
            lease = acquire()
            ownsLease = true
        }
        defer {
            if ownsLease {
                lease.release()
            }
        }
        try recoveryGate
            .requireMutableWalletAccess()
        return try body()
    }

    fileprivate func release(token: UUID) {
        var resumedWaiter: Waiter?
        var resumedLease: WalletLifecycleLease?
        stateLock.lock()
        guard activeToken == token else {
            stateLock.unlock()
            return
        }
        if waiters.isEmpty {
            activeToken = nil
        } else {
            let nextToken = UUID()
            activeToken = nextToken
            resumedWaiter = waiters.removeFirst()
            resumedLease = WalletLifecycleLease(
                token: nextToken,
                coordinator: self
            )
        }
        stateLock.unlock()
        guard let resumedWaiter, let resumedLease else {
            return
        }
        switch resumedWaiter {
        case let .synchronous(waiter):
            waiter.lease = resumedLease
            waiter.semaphore.signal()
        case let .asynchronous(continuation):
            continuation.resume(returning: resumedLease)
        }
    }

    private func isActive(_ lease: WalletLifecycleLease) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeToken == lease.token
    }
}

private final class WalletLifecycleAcquireOperation:
    PIAsyncOperation<WalletLifecycleLease>,
    @unchecked Sendable
{
    private let coordinator: WalletLifecycleCoordinator

    init(coordinator: WalletLifecycleCoordinator) {
        self.coordinator = coordinator
    }

    override func execute() async throws -> WalletLifecycleLease {
        let lease =
            try await coordinator
                .acquireForMutableWalletAccessAsync()
        do {
            try Task.checkCancellation()
            return lease
        } catch {
            lease.release()
            throw error
        }
    }
}

struct NexusDerivedAccount: Equatable {
    let derivationPath: String
    var privateKey: Data
    var chainCode: Data
    let publicKey: Data
    let address: String

    mutating func wipe() {
        privateKey.resetBytes(in: privateKey.startIndex ..< privateKey.endIndex)
        chainCode.resetBytes(in: chainCode.startIndex ..< chainCode.endIndex)
    }
}

/// BIP-39 seed + SLIP-0010 hardened derivation used by Minamoto and Taira.
/// Private keys are returned only to the immediate signing/migration caller
/// and are never persisted in the network model or logs.
enum NexusKeyDerivation {
    private static let ed25519SeedKey = Data("ed25519 seed".utf8)
    private static let hardenedOffset: UInt32 = 0x8000_0000
    private static let maxChildIndex: UInt32 = 0x7FFF_FFFF

    static func derive(
        mnemonic: String,
        passphrase: String = "",
        configuration: NexusNetworkConfiguration,
        algorithm: NexusKeyAlgorithm = .ed25519
    ) throws -> NexusDerivedAccount {
        try derive(
            mnemonic: mnemonic,
            passphrase: passphrase,
            profile: configuration.derivationProfile,
            algorithm: algorithm
        )
    }

    static func derive(
        mnemonic: String,
        passphrase: String = "",
        profile: NexusDerivationProfile,
        algorithm: NexusKeyAlgorithm = .ed25519
    ) throws -> NexusDerivedAccount {
        let words = mnemonic
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard WalletMnemonicWordPolicy.isUserImportWordCount(words.count) else {
            throw WalletNetworkMigrationError.invalidMnemonic
        }
        do {
            _ = try IRMnemonicCreator(language: .english)
                .mnemonic(fromList: words.joined(separator: " "))
        } catch {
            throw WalletNetworkMigrationError.invalidMnemonic
        }

        var normalizedMnemonic = words
            .joined(separator: " ")
            .decomposedStringWithCompatibilityMapping
        defer {
            normalizedMnemonic.removeAll(keepingCapacity: false)
        }
        var normalizedSalt = "mnemonic\(passphrase)"
            .decomposedStringWithCompatibilityMapping
        defer {
            normalizedSalt.removeAll(keepingCapacity: false)
        }
        var passwordData = Data(normalizedMnemonic.utf8)
        defer {
            passwordData.resetBytes(
                in: passwordData.startIndex ..< passwordData.endIndex
            )
        }
        var saltData = Data(normalizedSalt.utf8)
        defer {
            saltData.resetBytes(
                in: saltData.startIndex ..< saltData.endIndex
            )
        }
        var seed = try pbkdf2(
            password: passwordData,
            salt: saltData
        )
        defer {
            seed.resetBytes(in: seed.startIndex ..< seed.endIndex)
        }
        let path = algorithm.path(in: profile)
        let components = try parse(path)

        var digest = hmacSha512(key: ed25519SeedKey, data: seed)
        defer {
            digest.resetBytes(in: digest.startIndex ..< digest.endIndex)
        }
        var privateKey = Data(digest.prefix(32))
        var chainCode = Data(digest.suffix(32))
        defer {
            privateKey.resetBytes(
                in: privateKey.startIndex ..< privateKey.endIndex
            )
            chainCode.resetBytes(
                in: chainCode.startIndex ..< chainCode.endIndex
            )
        }
        for component in components {
            var payload = Data([0])
            defer {
                payload.resetBytes(
                    in: payload.startIndex ..< payload.endIndex
                )
            }
            payload.append(privateKey)
            var index = (component | hardenedOffset).bigEndian
            withUnsafeBytes(of: &index) { payload.append(contentsOf: $0) }
            let nextDigest = hmacSha512(
                key: chainCode,
                data: payload
            )
            digest.resetBytes(
                in: digest.startIndex ..< digest.endIndex
            )
            privateKey.resetBytes(
                in: privateKey.startIndex ..< privateKey.endIndex
            )
            chainCode.resetBytes(
                in: chainCode.startIndex ..< chainCode.endIndex
            )
            digest = nextDigest
            privateKey = Data(digest.prefix(32))
            chainCode = Data(digest.suffix(32))
        }

        var signingSeed = try algorithm.signingSeed(from: privateKey)
        defer { signingSeed.resetBytes(in: signingSeed.startIndex ..< signingSeed.endIndex) }
        let publicKey = try algorithm.publicKey(seed: signingSeed)
        let address = try IrohaAddressCodec.encode(
            publicKey: publicKey,
            chainDiscriminant: profile.i105Discriminant
        )

        return NexusDerivedAccount(
            derivationPath: path,
            privateKey: signingSeed,
            chainCode: chainCode,
            publicKey: publicKey,
            address: address
        )
    }

    private static func parse(_ path: String) throws -> [UInt32] {
        guard path.hasPrefix("m/") else {
            throw WalletNetworkMigrationError.invalidDerivationPath
        }
        return try path.dropFirst(2)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { part in
                guard part.hasSuffix("'") else {
                    throw WalletNetworkMigrationError.nonHardenedDerivationComponent
                }
                guard
                    let value = UInt32(part.dropLast()),
                    value <= maxChildIndex
                else {
                    throw WalletNetworkMigrationError.invalidDerivationIndex
                }
                return value
            }
    }

    private static func pbkdf2(password: Data, salt: Data) throws -> Data {
        var output = [UInt8](repeating: 0, count: 64)
        defer {
            for index in output.indices {
                output[index] = 0
            }
        }
        let status: Int32 = password.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                guard
                    let passwordBase = passwordBuffer.bindMemory(to: Int8.self).baseAddress,
                    let saltBase = saltBuffer.bindMemory(to: UInt8.self).baseAddress
                else {
                    return Int32(kCCParamError)
                }
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBase,
                    password.count,
                    saltBase,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                    2048,
                    &output,
                    output.count
                )
            }
        }
        guard status == kCCSuccess else {
            throw WalletNetworkMigrationError.keyDerivationFailed
        }
        return Data(output)
    }

    private static func hmacSha512(key: Data, data: Data) -> Data {
        var output = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
        defer {
            for index in output.indices {
                output[index] = 0
            }
        }
        key.withUnsafeBytes { keyBuffer in
            data.withUnsafeBytes { dataBuffer in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA512),
                    keyBuffer.baseAddress,
                    key.count,
                    dataBuffer.baseAddress,
                    data.count,
                    &output
                )
            }
        }
        return Data(output)
    }
}

/// Switch only the active address. Reprove both children with the wallet's
/// existing entropy before replacing one public row. No new secret is saved.
struct NexusKeyChange {
    let store: WalletNetworkStore
    let keystore: KeystoreProtocol
    let journal: () async throws -> [NexusPendingTransaction]
    var lifecycle: WalletLifecycleCoordinator = .shared
    var admission = TairaKeyAdmission()

    func apply(_ algorithm: NexusKeyAlgorithm, to account: NetworkAccount,
               matching preview: NetworkAccount) async throws -> NetworkAccount {
        try await derive(algorithm, for: account, expected: preview)
    }

    func preview(_ algorithm: NexusKeyAlgorithm, for account: NetworkAccount) async throws -> NetworkAccount {
        try await derive(algorithm, for: account, expected: nil)
    }

    private func derive(_ algorithm: NexusKeyAlgorithm, for account: NetworkAccount,
                        expected: NetworkAccount?) async throws -> NetworkAccount {
        guard let previous = account.nexusAlgorithm, previous != algorithm,
              let profile = NexusDerivationProfile.persisted(networkId: account.networkId)
        else { throw NexusKeyChangeError.unavailable }
        guard previous.isSupported, algorithm.isSupported else { throw NexusKeyChangeError.unsupported }
        // Both the initial address review and the later confirmation require
        // current admission. Never hold a wallet lease during policy discovery.
        if account.networkId == .taira { try await admission.require(algorithm) }

        let lease = try await lifecycle.acquireForMutableWalletAccessAsync()
        defer { lease.release() }
        guard let current = try store.load(), current.selectedWalletId == account.walletId,
              current.accounts.contains(account),
              current.wallets.contains(where: { $0.id == account.walletId && $0.secretSource.supportsNexusDerivation })
        else { throw NexusKeyChangeError.unavailable }
        if expected != nil && account.networkId == .taira {
            let pending = try await journal()
            guard !pending.contains(where: {
                $0.walletId == account.walletId && $0.networkId == account.networkId && !$0.state.isTerminal &&
                    !$0.isClosedTestnetHistory
            }) else { throw NexusKeyChangeError.pending }
        }

        try Task.checkCancellation()
        guard var entropy = try keystore.fetchEntropyForAddress(account.walletId) else {
            throw NexusKeyChangeError.unavailable
        }
        defer { entropy.resetBytes(in: entropy.startIndex ..< entropy.endIndex) }
        var phrase = try IRMnemonicCreator(language: .english).mnemonic(fromEntropy: entropy).toString()
        defer { phrase.removeAll(keepingCapacity: false) }
        func derive(_ choice: NexusKeyAlgorithm) throws -> NetworkAccount {
            var child = try NexusKeyDerivation.derive(mnemonic: phrase, profile: profile, algorithm: choice)
            defer { child.wipe() }
            return NetworkAccount(walletId: account.walletId, networkId: account.networkId,
                                  derivationVersion: choice.derivationVersion,
                                  publicKey: child.publicKey, address: child.address)
        }
        guard try derive(previous) == account else { throw NexusKeyChangeError.unavailable }
        let next = try derive(algorithm)
        try Task.checkCancellation()
        if let expected {
            guard next == expected else { throw NexusKeyChangeError.unavailable }
            try store.activateNexusKey(next, replacing: account, expected: current)
        }
        return next
    }
}

/// Copy-on-write local store. Each snapshot remains immutable. Activation is
/// a small atomic pointer write performed only after decoding and equality
/// checks pass, so an interrupted upgrade continues to use the old snapshot.
///
/// An activation is three steps: write the new snapshot file, write the
/// pointer, prune old snapshots. A process that dies between two steps leaves
/// one of these states, and every later read completes it instead of failing:
/// - hidden helper files of the file writer: swept, never read;
/// - one snapshot more than the retained count (died before pruning): read
///   as it is, and the oldest surplus snapshot is pruned;
/// - a first snapshot without a pointer (died before the first pointer
///   write): the pointer is written for that snapshot once it decodes and
///   validates, exactly as the interrupted activation was about to do.
/// Anything else that is unexpected (another file name, a snapshot that does
/// not decode, a pointer whose digest does not match) still fails closed.
final class WalletNetworkStore {
    struct LegacyFirstSnapshotEvidence {
        fileprivate let fileName: String
        fileprivate let data: Data
        let snapshot: WalletNetworkSnapshot
    }

    private struct ActivePointer: Codable {
        let schemaVersion: Int
        let fileName: String
        let sha256: String
    }

    private struct NamespaceContents {
        let pointerURL: URL?
        let snapshotURLs: [URL]
    }

    private let directoryURL: URL
    private let fileManager: FileManager
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let admissionPolicy: NexusNetworkAdmissionPolicy
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private static let retainedSnapshotCount = 8
    private static let maximumPointerBytes = 4 * 1_024
    private static let maximumSnapshotBytes = 4 * 1_024 * 1_024
    private static let maximumNamespaceEntries =
        retainedSnapshotCount + 2
    private static let maximumNamespaceBytes =
        maximumPointerBytes +
        ((retainedSnapshotCount + 1) * maximumSnapshotBytes)
    private static let maximumWalletCount = 4_096
    /// Store instances are short-lived throughout the app. The lock must be
    /// process-wide or two instances could race the active pointer.
    private static let lock = NSLock()

    init(
        fileManager: FileManager = .default,
        baseURL: URL? = nil,
        recoveryGate: WalletRecoveryCapabilityGate = .shared,
        admissionPolicy: NexusNetworkAdmissionPolicy = .current
    ) throws {
        self.fileManager = fileManager
        self.recoveryGate = recoveryGate
        self.admissionPolicy = admissionPolicy
        let applicationSupport: URL
        if let baseURL {
            applicationSupport = baseURL
        } else {
            applicationSupport = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }
        directoryURL = applicationSupport
            .appendingPathComponent("SORA", isDirectory: true)
            .appendingPathComponent("WalletNetworks", isDirectory: true)
        encoder = JSONEncoder()
        decoder = JSONDecoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        try validateDirectory()
    }

    func load() throws -> WalletNetworkSnapshot? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try loadUnlocked()
    }

    /// Only the private legacy-account verifier may inspect a first snapshot
    /// whose durable write completed before its initial active pointer.
    func loadForLegacyFirstActivationRecovery() throws
        -> (active: WalletNetworkSnapshot?, staged: LegacyFirstSnapshotEvidence?) {
        try recoveryGate.requireLegacyAccountRecoveryVerification()
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let namespace = try validatedNamespaceUnlocked()
        if namespace.pointerURL != nil || namespace.snapshotURLs.isEmpty {
            return (try loadUnlocked(), nil)
        }
        guard namespace.snapshotURLs.count == 1, let url = namespace.snapshotURLs.first else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let data = try readBoundedData(at: url, maximumBytes: Self.maximumSnapshotBytes)
        let snapshot = try decoder.decode(WalletNetworkSnapshot.self, from: data)
        try validate(snapshot)
        return (nil, LegacyFirstSnapshotEvidence(fileName: url.lastPathComponent, data: data, snapshot: snapshot))
    }

    /// Recovery preserves the exact retained network identities, including
    /// SORA2-only snapshots for 15/18/21-word wallets.
    func verifyLegacyRecoverySnapshot(
        _ retained: WalletNetworkSnapshot, expected: WalletNetworkSnapshot
    ) throws {
        try recoveryGate.requireLegacyAccountRecoveryVerification()
        try verifyLegacyRecoverySnapshotContents(retained, expected: expected)
    }

    private func verifyLegacyRecoverySnapshotContents(
        _ retained: WalletNetworkSnapshot, expected: WalletNetworkSnapshot
    ) throws {
        try validate(retained)
        try validate(expected)
        guard retained.schemaVersion == expected.schemaVersion,
              retained.selectedWalletId == expected.selectedWalletId,
              retained.wallets == expected.wallets else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        // Missing legacy metadata is unknown. If both sides know the
        // algorithm, they must agree without changing NetworkAccount identity.
        if let retainedTypes = retained.soraCryptoTypes,
           let expectedTypes = expected.soraCryptoTypes,
           retainedTypes != expectedTypes {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        for wallet in retained.wallets {
            let original = retained.accounts.filter { $0.walletId == wallet.id }
            let verified = expected.accounts.filter { $0.walletId == wallet.id }
            guard original == verified else {
                throw WalletNetworkMigrationError.snapshotVerificationFailed
            }
        }
    }

    /// The caller holds the startup lease and exact bound journal/marker CAS.
    /// Publish only a pointer to the already retained, independently proven bytes.
    func activateVerifiedLegacyFirstSnapshot(
        _ evidence: LegacyFirstSnapshotEvidence,
        expected: WalletNetworkSnapshot
    ) throws {
        try recoveryGate.requireLegacyAccountRecoveryVerification(pending: true)
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let namespace = try validatedNamespaceUnlocked()
        guard namespace.pointerURL == nil, namespace.snapshotURLs.count == 1,
              let snapshotURL = namespace.snapshotURLs.first,
              snapshotURL.lastPathComponent == evidence.fileName,
              try readBoundedData(at: snapshotURL, maximumBytes: Self.maximumSnapshotBytes) == evidence.data
        else { throw WalletNetworkMigrationError.snapshotVerificationFailed }
        try verifyLegacyRecoverySnapshotContents(evidence.snapshot, expected: expected)
        try verifyTopologyAdmission(current: nil, proposed: expected)
        let pointer = ActivePointer(schemaVersion: WalletNetworkSnapshot.currentSchemaVersion,
            fileName: evidence.fileName, sha256: Self.sha256(evidence.data))
        let pointerData = try encoder.encode(pointer)
        guard pointerData.count <= Self.maximumPointerBytes else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        try recoveryGate.requireLegacyAccountRecoveryVerification(pending: true)
        // An error after atomic publication retains the pointer and snapshot;
        // the next restart verifies that active state through the ordinary path.
        try DurableFileWriter.write(pointerData, to: directoryURL.appendingPathComponent("active.json"),
            fileManager: fileManager, protection: .completeUntilFirstUserAuthentication)
        let activatedNamespace = try validatedNamespaceUnlocked()
        guard activatedNamespace.pointerURL != nil, activatedNamespace.snapshotURLs.count == 1,
              activatedNamespace.snapshotURLs.first?.lastPathComponent == evidence.fileName,
              try readBoundedData(at: snapshotURL, maximumBytes: Self.maximumSnapshotBytes) == evidence.data,
              let activated = try loadUnlocked(), try snapshotsMatch(activated, evidence.snapshot)
        else { throw WalletNetworkMigrationError.snapshotVerificationFailed }
        try recoveryGate.requireLegacyAccountRecoveryVerification(pending: true)
    }

    func stageAndActivate(_ snapshot: WalletNetworkSnapshot) throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }

        try validate(snapshot)
        let current = try loadUnlocked()
        try verifyTopologyAdmission(
            current: current,
            proposed: snapshot
        )
        if let current {
            try verifyMonotonicActivation(
                current: current,
                proposed: snapshot
            )
        }
        try stageAndActivateUnlocked(snapshot)
    }

    /// Only an explicit, phrase-verified selector may replace a Nexus child.
    /// Keep ordinary snapshot activation append-only and reject stale requests.
    fileprivate func activateNexusKey(
        _ next: NetworkAccount, replacing old: NetworkAccount, expected: WalletNetworkSnapshot
    ) throws {
        try recoveryGate.requireMutableWalletAccess()
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let current = try loadUnlocked(), current == expected,
              current.selectedWalletId == old.walletId,
              let index = current.accounts.firstIndex(of: old),
              old.id == next.id, let algorithm = next.nexusAlgorithm,
              algorithm != old.nexusAlgorithm,
              admissionPolicy.admittedWalletNetworkIds.contains(next.networkId)
        else { throw WalletNetworkMigrationError.snapshotVerificationFailed }
        var accounts = current.accounts
        accounts[index] = next
        let updated = WalletNetworkSnapshot(
            schemaVersion: current.schemaVersion, selectedWalletId: current.selectedWalletId,
            wallets: current.wallets, accounts: accounts, createdAt: Date(),
            soraCryptoTypes: current.soraCryptoTypes
        )
        try validate(updated)
        try verifyTopologyAdmission(current: current, proposed: updated)
        try stageAndActivateUnlocked(updated)
    }

    /// Changes only the selected wallet pointer after proving Core Data still
    /// describes the exact active identities. No secret material is read.
    func selectWallet(
        walletId: String,
        expectedAccounts: [AccountItem]
    ) throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }

        guard let current = try loadUnlocked() else {
            throw WalletNetworkMigrationError.missingSnapshot
        }
        try verifyInventory(
            current,
            expectedAccounts: expectedAccounts
        )
        guard current.wallets.contains(where: { $0.id == walletId }) else {
            throw WalletNetworkMigrationError
                .explicitRemovalTargetMissing(walletId)
        }
        guard current.selectedWalletId != walletId else {
            return
        }
        let next = WalletNetworkSnapshot(
            schemaVersion: current.schemaVersion,
            selectedWalletId: walletId,
            wallets: current.wallets,
            accounts: current.accounts,
            createdAt: Date(),
            soraCryptoTypes: WalletNetworkSnapshot.cryptoTypes(from: expectedAccounts)
        )
        try stageAndActivateUnlocked(next)
    }

    /// Updates a user-visible name with immutable wallet/public-key checks.
    /// Asset preferences are intentionally absent from this snapshot.
    func updateWalletDisplayName(
        walletId: String,
        displayName: String,
        expectedAccounts: [AccountItem]
    ) throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }

        guard let current = try loadUnlocked() else {
            throw WalletNetworkMigrationError.missingSnapshot
        }
        try verifyInventory(
            current,
            expectedAccounts: expectedAccounts
        )
        guard current.wallets.contains(where: { $0.id == walletId }) else {
            throw WalletNetworkMigrationError
                .explicitRemovalTargetMissing(walletId)
        }
        let wallets = current.wallets.map { wallet in
            guard wallet.id == walletId else {
                return wallet
            }
            return WalletIdentity(
                id: wallet.id,
                displayName: displayName,
                existingSoraAddress: wallet.existingSoraAddress,
                secretSource: wallet.secretSource
            )
        }
        guard wallets != current.wallets else {
            return
        }
        let next = WalletNetworkSnapshot(
            schemaVersion: current.schemaVersion,
            selectedWalletId: current.selectedWalletId,
            wallets: wallets,
            accounts: current.accounts,
            createdAt: Date(),
            soraCryptoTypes: WalletNetworkSnapshot.cryptoTypes(from: expectedAccounts)
        )
        try stageAndActivateUnlocked(next)
    }

    /// Upgrade code never calls this path. It exists solely for the existing
    /// user-confirmed account deletion flow, so migration can continue to
    /// treat every unexplained missing wallet as an integrity failure.
    @discardableResult
    func recordExplicitRemoval(
        walletId: String,
        expectedWalletIds: [String],
        selectedWalletId: String?
    ) throws -> WalletNetworkSnapshot {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }

        guard let current = try loadUnlocked() else {
            throw WalletNetworkMigrationError.missingSnapshot
        }
        let currentWalletIds = current.wallets.map(\.id)
        guard
            !walletId.isEmpty,
            currentWalletIds.filter({ $0 == walletId }).count == 1,
            current.accounts.contains(where: { $0.walletId == walletId })
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalTargetMissing(walletId)
        }
        guard
            Set(expectedWalletIds).count == expectedWalletIds.count,
            Set(expectedWalletIds) == Set(currentWalletIds)
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }
        guard
            let currentSelectedWalletId = current.selectedWalletId,
            currentSelectedWalletId == selectedWalletId,
            currentWalletIds.contains(currentSelectedWalletId)
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalSelectionMismatch
        }

        let remainingWallets = current.wallets.filter { $0.id != walletId }
        let nextSelectedWalletId: String?
        if remainingWallets.isEmpty {
            nextSelectedWalletId = nil
        } else if currentSelectedWalletId == walletId {
            nextSelectedWalletId = remainingWallets[0].id
        } else {
            nextSelectedWalletId = currentSelectedWalletId
        }
        let next = WalletNetworkSnapshot(
            schemaVersion: current.schemaVersion,
            selectedWalletId: nextSelectedWalletId,
            wallets: remainingWallets,
            accounts: current.accounts.filter { $0.walletId != walletId },
            createdAt: Date(),
            soraCryptoTypes: current.soraCryptoTypes?.filter { $0.key != walletId }
        )
        try stageAndActivateUnlocked(next)
        guard
            let activated = try loadUnlocked(),
            try snapshotsMatch(activated, next)
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        return activated
    }

    /// Records wallets that the active snapshot still lists but the wallet
    /// database no longer has.
    ///
    /// App Store 3.8.6 knows nothing about this snapshot: when it runs over
    /// this data again (a TestFlight build expired, or any downgrade) and the
    /// user removes an account there, only the database row goes. That was a
    /// removal the user confirmed, in a version that had no way to record it
    /// here. The snapshot follows the database, as it does after a removal in
    /// this version. Nothing else changes: the remaining wallets keep their
    /// identities, sources and children byte for byte, the Keychain is not
    /// read or written, and the previous snapshot file stays among the
    /// retained ones.
    ///
    /// - Parameter walletIds: wallets to drop; each must be in the active
    ///   snapshot.
    /// - Parameter remainingWalletIds: every other wallet of the active
    ///   snapshot, as the caller's database inventory names them.
    @discardableResult
    func recordRemovalOutsideThisVersion(
        walletIds: Set<String>,
        remainingWalletIds: Set<String>
    ) throws -> WalletNetworkSnapshot {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        Self.lock.lock()
        defer { Self.lock.unlock() }

        guard let current = try loadUnlocked() else {
            throw WalletNetworkMigrationError.missingSnapshot
        }
        let currentWalletIds = Set(current.wallets.map(\.id))
        guard
            !walletIds.isEmpty,
            walletIds.isDisjoint(with: remainingWalletIds),
            currentWalletIds == walletIds.union(remainingWalletIds)
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }
        let remainingWallets = current.wallets.filter {
            !walletIds.contains($0.id)
        }
        let nextSelectedWalletId: String?
        if let selected = current.selectedWalletId,
           !walletIds.contains(selected) {
            nextSelectedWalletId = selected
        } else {
            nextSelectedWalletId = remainingWallets.first?.id
        }
        let next = WalletNetworkSnapshot(
            schemaVersion: current.schemaVersion,
            selectedWalletId: nextSelectedWalletId,
            wallets: remainingWallets,
            accounts: current.accounts.filter {
                !walletIds.contains($0.walletId)
            },
            createdAt: Date(),
            soraCryptoTypes: current.soraCryptoTypes?.filter { !walletIds.contains($0.key) }
        )
        try stageAndActivateUnlocked(next)
        guard
            let activated = try loadUnlocked(),
            try snapshotsMatch(activated, next)
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        return activated
    }

    private func stageAndActivateUnlocked(_ snapshot: WalletNetworkSnapshot) throws {
        // Validate the complete private namespace before writing anything.
        // Existing orphaned or unexpected evidence must never be overwritten
        // and reinterpreted as a fresh wallet model.
        _ = try loadUnlocked()
        // The read above prunes a surplus snapshot left by an interrupted
        // activation on a best-effort basis. Before another snapshot is
        // added the directory must be back within its bound.
        try pruneSurplusSnapshotUnlocked()
        try validate(snapshot)

        let data = try encoder.encode(snapshot)
        guard data.count <= Self.maximumSnapshotBytes else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let digest = Self.sha256(data)
        let name = "wallet-network-\(UUID().uuidString).json"
        let snapshotURL = directoryURL.appendingPathComponent(name)
        guard !fileManager.fileExists(atPath: snapshotURL.path) else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        try DurableFileWriter.write(
            data,
            to: snapshotURL,
            fileManager: fileManager,
            protection: .completeUntilFirstUserAuthentication
        )
        RetainedMigrationEvidenceHarness.shared.checkpoint(
            .afterNetworkStaging
        )

        let stagedData = try readBoundedData(
            at: snapshotURL,
            maximumBytes: Self.maximumSnapshotBytes
        )
        let stagedSnapshot: WalletNetworkSnapshot
        do {
            stagedSnapshot = try decoder.decode(
                WalletNetworkSnapshot.self,
                from: stagedData
            )
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        guard
            try snapshotsMatch(stagedSnapshot, snapshot),
            Self.sha256(stagedData) == digest
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        RetainedMigrationEvidenceHarness.shared.checkpoint(
            .beforeActivation
        )

        let pointer = ActivePointer(
            schemaVersion: WalletNetworkSnapshot.currentSchemaVersion,
            fileName: name,
            sha256: digest
        )
        let pointerData = try encoder.encode(pointer)
        guard pointerData.count <= Self.maximumPointerBytes else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let pointerURL = directoryURL.appendingPathComponent("active.json")
        let previousPointerData = fileManager.fileExists(atPath: pointerURL.path)
            ? try readBoundedData(
                at: pointerURL,
                maximumBytes: Self.maximumPointerBytes
            )
            : nil
        let previousPointer: ActivePointer?
        do {
            previousPointer = try previousPointerData.map {
                try decoder.decode(ActivePointer.self, from: $0)
            }
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        try DurableFileWriter.write(
            pointerData,
            to: pointerURL,
            fileManager: fileManager,
            protection: .completeUntilFirstUserAuthentication
        )

        do {
            guard
                let activated = try loadUnlocked(
                    allowingTransitionalSnapshot: true
                ),
                try snapshotsMatch(activated, snapshot)
            else {
                throw WalletNetworkMigrationError.snapshotVerificationFailed
            }
        } catch {
            do {
                if let previousPointerData {
                    try DurableFileWriter.write(
                        previousPointerData,
                        to: pointerURL,
                        fileManager: fileManager,
                        protection:
                            .completeUntilFirstUserAuthentication
                    )
                } else if fileManager.fileExists(atPath: pointerURL.path) {
                    try fileManager.removeItem(at: pointerURL)
                }
            } catch {
                // Leave the invalid pointer in place so all later reads fail
                // closed rather than interpreting the store as a new wallet.
                throw WalletNetworkMigrationError.snapshotVerificationFailed
            }
            throw error
        }

        // Retain the active snapshot, its immediate predecessor, and the
        // newest recovery snapshots up to a fixed bound. A cleanup failure is
        // surfaced after activation so the caller enters sticky recovery
        // instead of pretending an only-partially-qualified commit succeeded.
        var protectedNames: Set<String> = [name]
        if let previousName = previousPointer?.fileName {
            protectedNames.insert(previousName)
        }
        try pruneSnapshotsUnlocked(
            protecting: protectedNames,
            maximumCount: Self.retainedSnapshotCount
        )
        guard
            let retained = try loadUnlocked(),
            try snapshotsMatch(retained, snapshot)
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    /// Completes the pruning step of an activation that was interrupted
    /// after its snapshot was written. The active snapshot is protected; of
    /// the others the oldest is removed, as the interrupted call would have
    /// done. No-op when the directory is within its bound.
    private func pruneSurplusSnapshotUnlocked() throws {
        let namespace = try validatedNamespaceUnlocked()
        guard
            namespace.snapshotURLs.count > Self.retainedSnapshotCount,
            let pointerURL = namespace.pointerURL
        else {
            return
        }
        let pointer = try verifiedPointerUnlocked(
            at: pointerURL,
            in: namespace
        )
        try pruneSnapshotsUnlocked(
            protecting: [pointer.fileName],
            maximumCount: Self.retainedSnapshotCount
        )
    }

    /// Writes the pointer a first activation did not live to write. Applies
    /// only to the exact state that leaves: one snapshot file, no pointer.
    /// The snapshot was decoded and validated by the namespace check; here it
    /// also passes the same topology admission as any first activation. The
    /// pointer is written last, so a second interruption leaves this same
    /// state again.
    private func rebuildMissingPointerUnlocked(
        in namespace: NamespaceContents
    ) throws {
        guard
            namespace.pointerURL == nil,
            namespace.snapshotURLs.count == 1,
            let snapshotURL = namespace.snapshotURLs.first
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let data = try readBoundedData(
            at: snapshotURL,
            maximumBytes: Self.maximumSnapshotBytes
        )
        let snapshot: WalletNetworkSnapshot
        do {
            snapshot = try decoder.decode(
                WalletNetworkSnapshot.self,
                from: data
            )
            try validate(snapshot)
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        try verifyTopologyAdmission(current: nil, proposed: snapshot)
        let pointer = ActivePointer(
            schemaVersion: WalletNetworkSnapshot.currentSchemaVersion,
            fileName: snapshotURL.lastPathComponent,
            sha256: Self.sha256(data)
        )
        let pointerData = try encoder.encode(pointer)
        guard pointerData.count <= Self.maximumPointerBytes else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        do {
            try DurableFileWriter.write(
                pointerData,
                to: directoryURL.appendingPathComponent("active.json"),
                fileManager: fileManager,
                protection: .completeUntilFirstUserAuthentication
            )
        } catch {
            // Transient (for example a full disk). The next read tries again.
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        Logger.shared.info(
            "Wallet network model: pointer of an interrupted first activation completed"
        )
    }

    private func pruneSnapshotsUnlocked(
        protecting protectedNames: Set<String>,
        maximumCount: Int
    ) throws {
        guard maximumCount >= protectedNames.count else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let namespace = try validatedNamespaceUnlocked()
        guard
            namespace.pointerURL != nil,
            namespace.snapshotURLs.count <=
                Self.retainedSnapshotCount + 1,
            protectedNames.isSubset(
                of: Set(
                    namespace.snapshotURLs.map(\.lastPathComponent)
                )
            )
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let candidates = namespace.snapshotURLs
        let datedCandidates = try candidates.map { url in
            let values = try url.resourceValues(
                forKeys: [
                    .contentModificationDateKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
            guard
                values.isRegularFile == true,
                values.isSymbolicLink != true
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            return (
                url: url,
                modifiedAt: values.contentModificationDate ??
                    Date.distantPast
            )
        }
        .sorted { lhs, rhs in
            if lhs.modifiedAt == rhs.modifiedAt {
                return lhs.url.lastPathComponent <
                    rhs.url.lastPathComponent
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }

        var retainedNames = protectedNames
        for candidate in datedCandidates
        where retainedNames.count < maximumCount {
            retainedNames.insert(candidate.url.lastPathComponent)
        }
        for candidate in datedCandidates
        where !retainedNames.contains(candidate.url.lastPathComponent) {
            try fileManager.removeItem(at: candidate.url)
        }
    }

    private func verifyInventory(
        _ snapshot: WalletNetworkSnapshot,
        expectedAccounts: [AccountItem]
    ) throws {
        guard expectedAccounts.count <= Self.maximumWalletCount else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }
        let expectedByAddress = Dictionary(
            grouping: expectedAccounts,
            by: \.address
        )
        let storedWallets = Dictionary(
            grouping: snapshot.wallets,
            by: \.id
        )
        let storedSoraAccounts = Dictionary(
            grouping: snapshot.accounts.filter {
                $0.networkId == .sora2
            },
            by: \.walletId
        )
        guard
            expectedByAddress.count == expectedAccounts.count,
            expectedByAddress.values.allSatisfy({ $0.count == 1 }),
            storedWallets.count == snapshot.wallets.count,
            storedWallets.values.allSatisfy({ $0.count == 1 }),
            storedSoraAccounts.count == expectedAccounts.count,
            storedSoraAccounts.values.allSatisfy({ $0.count == 1 }),
            Set(expectedByAddress.keys) == Set(storedWallets.keys)
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }
        for account in expectedAccounts {
            guard
                let stored = storedSoraAccounts[account.address]?.first,
                stored.address == account.address,
                stored.publicKey == account.publicKeyData,
                snapshot.soraCryptoTypes == nil ||
                    snapshot.soraCryptoTypes?[account.address] == account.cryptoType
            else {
                throw WalletNetworkMigrationError
                    .legacyIdentityMismatch(account.address)
            }
        }
    }

    /// Generic migration/account-add activation is append-only for durable
    /// wallet identities. Selection and new wallets may change, but an
    /// existing wallet, secret-source classification, SORA public key, or
    /// deterministic Nexus child can be removed or rewritten only through a
    /// separately verified explicit operation.
    ///
    /// The display name is not part of a wallet's identity. It is metadata
    /// that follows the wallet database, as the selection does: a rename
    /// saves the account row first and the snapshot second, and App Store
    /// 3.8.6 saves only the row. A snapshot that still holds the earlier
    /// name (the process died or the write failed between the two saves, or
    /// the rename happened in 3.8.6) is brought up to date by the next
    /// activation instead of failing every later start.
    private func verifyMonotonicActivation(
        current: WalletNetworkSnapshot,
        proposed: WalletNetworkSnapshot
    ) throws {
        let proposedWallets = Dictionary(
            grouping: proposed.wallets,
            by: \.id
        )
        let proposedAccounts = Dictionary(
            grouping: proposed.accounts,
            by: \.id
        )
        guard
            proposed.schemaVersion == current.schemaVersion,
            proposedWallets.values.allSatisfy({ $0.count == 1 }),
            proposedAccounts.values.allSatisfy({ $0.count == 1 }),
            current.wallets.allSatisfy({ wallet in
                guard
                    let proposedWallet = proposedWallets[wallet.id]?.first,
                    proposedWallet.id == wallet.id,
                    proposedWallet.existingSoraAddress ==
                        wallet.existingSoraAddress
                else {
                    return false
                }
                // The only permitted rewrite of the source: a read-only
                // placeholder whose keys were restored and proven gets its
                // real source. The display name may differ (see above).
                return proposedWallet.secretSource == wallet.secretSource ||
                    wallet.secretSource == .signingUnavailable
            }),
            current.accounts.allSatisfy({ account in
                proposedAccounts[account.id]?.first == account
            }),
            current.soraCryptoTypes?.allSatisfy({ walletId, cryptoType in
                proposed.soraCryptoTypes?[walletId] == cryptoType
            }) ?? true
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    /// Historical deterministic children remain durable recovery evidence,
    /// while only the current protected bundle admission may add a child to a
    /// new or existing mnemonic wallet.
    private func verifyTopologyAdmission(
        current: WalletNetworkSnapshot?,
        proposed: WalletNetworkSnapshot
    ) throws {
        let currentWallets = Dictionary(
            grouping: current?.wallets ?? [],
            by: \.id
        )
        let currentAccounts = Dictionary(
            grouping: current?.accounts ?? [],
            by: \.walletId
        )
        let proposedAccounts = Dictionary(
            grouping: proposed.accounts,
            by: \.walletId
        )
        for wallet in proposed.wallets {
            let proposedNetworkIds = Set(
                (proposedAccounts[wallet.id] ?? []).map(\.networkId)
            )
            guard wallet.secretSource.supportsNexusDerivation else {
                guard proposedNetworkIds == [.sora2] else {
                    throw WalletNetworkMigrationError
                        .snapshotVerificationFailed
                }
                continue
            }
            if currentWallets[wallet.id]?.first?.secretSource.supportsNexusDerivation == true {
                // Retained children stay. Newly admitted children are added
                // when the phrase is on this device; a read-only wallet keeps
                // exactly its retained children until its keys are restored.
                let retainedNetworkIds = Set(
                    (currentAccounts[wallet.id] ?? []).map(\.networkId)
                )
                guard
                    retainedNetworkIds.isSubset(of: proposedNetworkIds),
                    proposedNetworkIds.isSubset(
                        of: retainedNetworkIds.union(admissionPolicy.admittedWalletNetworkIds)
                    )
                else {
                    throw WalletNetworkMigrationError
                        .snapshotVerificationFailed
                }
                continue
            }
            guard proposedNetworkIds == admissionPolicy.admittedWalletNetworkIds else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
        }
    }

    /// `.iso8601` normalizes sub-second precision. Compare the canonical
    /// encoded representation rather than an in-memory `Date` that may carry
    /// additional precision not present in the durable snapshot.
    private func snapshotsMatch(
        _ lhs: WalletNetworkSnapshot,
        _ rhs: WalletNetworkSnapshot
    ) throws -> Bool {
        let lhsData = try encoder.encode(lhs)
        let rhsData = try encoder.encode(rhs)
        return lhsData == rhsData
    }

    /// - Parameter allowingTransitionalSnapshot: true only inside an
    ///   activation, between its pointer write and its own pruning. A read
    ///   outside that window that finds one snapshot too many is looking at
    ///   an interrupted activation and prunes it.
    private func loadUnlocked(
        allowingTransitionalSnapshot: Bool = false
    ) throws -> WalletNetworkSnapshot? {
        var namespace = try validatedNamespaceUnlocked()
        if namespace.pointerURL == nil, namespace.snapshotURLs.count == 1 {
            // A first activation wrote its snapshot and did not live to
            // write the pointer. Finish it; the caller then verifies the
            // snapshot against the database and the keys as at any start.
            try rebuildMissingPointerUnlocked(in: namespace)
            namespace = try validatedNamespaceUnlocked()
        }
        guard let pointerURL = namespace.pointerURL else {
            // A new installation has an empty directory. Several snapshot
            // files without a pointer are not a state an interrupted
            // activation leaves; rebuilding over them would silently
            // reinterpret recovery evidence as a fresh namespace.
            guard namespace.snapshotURLs.isEmpty else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            return nil
        }
        // One snapshot above the retained count is the state between an
        // activation's snapshot write and its pruning. More is not.
        guard
            namespace.snapshotURLs.count <= Self.retainedSnapshotCount + 1
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let pointer = try verifiedPointerUnlocked(
            at: pointerURL,
            in: namespace
        )
        let snapshotData = try readBoundedData(
            at: directoryURL.appendingPathComponent(pointer.fileName),
            maximumBytes: Self.maximumSnapshotBytes
        )
        guard Self.sha256(snapshotData) == pointer.sha256 else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let snapshot: WalletNetworkSnapshot
        do {
            snapshot = try decoder.decode(
                WalletNetworkSnapshot.self,
                from: snapshotData
            )
            try validate(snapshot)
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        if !allowingTransitionalSnapshot,
           namespace.snapshotURLs.count > Self.retainedSnapshotCount {
            // Best effort: the active snapshot is already verified. If the
            // surplus cannot be removed now, the next read or the next
            // activation (which requires it) tries again.
            do {
                try pruneSnapshotsUnlocked(
                    protecting: [pointer.fileName],
                    maximumCount: Self.retainedSnapshotCount
                )
                Logger.shared.info(
                    "Wallet network model: pruning of an interrupted activation completed"
                )
            } catch {
                Logger.shared.warning(
                    "Wallet network model: surplus snapshot kept (prune deferred)"
                )
            }
        }
        return snapshot
    }

    private func verifiedPointerUnlocked(
        at pointerURL: URL,
        in namespace: NamespaceContents
    ) throws -> ActivePointer {
        let pointer: ActivePointer
        do {
            pointer = try decoder.decode(
                ActivePointer.self,
                from: readBoundedData(
                    at: pointerURL,
                    maximumBytes: Self.maximumPointerBytes
                )
            )
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        guard
            pointer.schemaVersion == WalletNetworkSnapshot.currentSchemaVersion,
            pointer.fileName == (pointer.fileName as NSString).lastPathComponent,
            Self.canonicalSnapshotID(from: pointer.fileName) != nil,
            namespace.snapshotURLs.contains(where: {
                $0.lastPathComponent == pointer.fileName
            }),
            pointer.sha256.count == 64,
            pointer.sha256.unicodeScalars.allSatisfy({
                (48 ... 57).contains($0.value) ||
                    (97 ... 102).contains($0.value)
            })
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        return pointer
    }

    private func validateDirectory() throws {
        let values: URLResourceValues
        do {
            values = try directoryURL.resourceValues(
                forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                ]
            )
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        guard
            values.isDirectory == true,
            values.isSymbolicLink != true
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    private func validatedNamespaceUnlocked() throws
        -> NamespaceContents
    {
        try validateDirectory()
        let entries: [URL]
        do {
            // Helper files of a snapshot or pointer write that was cut short
            // are swept (or ignored) here. Every caller holds the store
            // lock, so no write of this store is in progress.
            entries = try DurableFileWriter.contentsIgnoringLeftovers(
                of: directoryURL,
                fileManager: fileManager,
                includingPropertiesForKeys: [
                    .fileSizeKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        guard entries.count <= Self.maximumNamespaceEntries else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }

        var pointerURL: URL?
        var snapshotURLs: [URL] = []
        var remainingBytes = Self.maximumNamespaceBytes
        for url in entries {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(
                    forKeys: [
                        .fileSizeKey,
                        .isRegularFileKey,
                        .isSymbolicLinkKey,
                    ]
                )
            } catch {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            guard
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                let fileSize = values.fileSize,
                fileSize > 0,
                fileSize <= remainingBytes
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }

            let maximumFileBytes: Int
            if url.lastPathComponent == "active.json" {
                guard pointerURL == nil else {
                    throw WalletNetworkMigrationError
                        .snapshotVerificationFailed
                }
                pointerURL = url
                maximumFileBytes = Self.maximumPointerBytes
            } else {
                guard
                    Self.canonicalSnapshotID(
                        from: url.lastPathComponent
                    ) != nil
                else {
                    throw WalletNetworkMigrationError
                        .snapshotVerificationFailed
                }
                snapshotURLs.append(url)
                maximumFileBytes = Self.maximumSnapshotBytes
            }
            guard fileSize <= maximumFileBytes else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            remainingBytes -= fileSize
        }
        for snapshotURL in snapshotURLs {
            do {
                let snapshot = try decoder.decode(
                    WalletNetworkSnapshot.self,
                    from: readBoundedData(
                        at: snapshotURL,
                        maximumBytes: Self.maximumSnapshotBytes
                    )
                )
                try validate(snapshot)
            } catch {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
        }
        return NamespaceContents(
            pointerURL: pointerURL,
            snapshotURLs: snapshotURLs
        )
    }

    private static func canonicalSnapshotID(
        from fileName: String
    ) -> UUID? {
        let prefix = "wallet-network-"
        let suffix = ".json"
        guard
            fileName.hasPrefix(prefix),
            fileName.hasSuffix(suffix),
            fileName.count > prefix.count + suffix.count
        else {
            return nil
        }
        let value = String(
            fileName
                .dropFirst(prefix.count)
                .dropLast(suffix.count)
        )
        guard
            let id = UUID(uuidString: value),
            fileName == "\(prefix)\(id.uuidString)\(suffix)"
        else {
            return nil
        }
        return id
    }

    private func validate(_ snapshot: WalletNetworkSnapshot) throws {
        guard
            snapshot.schemaVersion ==
                WalletNetworkSnapshot.currentSchemaVersion,
            snapshot.wallets.count <= Self.maximumWalletCount,
            snapshot.accounts.count <= Self.maximumWalletCount * 3,
            snapshot.createdAt.timeIntervalSince1970.isFinite
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let wallets = Dictionary(grouping: snapshot.wallets, by: \.id)
        let accounts = Dictionary(grouping: snapshot.accounts, by: \.id)
        let accountsByWallet = Dictionary(
            grouping: snapshot.accounts,
            by: \.walletId
        )
        let hasValidSelection = snapshot.wallets.isEmpty
            ? snapshot.selectedWalletId == nil
            : snapshot.selectedWalletId.map({
                wallets[$0]?.count == 1
            }) == true
        guard
            wallets.count == snapshot.wallets.count,
            accounts.count == snapshot.accounts.count,
            snapshot.soraCryptoTypes.map({ Set($0.keys) == Set(wallets.keys) }) ?? true,
            snapshot.wallets.allSatisfy({
                !$0.id.isEmpty &&
                    $0.id.utf8.count <= 512 &&
                    $0.displayName.utf8.count <= 4_096 &&
                    $0.existingSoraAddress.utf8.count <= 512 &&
                    $0.existingSoraAddress == $0.id
            }),
            snapshot.accounts.allSatisfy({
                wallets[$0.walletId]?.count == 1 &&
                    !$0.address.isEmpty &&
                    !$0.publicKey.isEmpty &&
                    ($0.networkId == .sora2
                        ? $0.address.utf8.count <= 512 && $0.publicKey.count <= 128 && $0.derivationVersion == 0
                        : $0.address.utf8.count <= IrohaAddressCodec.maximumAddressBytes && $0.nexusAlgorithm != nil)
            }),
            snapshot.wallets.allSatisfy({ wallet in
                let walletAccounts = accountsByWallet[wallet.id] ?? []
                let networkIds = Set(walletAccounts.map(\.networkId))
                let hasExpectedAccountCount =
                    walletAccounts.count == networkIds.count
                let hasExpectedNetworks =
                    wallet.secretSource.supportsNexusDerivation
                        ? NexusNetworkAdmissionPolicy
                            .persistedMnemonicNetworkIdsAreValid(networkIds)
                        : networkIds == [.sora2]
                let preservesSoraAddress = walletAccounts.contains(where: {
                    account in
                    account.networkId == .sora2 &&
                        account.address == wallet.existingSoraAddress
                })
                return hasExpectedAccountCount &&
                    hasExpectedNetworks &&
                    preservesSoraAddress
            }),
            hasValidSelection
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }

        for account in snapshot.accounts where account.networkId != .sora2 {
            guard
                let profile = NexusDerivationProfile.persisted(
                    networkId: account.networkId
                ),
                let address = try? IrohaAddressCodec.encode(
                    publicKey: account.publicKey,
                    chainDiscriminant: profile.i105Discriminant
                ),
                address == account.address
            else {
                throw WalletNetworkMigrationError.snapshotVerificationFailed
            }
        }
    }

    private func readBoundedData(
        at url: URL,
        maximumBytes: Int
    ) throws -> Data {
        do {
            let values = try url.resourceValues(
                forKeys: [
                    .fileSizeKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
            )
            guard
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                let fileSize = values.fileSize,
                fileSize > 0,
                fileSize <= maximumBytes
            else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            let data = try Data(contentsOf: url)
            guard data.count == fileSize else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            return data
        } catch {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
    }

    private static func sha256(_ data: Data) -> String {
        Data(SHA256.hash(data: data))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// Validates the installed SORA2 identity against its retained secret source.
/// Nexus migration admits only eligible 12- or 24-word master phrases.
/// Retained 15/18/21-word, raw-seed, secret-only, and watch-only wallets stay SORA2-only.
enum LegacySoraIdentityValidator {
    /// The already-derived secret is the signing authority. Auxiliary backup
    /// records must never be parsed, re-derived or compared along this path.
    static func validateSigningSecret(
        address: String, publicKey: Data, cryptoType: CryptoType,
        networkType: SNAddressType, secret: Data,
        recoveryGate: WalletRecoveryCapabilityGate
    ) throws {
        try validate(address: address, publicKey: publicKey, cryptoType: cryptoType,
                     networkType: networkType, derivationPath: nil, entropy: nil,
                     rawSeed: nil, secret: secret, recoveryGate: recoveryGate)
    }

    static func publicKeyForSecret(address: String, networkType: SNAddressType,
                                   cryptoType: CryptoType, secret: Data) throws -> Data {
        guard hasValidSecretLength(secret, cryptoType: cryptoType) else {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
        }
        switch cryptoType {
        case .sr25519:
            return try SS58AddressFactory().accountId(fromAddress: address, type: networkType)
        case .ed25519:
            return try Ed25519KeypairFactory().createKeypairFromSeed(secret.miniSeed, chaincodeList: []).publicKey().rawData()
        case .ecdsa:
            return try EcdsaKeypairFactory().createKeypairFromSeed(secret, chaincodeList: []).publicKey().rawData()
        }
    }

    static func hasValidSecretLength(_ secret: Data, cryptoType: CryptoType) -> Bool {
        switch cryptoType {
        case .sr25519: return secret.count == 64
        case .ed25519: return secret.count == 32 || secret.count == 64
        case .ecdsa: return secret.count == 32
        }
    }

    // The key-safety identity check, called with these nine arguments from 24 places in the
    // migration, keystore and account code; a parameter object would rewrite every one of them.
    // swiftlint:disable:next function_parameter_count
    static func validate(
        address: String,
        publicKey: Data,
        cryptoType: CryptoType,
        networkType: SNAddressType,
        derivationPath: String?,
        entropy: Data?,
        rawSeed: Data?,
        secret: Data?,
        recoveryGate: WalletRecoveryCapabilityGate
    ) throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        guard publicKey.count == (cryptoType == .ecdsa ? 33 : 32),
              secret.map({ hasValidSecretLength($0, cryptoType: cryptoType) }) != false,
              rawSeed.map({ $0.count == 32 || $0.count == 64 }) != false else {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
        }
        if let secret, cryptoType == .sr25519 {
            try WalletCloudBackupRecoveryService.validateSecretEncoding(secret, cryptoType: cryptoType, publicKey: publicKey)
        }
        let publicAddress = try SS58AddressFactory().address(
            fromAccountId: publicKey,
            type: networkType
        )
        guard publicAddress == address else {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
        }
        if let secret, secret.isEmpty {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
        }

        let path = derivationPath ?? ""
        let junction = path.isEmpty
            ? nil
            : try SubstrateJunctionFactory().parse(path: path)
        let chaincodes = junction?.chaincodes ?? []

        var sourceSeed: Data?
        defer { wipeSensitive(&sourceSeed) }
        // App Store 3.8.6 imported 3/6/9-word phrases and stored their 4/8/12
        // byte entropy. That entropy cannot be expanded by the current mnemonic
        // library. Keep it untouched and prove the account through its stored
        // seed or secret instead. Without either, the account has no provable
        // signing source on this device.
        let provableEntropy = selectProvableEntropy(
            entropy,
            rawSeed: rawSeed,
            secret: secret
        )
        if let entropy = provableEntropy {
            sourceSeed = try mnemonicSourceSeed(
                entropy: entropy,
                rawSeed: rawSeed,
                junction: junction,
                address: address
            )
        } else if let rawSeed {
            guard !rawSeed.isEmpty else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
            }
            sourceSeed = rawSeed
        }

        var resolvedSecret = secret
        defer { wipeSensitive(&resolvedSecret) }
        if let sourceSeed {
            let keypairFactory = keypairFactory(for: cryptoType)
            let keypair = try keypairFactory.createKeypairFromSeed(
                sourceSeed,
                chaincodeList: chaincodes
            )
            guard keypair.publicKey().rawData() == publicKey else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
            }

            var expectedSecret: Data
            switch cryptoType {
            case .sr25519:
                expectedSecret = keypair.privateKey().rawData()
            case .ed25519:
                expectedSecret = try Ed25519KeypairFactory()
                    .deriveChildSeedFromParent(sourceSeed.miniSeed, chaincodeList: chaincodes)
            case .ecdsa:
                expectedSecret = try EcdsaKeypairFactory()
                    .deriveChildSeedFromParent(sourceSeed.miniSeed, chaincodeList: chaincodes)
            }
            defer { wipeSensitive(&expectedSecret) }
            if let secret {
                guard Self.storedSecret(secret, matches: expectedSecret, cryptoType: cryptoType) else {
                    throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
                }
                // Prove the stored secret itself with the signature challenge
                // below. For sr25519 its nonce half may legitimately differ.
                resolvedSecret = secret
            } else {
                resolvedSecret = expectedSecret
            }
        }

        // Explicit watch-only accounts have no source from which a signing
        // challenge can be produced. Their public key/address relation was
        // verified above.
        guard var signingSecret = resolvedSecret else {
            RetainedMigrationEvidenceHarness.shared.recordCredentialBehavior(
                signingExpected: false,
                signingSucceeded: false,
                behaviorPassed: true
            )
            return
        }
        defer { wipeSensitive(&signingSecret) }

        let verified = try signsIdentityChallenge(
            signingSecret: signingSecret,
            publicKey: publicKey,
            cryptoType: cryptoType,
            address: address
        )

        guard verified else {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
        }
        RetainedMigrationEvidenceHarness.shared.recordCredentialBehavior(
            signingExpected: true,
            signingSucceeded: true,
            behaviorPassed: true
        )
    }

    /// The entropy that proves the account. App Store 3.8.6 3/6/9-word
    /// entropy that the current mnemonic library cannot expand is set aside
    /// (nil) when a stored seed or secret can prove the account instead.
    private static func selectProvableEntropy(
        _ entropy: Data?,
        rawSeed: Data?,
        secret: Data?
    ) -> Data? {
        let provableEntropy: Data?
        if let entropy, !entropy.isEmpty,
           !WalletMnemonicWordPolicy.isDerivableEntropy(entropy),
           rawSeed != nil || secret != nil {
            provableEntropy = nil
        } else {
            provableEntropy = entropy
        }
        return provableEntropy
    }

    /// The mini-seed the stored entropy derives, checked against a stored
    /// raw seed when the account keeps one.
    private static func mnemonicSourceSeed(
        entropy: Data,
        rawSeed: Data?,
        junction: JunctionResult?,
        address: String
    ) throws -> Data {
        guard !entropy.isEmpty else {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
        }
        let mnemonic = try IRMnemonicCreator(language: .english)
            .mnemonic(fromEntropy: entropy)
        var phrase = mnemonic.toString()
        defer { phrase.removeAll(keepingCapacity: false) }
        let result = try SeedFactory().deriveSeed(
            from: phrase,
            password: junction?.password ?? ""
        )
        var mnemonicSeed = result.seed.miniSeed
        defer { wipeSensitive(&mnemonicSeed) }
        if let rawSeed {
            guard
                !rawSeed.isEmpty,
                rawSeed == mnemonicSeed
            else {
                // Mnemonic-era accounts retain both entropy and the
                // derived mini-seed. Verify both sources; never let one
                // valid copy hide corruption in the other.
                throw WalletNetworkMigrationError
                    .legacyIdentityMismatch(address)
            }
        }
        return mnemonicSeed
    }

    /// Signs the upgrade identity challenge with the signing secret and
    /// verifies the signature against the account public key.
    private static func signsIdentityChallenge(
        signingSecret: Data,
        publicKey: Data,
        cryptoType: CryptoType,
        address: String
    ) throws -> Bool {
        let challenge = Data("SORA wallet upgrade identity check v1".utf8)
        let verified: Bool
        switch cryptoType {
        case .sr25519:
            let privateKey = try SNPrivateKey(rawData: signingSecret)
            let signingPublicKey = try SNPublicKey(rawData: publicKey)
            let signature = try SNSigner(
                keypair: SNKeypair(
                    privateKey: privateKey,
                    publicKey: signingPublicKey
                )
            ).sign(challenge)
            verified = SNSignatureVerifier().verify(
                signature,
                forOriginalData: challenge,
                using: signingPublicKey
            )
        case .ed25519:
            let keypair = try Ed25519KeypairFactory().createKeypairFromSeed(
                signingSecret.miniSeed,
                chaincodeList: []
            )
            guard keypair.publicKey().rawData() == publicKey else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
            }
            let signature = try Sora2Ed25519SeedSigner.sign(
                challenge,
                seed: signingSecret
            )
            verified = EDSignatureVerifier().verify(
                signature,
                forOriginalData: challenge,
                usingPublicKey: keypair.publicKey()
            )
        case .ecdsa:
            let keypair = try EcdsaKeypairFactory().createKeypairFromSeed(
                signingSecret.miniSeed,
                chaincodeList: []
            )
            guard keypair.publicKey().rawData() == publicKey else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
            }
            let digest = try challenge.blake2b32()
            let signature = try SECSigner(privateKey: keypair.privateKey()).sign(digest)
            verified = SECSignatureVerifier().verify(
                signature,
                forOriginalData: digest,
                usingPublicKey: keypair.publicKey()
            )
        }
        return verified
    }

    /// A stored secret matches a re-derived one when it encodes the same key.
    ///
    /// sr25519 secrets are 64 bytes: a 32-byte scalar and a 32-byte nonce.
    /// Hard junctions derive both deterministically, but schnorrkel fills the
    /// nonce of a soft junction (`/path`) from a random number generator, so
    /// two derivations of the same soft path differ in bytes 32..<64. Compare
    /// the scalar only; the caller then proves the stored 64 bytes with a
    /// signature that verifies against the account public key.
    /// ed25519 uses its first 32 seed bytes; its redundant public half is
    /// reconstructed for export. Ecdsa scalars are compared in full.
    static func storedSecret(_ stored: Data, matches expected: Data, cryptoType: CryptoType) -> Bool {
        switch cryptoType {
        case .sr25519:
            guard stored.count == 64, expected.count == 64 else { return false }
            return constantTimeEqual(Data(stored.prefix(32)), Data(expected.prefix(32)))
        case .ed25519:
            guard hasValidSecretLength(stored, cryptoType: cryptoType),
                  hasValidSecretLength(expected, cryptoType: cryptoType) else { return false }
            return constantTimeEqual(Data(stored.prefix(32)), Data(expected.prefix(32)))
        case .ecdsa:
            guard stored.count == 32, expected.count == 32 else { return false }
            return constantTimeEqual(stored, expected)
        }
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }

    /// Errors that mean "this account's stored material does not prove its
    /// address" (or cannot be decoded), as opposed to a transient Keychain,
    /// file or recovery-gate failure that must be retried, never absorbed.
    static func isAccountIdentityFailure(_ error: Error) -> Bool {
        if error is KeystoreSystemError || error is KeystoreError ||
            error is UserStorageMigrationError || error is DurableFileWriter.Failure ||
            error is FileProtectionMetadata.Failure ||
            error is WalletMigrationSafetyNamespaceAdmission.Failure {
            return false
        }
        if let error = error as? WalletNetworkMigrationError {
            switch error {
            case .walletRecoveryRequired, .lifecycleMutationBusy, .snapshotVerificationFailed,
                 .missingSnapshot, .missingSelectedWallet, .explicitRemovalTargetMissing,
                 .explicitRemovalInventoryMismatch, .explicitRemovalSelectionMismatch:
                return false
            default:
                return true
            }
        }
        let system = error as NSError
        if [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain]
            .contains(system.domain) {
            return false
        }
        return true
    }

    private static func wipeSensitive(_ value: inout Data) {
        value.resetBytes(in: value.startIndex ..< value.endIndex)
    }

    private static func wipeSensitive(_ value: inout Data?) {
        if let count = value?.count {
            value?.resetBytes(in: 0 ..< count)
        }
        value = nil
    }

    private static func keypairFactory(
        for cryptoType: CryptoType
    ) -> KeypairFactoryProtocol {
        switch cryptoType {
        case .sr25519:
            return SR25519KeypairFactory()
        case .ed25519:
            return Ed25519KeypairFactory()
        case .ecdsa:
            return EcdsaKeypairFactory()
        }
    }
}

final class WalletNetworkModelMigrator {
    private let keystore: KeystoreProtocol
    private let store: WalletNetworkStore
    private let settings: SettingsManagerProtocol
    private let lifecycleCoordinator: WalletLifecycleCoordinator
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let admissionPolicy: NexusNetworkAdmissionPolicy

    init(
        keystore: KeystoreProtocol,
        store: WalletNetworkStore,
        settings: SettingsManagerProtocol,
        lifecycleCoordinator: WalletLifecycleCoordinator = .shared,
        recoveryGate: WalletRecoveryCapabilityGate = .shared,
        admissionPolicy: NexusNetworkAdmissionPolicy = .current
    ) {
        self.keystore = keystore
        self.store = store
        self.settings = settings
        self.lifecycleCoordinator = lifecycleCoordinator
        self.recoveryGate = recoveryGate
        self.admissionPolicy = admissionPolicy
    }

    func migrate(
        accounts: [AccountItem],
        selectedAddress: String?,
        lifecycleLease: WalletLifecycleLease? = nil
    ) throws {
        _ = try lifecycleCoordinator.withExclusiveAccess(
            using: lifecycleLease
        ) {
            try migrateLocked(
                accounts: accounts,
                selectedAddress: selectedAddress,
                current: try store.load(),
                activate: true
            )
        }
    }

    /// Runs the same identity and child-key proofs without publishing a snapshot or settings.
    func verifiedSnapshot(
        accounts: [AccountItem],
        selectedAddress: String?,
        lifecycleLease: WalletLifecycleLease? = nil
    ) throws -> WalletNetworkSnapshot {
        try lifecycleCoordinator.withExclusiveAccess(using: lifecycleLease) {
            try migrateLocked(accounts: accounts, selectedAddress: selectedAddress,
                current: store.load(), activate: false)
        }
    }

    /// Independently derives the first snapshot while an orphan remains intact.
    /// This entry cannot activate state and is restricted to the startup verifier.
    func verifiedFirstLegacySnapshot(accounts: [AccountItem], selectedAddress: String) throws
        -> WalletNetworkSnapshot {
        try recoveryGate.requireLegacyAccountRecoveryVerification()
        return try lifecycleCoordinator.withExclusiveAccess {
            try migrateLocked(accounts: accounts, selectedAddress: selectedAddress, current: nil, activate: false)
        }
    }

    private func migrateLocked(
        accounts: [AccountItem],
        selectedAddress: String?,
        current storedSnapshot: WalletNetworkSnapshot?,
        activate: Bool
    ) throws -> WalletNetworkSnapshot {
        var current = storedSnapshot
        if let stored = storedSnapshot {
            current = try reconcileStoredSnapshot(
                stored,
                against: accounts,
                activate: activate
            )
        }

        let accountAddresses = Set(accounts.map(\.address))
        guard
            (accounts.isEmpty && selectedAddress == nil) ||
                selectedAddress.map(accountAddresses.contains) == true
        else {
            // A missing or stale selected-account preference is never
            // permission to activate an unselected snapshot and route the
            // user into new-wallet onboarding.
            throw WalletNetworkMigrationError.missingSelectedWallet
        }

        var identities: [WalletIdentity] = []
        var networkAccounts: [NetworkAccount] = []
        // Wallets whose Nexus children were copied from the active snapshot
        // instead of being re-derived (no derivable phrase on this device).
        var preservedChildWalletIds = Set<String>()
        for account in accounts.sorted(by: { $0.order < $1.order }) {
            let walletId = account.address
            let storedWallet = current?.wallets.first(where: { $0.id == walletId })
            let isExplicitWatchOnly = try explicitWatchOnlyDeclaration(
                for: account
            )

            var material = try resolveSigningMaterial(
                for: account,
                current: current,
                isExplicitWatchOnly: isExplicitWatchOnly
            )
            defer { material.wipe() }

            try Self.verifyWatchOnlyAgreement(
                isExplicitWatchOnly: isExplicitWatchOnly,
                material: material,
                storedWallet: storedWallet,
                address: account.address
            )

            // Classify and prove this account. A missing or non-matching
            // source makes only this account read-only; Keychain items are
            // never changed. Transient Keychain or gate errors propagate.
            let provenSource = try proveSource(
                of: account,
                material: material,
                isExplicitWatchOnly: isExplicitWatchOnly
            )

            // The active snapshot records how a wallet was created. Keep that
            // durable classification; only a read-only placeholder may be
            // upgraded once its keys are restored.
            let source: WalletSecretSource
            if let storedWallet, storedWallet.secretSource != .signingUnavailable {
                source = storedWallet.secretSource
            } else {
                source = provenSource ?? .signingUnavailable
            }

            identities.append(
                WalletIdentity(
                    id: walletId,
                    displayName: account.username,
                    existingSoraAddress: account.address,
                    secretSource: source
                )
            )
            networkAccounts.append(
                NetworkAccount(
                    walletId: walletId,
                    networkId: .sora2,
                    derivationVersion: 0,
                    publicKey: account.publicKeyData,
                    address: account.address
                )
            )

            let storedChildren = current?.accounts.filter {
                $0.walletId == walletId && $0.networkId != .sora2
            } ?? []
            guard
                source.supportsNexusDerivation,
                provenSource?.supportsNexusDerivation == true,
                var derivationEntropy = material.entropy
            else {
                if !storedChildren.isEmpty {
                    // No derivable phrase on this device now. Keep the
                    // historical children exactly as recorded.
                    networkAccounts.append(contentsOf: storedChildren)
                    preservedChildWalletIds.insert(walletId)
                }
                continue
            }
            defer { Self.wipeSensitive(&derivationEntropy) }
            var phrase = try IRMnemonicCreator(language: .english)
                .mnemonic(fromEntropy: derivationEntropy)
                .toString()
            defer { phrase.removeAll(keepingCapacity: false) }
            let derivationProfiles = try nexusDerivationProfiles(
                for: walletId,
                current: current
            )
            for profile in derivationProfiles {
                let existing = storedChildren.first { $0.networkId == profile.networkId }
                let algorithm = existing?.nexusAlgorithm ?? .ed25519
                if !algorithm.isSupported, let existing {
                    // A snapshot restored on an older OS remains readable.
                    // Never silently replace its ML-DSA address with Ed25519.
                    networkAccounts.append(existing)
                    continue
                }
                var child = try NexusKeyDerivation.derive(
                    mnemonic: phrase, profile: profile, algorithm: algorithm
                )
                defer { child.wipe() }
                networkAccounts.append(
                    NetworkAccount(
                        walletId: walletId,
                        networkId: profile.networkId,
                        derivationVersion: algorithm.derivationVersion,
                        publicKey: child.publicKey,
                        address: child.address
                    )
                )
            }
        }

        let snapshot = WalletNetworkSnapshot(
            schemaVersion: WalletNetworkSnapshot.currentSchemaVersion,
            selectedWalletId: selectedAddress,
            wallets: identities,
            accounts: networkAccounts,
            createdAt: Date(),
            soraCryptoTypes: WalletNetworkSnapshot.cryptoTypes(from: accounts)
        )
        try verifyLegacyAccounts(accounts, in: snapshot)
        if let current {
            try verifyExistingNexusChildren(
                current,
                against: snapshot,
                preservedChildWalletIds: preservedChildWalletIds
            )
        }

        guard activate else { return snapshot }
        if let current,
           current.schemaVersion == snapshot.schemaVersion,
           current.selectedWalletId == snapshot.selectedWalletId,
           current.wallets == snapshot.wallets,
           current.accounts == snapshot.accounts,
           current.soraCryptoTypes == nil || current.soraCryptoTypes == snapshot.soraCryptoTypes {
            // Healthy legacy snapshots need no mandatory metadata-only write.
            // Return the enriched, verified value; the next actual publication
            // with account rows carries it without adding a low-space failure.
            settings.walletNetworkStoreVersion = WalletNetworkSnapshot.currentSchemaVersion
            return snapshot
        }

        try store.stageAndActivate(snapshot)
        settings.walletNetworkStoreVersion = WalletNetworkSnapshot.currentSchemaVersion
        return snapshot
    }

    /// Checks a stored snapshot before the rebuild and returns the snapshot
    /// the rebuild compares against: the stored one, or the stored one with
    /// wallets removed outside this version (recorded when activating).
    private func reconcileStoredSnapshot(
        _ stored: WalletNetworkSnapshot,
        against accounts: [AccountItem],
        activate: Bool
    ) throws -> WalletNetworkSnapshot? {
        var current: WalletNetworkSnapshot? = stored
        guard
            stored.schemaVersion ==
                WalletNetworkSnapshot.currentSchemaVersion
        else {
            // A store written by an unknown/newer migration cannot be
            // safely normalized by rebuilding it from partial legacy
            // inputs.
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let removedWalletIds = try verifyExistingSnapshot(
            stored,
            against: accounts
        )
        if !removedWalletIds.isEmpty {
            // A database with no account row at all beside a snapshot
            // that lists wallets is not "an account was removed": the
            // rows may have been lost (an interrupted removal of the
            // last account in App Store 3.8.6, a damaged store). Emptying
            // the snapshot here would also remove what tells the launch
            // routing that a wallet existed. Stop as before; the
            // recovery screen and the missing-database handling decide.
            guard !accounts.isEmpty else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(
                    stored.wallets.first(where: {
                        removedWalletIds.contains($0.id)
                    })?.existingSoraAddress ?? ""
                )
            }
            // The database still has accounts and no longer has these
            // (removed in App Store 3.8.6 after this version ran). One
            // removed account must not lock the others: record the
            // removal and continue with the accounts the database has.
            if activate {
                current = try store.recordRemovalOutsideThisVersion(
                    walletIds: removedWalletIds,
                    remainingWalletIds: Set(stored.wallets.map(\.id))
                        .subtracting(removedWalletIds)
                )
                Logger.shared.info(
                    "Wallet network model: \(removedWalletIds.count) account(s) removed outside this version recorded as removed"
                )
            } else {
                // Verification only: compare against the snapshot as it
                // will be once the removal is recorded. Nothing is
                // written here.
                current = Self.snapshot(
                    stored,
                    withoutWallets: removedWalletIds
                )
            }
        }
        return current
    }

    /// Whether the account carries an explicit watch-only declaration. A
    /// declaration that is not a Bool is a contradiction and fails closed.
    private func explicitWatchOnlyDeclaration(
        for account: AccountItem
    ) throws -> Bool {
        let watchOnlyKey = "wallet.watchOnly.\(account.address)"
        guard
            !settings.allKeys().contains(watchOnlyKey) ||
                settings.anyValue(for: watchOnlyKey) is Bool
        else {
            throw WalletNetworkMigrationError.legacyIdentityMismatch(
                account.address
            )
        }
        let isExplicitWatchOnly =
            settings.bool(for: watchOnlyKey) == true
        return isExplicitWatchOnly
    }

    private static func verifyWatchOnlyAgreement(
        isExplicitWatchOnly: Bool,
        material: SigningMaterial,
        storedWallet: WalletIdentity?,
        address: String
    ) throws {
        guard
            !isExplicitWatchOnly ||
                (material.entropy == nil && material.rawSeed == nil && material.secret == nil)
        else {
            // Preserve the explicit account type. Conflicting protected evidence must
            // enter recovery instead of silently enabling signing for a watch-only wallet.
            throw WalletNetworkMigrationError.legacyIdentityMismatch(
                address
            )
        }
        // A watch-only declaration and the recorded source must agree in
        // both directions. This is a contradiction between two durable
        // records (not missing keys), so it stays fail-closed.
        if let storedSource = storedWallet?.secretSource {
            let storedWatchOnly = storedSource == .watchOnly
            let storedSigning = storedSource != .watchOnly && storedSource != .signingUnavailable
            guard (!storedWatchOnly || isExplicitWatchOnly), (!storedSigning || !isExplicitWatchOnly) else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(address)
            }
        }
    }

    /// The source this device proves for the account, or nil when its
    /// material is missing or does not prove the address.
    private func proveSource(
        of account: AccountItem,
        material: SigningMaterial,
        isExplicitWatchOnly: Bool
    ) throws -> WalletSecretSource? {
        var provenSource: WalletSecretSource?
        if isExplicitWatchOnly {
            try validateLegacyIdentity(account, entropy: nil, rawSeed: nil, secret: nil)
            provenSource = .watchOnly
        } else if material.hasAny {
            do {
                let source = try Self.classify(material)
                try validateLegacyIdentity(
                    account,
                    entropy: material.entropy,
                    rawSeed: material.rawSeed,
                    secret: material.secret
                )
                provenSource = source
            } catch where LegacySoraIdentityValidator.isAccountIdentityFailure(error) {
                provenSource = nil
            }
        }
        return provenSource
    }

    /// The admitted Nexus derivation profiles plus the persisted profile of
    /// every child network the active snapshot already holds for the wallet.
    private func nexusDerivationProfiles(
        for walletId: String,
        current: WalletNetworkSnapshot?
    ) throws -> [NexusDerivationProfile] {
        var derivationProfiles = admissionPolicy
            .admittedDerivationProfiles
        if let current {
            let admittedNetworkIds = Set(
                derivationProfiles.map(\.networkId)
            )
            let retainedNetworkIds = Set(
                current.accounts.filter({
                    $0.walletId == walletId &&
                        $0.networkId != .sora2
                }).map(\.networkId)
            )
            for networkId in retainedNetworkIds
                .subtracting(admittedNetworkIds)
                .sorted(by: { $0.rawValue < $1.rawValue }) {
                guard
                    let profile = NexusDerivationProfile.persisted(
                        networkId: networkId
                    )
                else {
                    throw WalletNetworkMigrationError
                        .snapshotVerificationFailed
                }
                derivationProfiles.append(profile)
            }
        }
        return derivationProfiles
    }

    private static func wipeSensitive(_ value: inout Data?) {
        if let count = value?.count {
            value?.resetBytes(in: 0 ..< count)
        }
        value = nil
    }

    private static func wipeSensitive(_ value: inout Data) {
        value.resetBytes(in: value.startIndex ..< value.endIndex)
    }

    /// Signing material read for one account. Never written back.
    private struct SigningMaterial {
        var entropy: Data?
        var rawSeed: Data?
        var secret: Data?

        var hasAny: Bool { entropy != nil || rawSeed != nil || secret != nil }

        mutating func wipe() {
            for keyPath in [\SigningMaterial.entropy, \SigningMaterial.rawSeed, \SigningMaterial.secret] {
                if let count = self[keyPath: keyPath]?.count {
                    self[keyPath: keyPath]?.resetBytes(in: 0 ..< count)
                }
                self[keyPath: keyPath] = nil
            }
        }
    }

    private func resolveSigningMaterial(
        for account: AccountItem,
        current: WalletNetworkSnapshot?,
        isExplicitWatchOnly: Bool
    ) throws -> SigningMaterial {
        var material = SigningMaterial()
        if isExplicitWatchOnly {
            // Preserve the existing contradiction check: a watch-only label
            // cannot silently acquire authority from retained private material.
            material.secret = try keystore.fetchSecretKeyForAddress(account.address)
            material.entropy = try keystore.loadIfKeyExists(KeystoreTag.entropyTagForAddress(account.address))
            material.rawSeed = try keystore.fetchSeedForAddress(account.address)
            return material
        }
        material.secret = try keystore.fetchSecretKeyForAddress(account.address)
        // Prove a present direct key first. A wrong direct key stays read-only;
        // a valid auxiliary record must not hide a damaged signing key.
        if let secret = material.secret {
            do {
                try LegacySoraIdentityValidator.validateSigningSecret(address: account.address,
                    publicKey: account.publicKeyData, cryptoType: account.cryptoType,
                    networkType: account.networkType, secret: secret, recoveryGate: recoveryGate)
            } catch where LegacySoraIdentityValidator.isAccountIdentityFailure(error) {
                return material
            }
        }
        var backup = try WalletBackupMaterial.assess(for: account, recoveryGate: recoveryGate,
            readEntropy: {
                if let current {
                    return try self.keystore.fetchEntropyForAddress(account.address,
                        activeSnapshot: current, recoveryGate: self.recoveryGate)
                }
                if let scoped = try self.keystore.loadIfKeyExists(KeystoreTag.entropyTagForAddress(account.address)) {
                    return scoped
                }
                if account.cryptoType == .sr25519, account.networkType == SNAddressType(chain: .sora) {
                    return try self.keystore.fetchLegacyEntropyBeforeNetworkActivation(
                        for: account.address, recoveryGate: self.recoveryGate)
                }
                return nil
            }, readSeed: { try self.keystore.fetchSeedForAddress(account.address) },
            readPath: { try self.keystore.fetchDeriviationForAddress(account.address) })
        defer { backup.wipe() }
        material.entropy = backup.entropy
        material.rawSeed = backup.seed
        if !material.hasAny, let error = backup.firstReadError,
           !LegacySoraIdentityValidator.isAccountIdentityFailure(error) { throw error }

        return material
    }

    /// The source the material can prove, before the identity check.
    private static func classify(_ material: SigningMaterial) throws -> WalletSecretSource {
        if let entropy = material.entropy,
           WalletMnemonicWordPolicy.isDerivableEntropy(entropy) {
            let wordCount = try IRMnemonicCreator(language: .english)
                .mnemonic(fromEntropy: entropy)
                .allWords()
                .count
            guard let source = WalletMnemonicWordPolicy
                .retainedSecretSource(forWordCount: wordCount) else {
                throw WalletNetworkMigrationError.invalidMnemonic
            }
            return source
        }
        // 3/6/9-word entropy (or no entropy): prove through seed or secret.
        if material.rawSeed != nil { return .rawSeed }
        if material.secret != nil { return .legacySecret }
        throw WalletNetworkMigrationError.invalidMnemonic
    }

    private func verifyLegacyAccounts(
        _ accounts: [AccountItem],
        in snapshot: WalletNetworkSnapshot
    ) throws {
        let soraAccounts = Dictionary(
            grouping: snapshot.accounts.filter {
                $0.networkId == .sora2
            },
            by: \.walletId
        )
        let legacyAccounts = Dictionary(
            grouping: accounts,
            by: \.address
        )
        guard
            soraAccounts.count == accounts.count,
            legacyAccounts.count == accounts.count,
            soraAccounts.values.allSatisfy({ $0.count == 1 }),
            legacyAccounts.values.allSatisfy({ $0.count == 1 })
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        for account in accounts {
            guard
                let stored = soraAccounts[account.address]?.first,
                stored.address == account.address,
                stored.publicKey == account.publicKeyData,
                snapshot.soraCryptoTypes == nil ||
                    snapshot.soraCryptoTypes?[account.address] == account.cryptoType
            else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(account.address)
            }
        }
    }

    /// Checks the active snapshot against the database inventory.
    ///
    /// - A wallet in both must have the same address and public key;
    ///   otherwise `legacyIdentityMismatch`.
    /// - A wallet in the snapshot whose row is gone is returned. This version
    ///   always records a removal in the snapshot before it deletes the row,
    ///   so such a wallet was removed by a version that does not know the
    ///   snapshot (App Store 3.8.6). The caller records it as removed. Its
    ///   Keychain items are not touched by either version's check.
    /// - Returns: the ids of snapshot wallets that have no database row.
    private func verifyExistingSnapshot(
        _ snapshot: WalletNetworkSnapshot,
        against accounts: [AccountItem]
    ) throws -> Set<String> {
        let currentByAddress = Dictionary(
            grouping: accounts,
            by: \.address
        )
        let storedSoraAccounts = Dictionary(
            grouping: snapshot.accounts.filter {
                $0.networkId == .sora2
            },
            by: \.walletId
        )
        guard
            currentByAddress.values.allSatisfy({ $0.count == 1 }),
            storedSoraAccounts.values.allSatisfy({ $0.count == 1 })
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        var removedWalletIds = Set<String>()
        for legacy in storedSoraAccounts.values.compactMap(\.first) {
            guard let current = currentByAddress[legacy.walletId]?.first else {
                removedWalletIds.insert(legacy.walletId)
                continue
            }
            guard
                current.address == legacy.address,
                current.publicKeyData == legacy.publicKey,
                snapshot.soraCryptoTypes == nil ||
                    snapshot.soraCryptoTypes?[legacy.walletId] == current.cryptoType
            else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(legacy.address)
            }
        }
        // A wallet without a SORA2 account does not pass snapshot validation,
        // but the removal must never leave such a wallet behind either.
        for wallet in snapshot.wallets where currentByAddress[wallet.id] == nil {
            removedWalletIds.insert(wallet.id)
        }
        return removedWalletIds
    }

    private static func snapshot(
        _ snapshot: WalletNetworkSnapshot,
        withoutWallets walletIds: Set<String>
    ) -> WalletNetworkSnapshot {
        let wallets = snapshot.wallets.filter { !walletIds.contains($0.id) }
        let selected = snapshot.selectedWalletId.flatMap {
            walletIds.contains($0) ? nil : $0
        } ?? wallets.first?.id
        return WalletNetworkSnapshot(
            schemaVersion: snapshot.schemaVersion,
            selectedWalletId: selected,
            wallets: wallets,
            accounts: snapshot.accounts.filter {
                !walletIds.contains($0.walletId)
            },
            createdAt: snapshot.createdAt,
            soraCryptoTypes: snapshot.soraCryptoTypes?.filter { !walletIds.contains($0.key) }
        )
    }

    private func verifyExistingNexusChildren(
        _ current: WalletNetworkSnapshot,
        against expected: WalletNetworkSnapshot,
        preservedChildWalletIds: Set<String> = []
    ) throws {
        let currentWallets = Dictionary(
            grouping: current.wallets,
            by: \.id
        )
        let currentAccounts = Dictionary(
            grouping: current.accounts,
            by: \.id
        )
        let expectedWallets = Dictionary(
            grouping: expected.wallets,
            by: \.id
        )
        let expectedAccounts = Dictionary(
            grouping: expected.accounts,
            by: \.id
        )
        guard
            currentWallets.values.allSatisfy({ $0.count == 1 }),
            currentAccounts.values.allSatisfy({ $0.count == 1 }),
            expectedWallets.values.allSatisfy({ $0.count == 1 }),
            expectedAccounts.values.allSatisfy({ $0.count == 1 })
        else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }

        for wallet in current.wallets {
            guard
                let expectedWallet = expectedWallets[wallet.id]?.first,
                expectedWallet.secretSource == wallet.secretSource ||
                    // A read-only placeholder is upgraded once restored keys
                    // prove the address.
                    wallet.secretSource == .signingUnavailable
            else {
                // The active snapshot is durable evidence of whether this
                // wallet is signing-capable and which retained source owns its
                // SORA2 identity. Missing Keychain material or a stale
                // watch-only marker is never authority to rewrite that source
                // classification during startup.
                throw WalletNetworkMigrationError.legacyIdentityMismatch(
                    wallet.existingSoraAddress
                )
            }

            let storedChildren = current.accounts.filter {
                $0.walletId == wallet.id && $0.networkId != .sora2
            }
            if preservedChildWalletIds.contains(wallet.id) {
                // No derivable phrase on this device: the children were
                // copied unchanged and must be exactly the stored ones.
                let copiedChildren = expected.accounts.filter {
                    $0.walletId == wallet.id && $0.networkId != .sora2
                }
                guard
                    copiedChildren.count == storedChildren.count,
                    storedChildren.allSatisfy({ child in
                        expectedAccounts[child.id]?.first == child
                    })
                else {
                    throw WalletNetworkMigrationError.legacyIdentityMismatch(
                        wallet.existingSoraAddress
                    )
                }
                continue
            }
            if !wallet.secretSource.supportsNexusDerivation {
                guard storedChildren.isEmpty else {
                    throw WalletNetworkMigrationError.legacyIdentityMismatch(
                        wallet.existingSoraAddress
                    )
                }
                continue
            }

            let derivedChildren = expected.accounts.filter {
                $0.walletId == wallet.id && $0.networkId != .sora2
            }
            let storedChildNetworkIds = Set(
                storedChildren.map(\.networkId)
            )
            let expectedChildNetworkIds = storedChildNetworkIds.union(
                admissionPolicy.admittedDerivationProfiles
                    .map(\.networkId)
            )
            guard
                derivedChildren.count == expectedChildNetworkIds.count,
                Set(derivedChildren.map(\.networkId)) ==
                    expectedChildNetworkIds,
                storedChildren.allSatisfy({ child in
                    expectedAccounts[child.id]?.first == child
                })
            else {
                // Retained children must re-derive byte-for-byte. A newly
                // admitted child may be appended, but admission withdrawal is
                // never authority to delete historical recovery evidence.
                throw WalletNetworkMigrationError.legacyIdentityMismatch(
                    wallet.existingSoraAddress
                )
            }
        }
    }

    private func validateLegacyIdentity(
        _ account: AccountItem,
        entropy: Data?,
        rawSeed: Data?,
        secret: Data?
    ) throws {
        if let secret {
            try LegacySoraIdentityValidator.validateSigningSecret(address: account.address,
                publicKey: account.publicKeyData, cryptoType: account.cryptoType,
                networkType: account.networkType, secret: secret, recoveryGate: recoveryGate)
            return
        }
        try LegacySoraIdentityValidator.validate(
            address: account.address,
            publicKey: account.publicKeyData,
            cryptoType: account.cryptoType,
            networkType: account.networkType,
            derivationPath: try keystore.fetchDeriviationForAddress(account.address),
            entropy: entropy,
            rawSeed: rawSeed,
            secret: secret,
            recoveryGate: recoveryGate
        )
    }
}
