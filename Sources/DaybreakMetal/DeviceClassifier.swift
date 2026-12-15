import DaybreakCore
import Foundation
import Metal
import Synchronization

/// Serial access keeps the native context off the UI thread and shared across an import.
/// There is no network fallback or implicit download on the classification path.
package actor DeviceClassifier {
    private let file: ModelFile
    // willTerminate is synchronous. The Metal backend tears down its residency
    // sets on exit, so a deferred Task cannot safely own the last release.
    private struct Runtime {
        var model: D3?
        var stopped = false
    }
    private nonisolated let runtime = Mutex(Runtime())
    private var expiry: Task<Void, Never>?
    private var verified: Stamp?

    private struct Stamp: Equatable {
        let inode: UInt64
        let modified: Date
    }

    package init(folder: URL) {
        file = ModelFile(folder: folder)
    }

    package nonisolated static let supported: Bool = {
        #if arch(arm64)
            MTLCreateSystemDefaultDevice() != nil
        #else
            false
        #endif
    }()

    package nonisolated var installed: Bool { file.installed }
    package nonisolated var exists: Bool { FileManager.default.fileExists(atPath: file.url.path) }

    package func install(progress: @Sendable (Double) async -> Void) async throws {
        guard Self.supported else { throw Problem("On-device triage requires Apple silicon.") }
        try await file.download(progress: progress)
        unload()
        verified = try stamp()
    }

    package func remove() throws {
        unload()
        verified = nil
        if exists { try FileManager.default.removeItem(at: file.url) }
    }

    package func unload() {
        expiry?.cancel()
        expiry = nil
        runtime.withLock { $0.model = nil }
    }

    package nonisolated func shutdown() {
        runtime.withLock {
            $0.stopped = true
            $0.model = nil
        }
    }

    private func stamp() throws -> Stamp {
        guard installed, let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path),
            let inode = attributes[.systemFileNumber] as? UInt64,
            let date = attributes[.modificationDate] as? Date
        else { throw Problem("Download d3 in Settings → Triage to enable on-device sorting.") }
        return Stamp(inode: inode, modified: date)
    }

    package func test() throws -> InboxDecision {
        try classify(
            .init(
                source: "Gmail", subject: "Design choice",
                message: "Both designs are ready. Which one should we print, the blue or the tan? I need your decision."
            ))
    }

    package func classify(_ evidence: DecisionInput.Evidence) throws -> InboxDecision {
        try Task.checkCancellation()
        let current = try stamp()
        if current != verified {
            unload()
            try file.verify(file.url)
            verified = current
        }
        try Task.checkCancellation()
        expiry?.cancel()
        defer {
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.unload()
            }
        }
        return try runtime.withLock { state in
            guard !state.stopped else { throw CancellationError() }
            if state.model == nil {
                guard Self.supported else { throw Problem("On-device triage requires Apple silicon.") }
                state.model = try D3(file: file.url)
            }
            guard let model = state.model else { throw Problem("Couldn’t load d3.") }
            try Task.checkCancellation()
            return try model.classify(evidence)
        }
    }
}
