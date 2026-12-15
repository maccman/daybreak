import Foundation
import Testing

@testable import DaybreakCore
@testable import DaybreakMetal

private func exampleModel(in folder: URL) -> ModelFile {
    ModelFile(
        folder: folder, size: 3, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        chunkSize: 2)
}

@Test func installVerifiesEveryByteBeforeReplacingAnExistingFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = exampleModel(in: folder)
    #expect(!model.installed)
    let bytes = Data("abc".utf8)
    try await model.install(progress: { _ in }, fetch: { bytes[$0] })
    #expect(model.installed)
    try model.verify(model.url)
    await #expect(throws: Problem.self) {
        try await model.install(progress: { _ in }, fetch: { Data("xyz".utf8)[$0] })
    }
    await #expect(throws: URLError.self) {
        try await model.install(progress: { _ in }, fetch: { _ in Data() })
    }
    #expect(try Data(contentsOf: model.url) == bytes)
    #expect(
        try FileManager.default.contentsOfDirectory(atPath: model.url.deletingLastPathComponent().path) == [
            model.url.lastPathComponent
        ])
}

@Test func cancelledDownloadCannotPublishModel() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = exampleModel(in: folder)
    let task = Task {
        try await model.install(progress: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }) { Data("abc".utf8)[$0] }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: model.url.path))
}

@Test func inferenceWithoutWeightsNeverInstalls() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let classifier = DeviceClassifier(folder: folder)
    await #expect(throws: Problem.self) { try await classifier.test() }
    #expect(!classifier.exists)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
}

@Test func symlinkIsNotAnInstalledModel() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = exampleModel(in: folder)
    let target = folder.appendingPathComponent("sample")
    try FileManager.default.createDirectory(
        at: model.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("abc".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: model.url, withDestinationURL: target)
    #expect(!model.installed)
}
