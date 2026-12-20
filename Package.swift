// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Lento",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Lento", targets: ["Lento"]),
    ],
    targets: [
        // C++ engine: Rubber Band (single-file build) plus a small real-time player core with a C API.
        .target(
            name: "LentoCore",
            path: "Sources/LentoCore",
            cxxSettings: [
                .headerSearchPath("../../vendor/rubberband"),
                .unsafeFlags(["-O2", "-Wno-everything"]),
            ],
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        // Swift layer: decoding, playback graph, waveform, markers, export. No UI.
        .target(
            name: "LentoKit",
            dependencies: ["LentoCore"],
            path: "Sources/LentoKit"
        ),
        // The SwiftUI app.
        .executableTarget(
            name: "Lento",
            dependencies: ["LentoKit"],
            path: "Sources/Lento"
        ),
        .testTarget(
            name: "LentoKitTests",
            dependencies: ["LentoKit", "LentoCore"],
            path: "Tests/LentoKitTests"
        ),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
