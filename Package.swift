// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "mac-tool",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "mac-tool", targets: ["MacToolApp"]),
        .executable(name: "mac-tool-finder-sync", targets: ["MacToolFinderSync"]),
        .library(name: "MacToolCore", targets: ["MacToolCore"]),
        .library(name: "MacToolBridge", targets: ["MacToolBridge"])
    ],
    dependencies: [
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", from: "1.8.4"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.3.0"),
        .package(url: "https://github.com/LebJe/TOMLKit.git", from: "0.6.0"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.7.1"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", from: "5.1.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", .upToNextMajor(from: "7.10.0")),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", .upToNextMajor(from: "2.9.0"))
    ],
    targets: [
        .target(name: "CVaporBcrypt"),
        .target(name: "CQRCode"),
        .target(
            name: "DDCBackend",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-fmodules"])
            ],
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreDisplay"),
                .linkedFramework("Foundation"),
                .linkedFramework("IOKit")
            ]
        ),
        .target(
            name: "MacToolCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "MacToolBridge",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "MacToolApp",
            dependencies: [
                "DDCBackend",
                "CVaporBcrypt",
                "CQRCode",
                .product(name: "CryptoSwift", package: "CryptoSwift"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "TOMLKit", package: "TOMLKit"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "PhoneNumberKit", package: "PhoneNumberKit"),
                "MacToolCore",
                "MacToolBridge",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Sparkle", package: "Sparkle")
            ],
            resources: [
                .process("Resources"),
                .copy("DeveloperTools")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreServices"),
                .linkedFramework("CoreSpotlight"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "MacToolFinderSync",
            dependencies: ["MacToolBridge", "MacToolCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("FinderSync")
            ]
        ),
        .testTarget(
            name: "MacToolAppTests",
            dependencies: ["MacToolApp", "MacToolCore", "MacToolBridge", .product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("Fixtures")]
        )
    ]
)
