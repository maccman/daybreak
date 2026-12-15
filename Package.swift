// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Daybreak",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Daybreak", targets: ["Daybreak"])],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0")
    ],
    targets: [
        .target(name: "PublicHTTPS", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "DaybreakCore", dependencies: ["PublicHTTPS"]),
        .target(name: "LoginKeychain"),
        .executableTarget(
            name: "Daybreak",
            dependencies: ["DaybreakCore", "LoginKeychain", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "DaybreakCoreTests", dependencies: ["DaybreakCore"]),
        .testTarget(name: "DaybreakTests", dependencies: ["Daybreak", "DaybreakCore"]),
    ]
)
