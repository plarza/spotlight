// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Spotlight",
    platforms: [.macOS("27.0")],
    dependencies: [
        // libwebp, compiled into the app: ImageIO on macOS cannot encode WebP.
        .package(url: "https://github.com/SDWebImage/libwebp-Xcode.git", exact: "1.6.0")
    ],
    targets: [
        // Declarations for the window-server, accessibility and HID calls that
        // the public SDK leaves out.
        .systemLibrary(name: "Private", path: "Sources/Private"),
        .executableTarget(
            name: "Spotlight",
            dependencies: ["Private", .product(name: "libwebp", package: "libwebp-Xcode")],
            path: "Sources/Spotlight",
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")],
            linkerSettings: [
                .unsafeFlags(["-F", "/System/Library/PrivateFrameworks"]),
                .linkedFramework("SkyLight"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
