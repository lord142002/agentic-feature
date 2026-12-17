// swift-tools-version: 5.8

import PackageDescription
import Foundation

// Keep the distribution build free of the developer preview's dynamic framework.
let realtime = ProcessInfo.processInfo.environment["BIBBLES_WEBRTC"] == "1"
let mediaTargets: [Target] = realtime ? [
    .binaryTarget(name: "WebRTC",
                  url: "https://github.com/stasel/WebRTC/releases/download/159.0.0/WebRTC-M159.xcframework.zip",
                  checksum: "34c3be7fbb40818e1f56215d58998811771692c8324d4583a1237ecc6fbaffa7")
] : []

let package = Package(
    name: "Bibbles",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Bibbles", targets: ["BibblesApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/supabase/supabase-swift.git", exact: "2.55.3"),
        .package(url: "https://github.com/PostHog/posthog-ios.git", exact: "3.92.0")
    ],
    targets: [
        .executableTarget(
            name: "BibblesApp",
            dependencies: [
                .product(name: "Auth", package: "supabase-swift"),
                .product(name: "PostHog", package: "posthog-ios")
            ] + (realtime ? [.target(name: "WebRTC")] : []),
            path: "Sources/BibblesApp",
            swiftSettings: realtime ? [.define("BIBBLES_WEBRTC")] : [],
            linkerSettings: realtime ? [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])] : []
        ),
        .testTarget(
            name: "BibblesAppTests",
            dependencies: ["BibblesApp"],
            path: "Tests/BibblesAppTests",
            swiftSettings: realtime ? [.define("BIBBLES_WEBRTC")] : []
        )
    ] + mediaTargets
)
