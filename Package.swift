// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Spotlight",
    platforms: [.macOS("27.0")],
    targets: [
        // Declarations for the window-server, accessibility and HID calls that
        // the public SDK leaves out.
        .systemLibrary(name: "Private", path: "Sources/Private"),
        // libavif with libaom's encoder, built by Scripts/avif.sh: ImageIO's
        // AVIF is 4:2:0 only, which smears coloured text in screenshots.
        .binaryTarget(name: "libavif", path: "Vendor/avif.xcframework"),
        .executableTarget(
            name: "Spotlight",
            dependencies: ["Private", "libavif"],
            path: "Sources/Spotlight",
            swiftSettings: [
                // Panels, menus and settings: the main actor, unless marked.
                // What runs elsewhere (the index build, OCR, previews, the
                // window watcher, input taps) is marked nonisolated.
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("MemberImportVisibility"),
            ],
            linkerSettings: [
                .unsafeFlags(["-F", "/System/Library/PrivateFrameworks"]),
                .linkedFramework("SkyLight"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
