// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Daybreak",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Daybreak", targets: ["Daybreak"])],
    targets: [
        .target(name: "DaybreakCore"),
        .executableTarget(name: "Daybreak", dependencies: ["DaybreakCore"]),
        .testTarget(name: "DaybreakCoreTests", dependencies: ["DaybreakCore"]),
    ]
)
