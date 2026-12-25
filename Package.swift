// swift-tools-version: 6.2
import PackageDescription

let performanceSources: [String]? =
    Context.environment["VIKY_UI_PERF_ONLY"] == nil
    ? nil
    : [
        "Performance", "TestFixtures.swift", "TestWindow.swift", "ScriptedMeetingSession.swift",
        "MeetingPlaybackAudioTests.swift",
    ]

let package = Package(
    name: "VikyVoice",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.0.0"),
        // WhisperKit's repo was renamed/merged into argmax-oss-swift; pinned exact (not `from:`) so a
        // future tag can't silently pull in the known-unstable `main`-adjacent regressions.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.1.0"),
        // MCP SDK is pre-1.0 (minor bumps may break); pinned exact for the same reason as WhisperKit.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", exact: "0.12.1"),
        .package(url: "https://github.com/apple/swift-nio", from: "2.75.0"),
        // Parakeet (on-device STT) + PocketTTS (on-device TTS). Fast-moving 0.x — pinned exact for
        // the same reason as WhisperKit and the MCP SDK; VoiceInk's floating-`main` history shows
        // real breakage from letting it walk forward.
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.17.2"),
        // Binary framework; pinned exact — 2.9.2 carried security fixes, 2.9.4 fixes dockless
        // update-window activation (this app is dockless).
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4"),
        .package(path: "../viky-engine"),
        .package(name: "VikyRust", path: "../viky-engine/Bindings/Swift"),
    ],
    targets: [
        .executableTarget(
            name: "VikyVoice",
            dependencies: [
                "KeyboardShortcuts",
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "VikyEngineCore", package: "viky-engine"),
                .product(name: "VikyEngineAppleAudio", package: "viky-engine"),
                .product(name: "VikyEngineAppleSTT", package: "viky-engine"),
                .product(name: "VikyEngineAppleTTS", package: "viky-engine"),
                .product(name: "VikyEngineAppleSupport", package: "viky-engine"),
                .product(name: "VikyEngineAppleMeeting", package: "viky-engine"),
                .product(name: "VikyRust", package: "VikyRust"),
                .product(name: "VikyRustAppleMeeting", package: "VikyRust"),
                "llama",
            ],
            resources: [
                .copy("Resources/icon-inapp-60.png"),
                .copy("Resources/icon-inapp-116.png"),
                .copy("Resources/menubar-icon.png"),
                .copy("Resources/folio-grain.png"),
                .copy("Resources/Gabarito-wght.ttf"),
                .copy("Resources/Gabarito-OFL.txt"),
                .copy("Resources/Onest-wght.ttf"),
                .copy("Resources/Onest-OFL.txt"),
                .copy("Resources/agent-claudecode-color.svg"),
                .copy("Resources/agent-codex-color.svg"),
                .copy("Resources/agent-cursor.svg"),
                .copy("Resources/agent-geminicli-color.svg"),
                .copy("Resources/agent-githubcopilot.svg"),
                .copy("Resources/agent-opencode.svg"),
                .copy("Resources/agent-logos-LICENSE.txt"),
            ],
            swiftSettings: [.treatAllWarnings(as: .error)],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        // Official llama.cpp release b12110 (source cd959bae99ff4bed22bef2604f45241c09bbb8c8), the
        // runtime both curated local text models were verified on. A dynamic framework: build.sh
        // embeds and signs it inside the app like Sparkle.
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12110/llama-b12110-xcframework.zip",
            checksum: "fca702506b04cba11c7f1226056371d16ddfa80e1248da979166a1eec36c415f"),
        .testTarget(
            name: "VikyVoiceTests",
            dependencies: [
                "VikyVoice",
                "KeyboardShortcuts",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "VikyEngineCore", package: "viky-engine"),
                .product(name: "VikyEngineAppleAudio", package: "viky-engine"),
                .product(name: "VikyEngineAppleSTT", package: "viky-engine"),
                .product(name: "VikyEngineAppleTTS", package: "viky-engine"),
                .product(name: "VikyEngineAppleSupport", package: "viky-engine"),
                .product(name: "VikyEngineAppleMeeting", package: "viky-engine"),
                .product(name: "VikyRust", package: "VikyRust"),
                .product(name: "VikyRustAppleMeeting", package: "VikyRust"),
                "llama",
            ],
            sources: performanceSources,
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
