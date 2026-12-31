// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "fzf-ql-preview",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.0"),
        .package(url: "https://github.com/dduan/TOMLDecoder", from: "0.4.5"),
    ],
    targets: [
        .target(name: "CArchive", linkerSettings: [.linkedLibrary("archive")]),
        .target(name: "PreviewCore", dependencies: ["CArchive", "TOMLDecoder"]),
        .executableTarget(
            name: "fzf-ql-preview",
            dependencies: [
                "PreviewCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "PreviewCoreTests", dependencies: ["PreviewCore"]),
    ]
)
