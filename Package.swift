// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BrotherCardWriter",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "BrotherUSBDriver",
            path: "Sources/BrotherUSBDriver",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOUSBHost"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "BrotherCardWriter",
            dependencies: ["BrotherUSBDriver"],
            path: "Sources/BrotherCardWriter",
            exclude: [
                "Info.plist",
                "Resources/AppIcon.icns",
                "Resources/AppIcon.iconset"
            ],
            resources: [
                .copy("Resources/card_template.bin")
            ]
        ),
        .executableTarget(
            name: "BrotherCardCLI",
            dependencies: ["BrotherUSBDriver"],
            path: "Sources/BrotherCardCLI"
        )
    ]
)
