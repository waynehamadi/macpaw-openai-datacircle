// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "DatacircleOpenAI",
    platforms: [.macOS(.v10_15), .iOS(.v13), .tvOS(.v13), .watchOS(.v6), .visionOS(.v1)],
    products: [
        .library(name: "DatacircleOpenAI", targets: ["DatacircleOpenAI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/MacPaw/OpenAI.git", from: "0.4.5"),
    ],
    targets: [
        .target(name: "DatacircleOpenAI", dependencies: [.product(name: "OpenAI", package: "OpenAI")]),
        .testTarget(name: "DatacircleOpenAITests", dependencies: ["DatacircleOpenAI"]),
    ]
)
