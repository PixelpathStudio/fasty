// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Fasty",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Fasty", targets: ["Fasty"]),
        .executable(name: "fasty-bench", targets: ["FastyBench"]),
        .executable(name: "FastyFixture", targets: ["FastyFixture"]),
        .executable(name: "fasty-gallery", targets: ["FastyGallery"]),
        .library(name: "FastyCore", targets: ["FastyCore"]),
    ],
    targets: [
        // Value types and platform protocols. No logic, no AppKit.
        .target(name: "FastyPlatform"),
        // Harness logic: parser, safety, context, observation building, orchestrator.
        .target(name: "FastyCore", dependencies: ["FastyPlatform"]),
        // OpenAI Responses API link (HTTP streaming and WebSocket mode), risk judge.
        .target(name: "FastyOpenAI", dependencies: ["FastyCore", "FastyPlatform"]),
        // macOS implementations of the platform protocols.
        .target(name: "FastyMac", dependencies: ["FastyPlatform"]),
        // Continuous listening: microphone or file, voice activity, long-form recogniser, segmenter.
        .target(name: "FastyEar", dependencies: ["FastyCore", "FastyPlatform"]),
        // The Gate's model step on Apple's on-device model.
        .target(name: "FastyGateModel", dependencies: ["FastyCore"]),
        // Overlay, HUD, confirmation card, input field, onboarding, settings.
        .target(name: "FastyUI", dependencies: ["FastyCore", "FastyPlatform"]),
        .executableTarget(
            name: "Fasty",
            dependencies: ["FastyCore", "FastyOpenAI", "FastyMac", "FastyUI", "FastyPlatform", "FastyEar", "FastyGateModel"]
        ),
        .executableTarget(
            name: "FastyBench",
            // FastyUI: what the owner would see is read from the app's own model of the screen.
            dependencies: ["FastyCore", "FastyOpenAI", "FastyMac", "FastyUI", "FastyPlatform", "FastyEar", "FastyGateModel"]
        ),
        .executableTarget(name: "FastyFixture"),
        // Renders every UI state to PNG for review, and the app icon set.
        .executableTarget(name: "FastyGallery", dependencies: ["FastyUI"]),
        .testTarget(name: "FastyCoreTests", dependencies: ["FastyCore", "FastyPlatform", "FastyOpenAI"]),
        .testTarget(name: "FastyUITests", dependencies: ["FastyUI", "FastyCore", "FastyPlatform"]),
        .testTarget(name: "FastyOpenAITests", dependencies: ["FastyOpenAI", "FastyCore", "FastyPlatform"]),
        .testTarget(name: "FastyEarTests", dependencies: ["FastyEar", "FastyCore", "FastyPlatform", "FastyGateModel", "FastyMac"],
                    swiftSettings: [.define("FASTY_EAR_TESTS_MAC")]),
    ]
)
