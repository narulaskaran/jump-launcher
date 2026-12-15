// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Jump",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "JumpCore", targets: ["JumpCore"]),
        .executable(name: "Jump", targets: ["JumpApp"])
    ],
    targets: [
        .target(
            name: "JumpCore",
            dependencies: [],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "JumpApp",
            dependencies: ["JumpCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .unsafeFlags(
                    ["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", "Resources/Info.plist.dev"],
                    .when(configuration: .debug)
                )
            ]
        ),
        .testTarget(
            name: "JumpAppTests", dependencies: ["JumpApp"], swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "JumpCoreTests",
            dependencies: ["JumpCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
