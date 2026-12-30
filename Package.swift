// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Recapult",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "RecapultUI",
            targets: ["RecapultUI"]
        ),
        .executable(
            name: "Recapult",
            targets: ["Recapult"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit", from: "0.9.0"),
    ],
    targets: [
        .target(
            name: "RecapultUI",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
        .executableTarget(
            name: "Recapult",
            dependencies: ["RecapultUI"],
            resources: [.process("Assets.xcassets")]
        ),
        .executableTarget(
            name: "OnboardingSnapshot",
            dependencies: ["RecapultUI"]
        ),
        .executableTarget(
            name: "DownloadModels",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
            ]
        ),
    ]
)
