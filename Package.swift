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
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13304/llama-b13304-xcframework.zip",
            checksum: "3ebaf0c09aef6263a23a902cc6c4101692b62cb74fcde3f06d42db7d6059321d"
        ),
        .target(name: "DaybreakMetal", dependencies: ["DaybreakCore", "llama"]),
        .executableTarget(
            name: "Daybreak",
            dependencies: [
                "DaybreakCore", "DaybreakMetal", "LoginKeychain", .product(name: "Sparkle", package: "Sparkle"),
            ],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "DaybreakCoreTests", dependencies: ["DaybreakCore"]),
        .testTarget(name: "DaybreakMetalTests", dependencies: ["DaybreakMetal", "DaybreakCore"]),
        .testTarget(name: "DaybreakTests", dependencies: ["Daybreak", "DaybreakCore"]),
    ]
)
