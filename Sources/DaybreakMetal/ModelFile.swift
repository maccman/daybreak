import CryptoKit
import DaybreakCore
import Foundation

/// Only an explicit install contacts the model host. Neither the URL nor the
/// downloader accepts inbox data. Pin both the revision and the actual bytes.
package struct ModelFile: Sendable {
    private static let d3Origin = URL(
        string:
            "https://huggingface.co/ggml-org/vllm-d3-mini-GGUF/resolve/8b29fd3b87373ea85fa59cc2f26251c1591d771a/vllm-d3-mini-Q4_K_M.gguf"
    )!
    private let origin: URL
    private let name: String
    package let url: URL
    package let size: Int

    package static func search(in folder: URL) -> ModelFile {
        let revision = "544f204f2eaa2d71361ffc74d6df7170285b286a"
        let host = "https://huggingface.co/second-state/All-MiniLM-L6-v2-Embedding-GGUF"
        return ModelFile(
            folder: folder, size: 25_008_064, digest: MiniLM.digest, chunkSize: 1024 * 1024,
            origin: URL(string: "\(host)/resolve/\(revision)/\(MiniLM.fileName)")!, name: "MiniLM",
            filename: MiniLM.fileName)
    }

    let digest: String
    let chunkSize: Int

    init(
        folder: URL, size: Int = 3_707_523_584,
        digest: String = "1e5e5a87dd6903b6d8585331eee94a2f01d5069e369b143e1dceb9de51ba2902",
        chunkSize: Int = 16 * 1024 * 1024, origin: URL = ModelFile.d3Origin, name: String = "d3",
        filename: String = "d3-mini-Q4_K_M.gguf"
    ) {
        self.origin = origin
        self.name = name
        self.url = folder.appendingPathComponent("Models").appendingPathComponent(filename)
        self.size = size
        self.digest = digest
        self.chunkSize = chunkSize
    }

    // URL resource values can stay cached after the file is replaced or deleted.
    private var regularFileSize: Int? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
            info[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        return info[.size] as? Int
    }

    package var installed: Bool { regularFileSize == size }

    package func remove() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard regularFileSize != nil else { throw Problem("Unexpected model file.") }
        try FileManager.default.removeItem(at: url)
    }

    func verify(_ file: URL) throws {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var sha = SHA256()
        var count = 0
        while let part = try reader.read(upToCount: 4 * 1024 * 1024), !part.isEmpty {
            try Task.checkCancellation()
            sha.update(data: part)
            count += part.count
        }
        guard count == size, sha.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
            throw Problem(
                "The \(name) model didn’t pass verification. Remove any installed copy and download it again.")
        }
    }

    package func download(progress: @Sendable (Double) async -> Void) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: ModelRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await install(progress: progress) { range in
            var request = URLRequest(url: origin, timeoutInterval: 90)
            let bounds = "\(range.lowerBound)-\(range.upperBound - 1)"
            request.setValue("bytes=" + bounds, forHTTPHeaderField: "Range")
            for attempt in 0...2 {
                do {
                    let (temp, response) = try await session.download(for: request)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                        http.value(forHTTPHeaderField: "Content-Range") == "bytes \(bounds)/\(size)"
                    else { throw Problem("Couldn’t download \(name) from Hugging Face. Try again.") }
                    return try Data(contentsOf: temp, options: .mappedIfSafe)
                } catch {
                    try Task.checkCancellation()
                    guard attempt < 2 else { throw error }
                    try await Task.sleep(for: .seconds(attempt + 1))
                }
            }
            throw URLError(.badServerResponse)
        }
    }

    // Bound concurrent transfers and peak memory. An incomplete, corrupt or cancelled
    // transfer never becomes an available model, even if a previous file exists.
    func install(
        progress: @Sendable (Double) async -> Void,
        fetch: @escaping @Sendable (Range<Int>) async throws -> Data
    ) async throws {
        let folder = url.deletingLastPathComponent()
        let fs = FileManager.default
        try fs.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Stage on the destination volume for an atomic rename. If the app is killed,
        // macOS can reclaim its replacement directory outside Application Support.
        let temporary = try fs.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? fs.removeItem(at: temporary) }
        let staging = temporary.appendingPathComponent("model.partial")
        try Data().write(to: staging, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: staging)
        defer { try? file.close() }
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = 0
            var completed = 0
            func enqueue() {
                guard next < size else { return }
                let range = next..<min(next + chunkSize, size)
                next = range.upperBound
                group.addTask {
                    try Task.checkCancellation()
                    let data = try await fetch(range)
                    guard data.count == range.count else { throw URLError(.badServerResponse) }
                    return (range.lowerBound, data)
                }
            }
            for _ in 0..<6 { enqueue() }
            for try await (offset, data) in group {
                try Task.checkCancellation()
                try file.seek(toOffset: UInt64(offset))
                try file.write(contentsOf: data)
                completed += data.count
                await progress(Double(completed) / Double(size))
                enqueue()
            }
        }
        try file.close()
        try verify(staging)
        try Task.checkCancellation()
        if fs.fileExists(atPath: url.path) {
            guard regularFileSize != nil else {
                throw Problem("The model location is occupied by another item.")
            }
            _ = try fs.replaceItemAt(url, withItemAt: staging)
        } else {
            try fs.moveItem(at: staging, to: url)
        }
    }
}

private final class ModelRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme == "https", let host = request.url?.host,
            host == "huggingface.co" || host.hasSuffix(".hf.co")
        else { return completionHandler(nil) }
        var next = request
        next.setValue(task.originalRequest?.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
        completionHandler(next)
    }
}
