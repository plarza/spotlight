// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Spotlight",
    platforms: [.macOS("27.0")],
    dependencies: [
        // libwebp, compiled into the app: ImageIO on macOS 27 still cannot
        // encode WebP (CGImageDestinationCopyTypeIdentifiers lists no webp).
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0"),
        // Settings, movement, type and colour, as in every aza app: ./deps.sh unpacks it.
        .package(path: ".deps/ui"),
    ],
    targets: [
        // Declarations for the window-server, accessibility and HID calls that
        // the public SDK leaves out.
        .systemLibrary(name: "Private", path: "Sources/Private"),
        // Speech to text: transcribe.cpp, which ./deps.sh builds.
        .systemLibrary(name: "Transcribe", path: "Sources/Transcribe"),
        // What reads meaning: llama.cpp, from there too.
        .systemLibrary(name: "Llama", path: "Sources/Llama"),
        // The file index: no AppKit in it, so it can be tested and measured without an app.
        .target(name: "CFiles", path: "Sources/CFiles", cSettings: [.unsafeFlags(["-O3"])]),
        .target(name: "Files", dependencies: ["CFiles"], path: "Sources/Files"),
        .executableTarget(name: "files-lab", dependencies: ["Files"], path: "Lab/files"),
        .executableTarget(
            name: "Spotlight",
            dependencies: ["Private", "Transcribe", "Llama", "Files", .product(name: "libwebp", package: "libwebp-Xcode"), .product(name: "AzaSystem", package: "ui")],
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
                .unsafeFlags(["-L", Context.packageDirectory + "/.deps/transcribe/lib"]),
                .linkedLibrary("c++"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("Accelerate"),
                .linkedFramework("SkyLight"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
