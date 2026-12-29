// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Bosun",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CBridge"),
        // Client for the Karabiner DriverKit virtual keyboard (vendored v9.0.0).
        .target(
            name: "VHIDClient",
            exclude: ["vendor/VERSION.txt"],
            cSettings: [.headerSearchPath("vendor/include")],
            cxxSettings: [
                .headerSearchPath("vendor/include"),
                .unsafeFlags(["-std=c++23", "-Wno-deprecated-declarations"]),
            ],
            linkerSettings: [.linkedFramework("Foundation"), .linkedFramework("IOKit"), .linkedLibrary("objc")]
        ),
        // Bosun <-> helper protocol, shared by both.
        .target(name: "BosunHelperKit", swiftSettings: [.swiftLanguageMode(.v5)]),
        // Root launch daemon: takes over keyboards and types through the virtual keyboard.
        .executableTarget(
            name: "BosunHelper",
            dependencies: ["VHIDClient", "BosunHelperKit", "CBridge"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "Bosun",
            dependencies: ["CBridge", "BosunHelperKit"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
