// swift-tools-version: 6.0
//
// The same app as ios/PatataTube (XcodeGen), packaged for xtool so it can be
// built on Linux. Sources/PatataTube is a symlink to ../PatataTube/Sources;
// see ios/xtool/README.md.
import PackageDescription

let package = Package(
    name: "PatataTube",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "PatataTube", targets: ["PatataTube"]),
    ],
    dependencies: [
        .package(path: "../PatataTubeKit"),
        .package(url: "https://github.com/bitdriftlabs/capture-ios.git", from: "0.23.5"),
        .package(url: "https://github.com/getsentry/sentry-cocoa.git", from: "8.58.4"),
        .package(url: "https://github.com/pointfreeco/swift-clocks.git", from: "1.1.0"),
    ],
    targets: [
        .target(
            name: "PatataTube",
            dependencies: [
                .product(name: "PatataTubeKit", package: "PatataTubeKit"),
                .product(name: "Capture", package: "capture-ios"),
                .product(name: "Sentry", package: "sentry-cocoa"),
                .product(name: "Clocks", package: "swift-clocks"),
            ],
            // No actool or ibtool on Linux: build.sh turns the catalog's
            // images into loose PNGs and the plist into a static one.
            exclude: ["Info.plist", "LaunchScreen.storyboard", "Assets.xcassets"]
        ),
    ]
)
