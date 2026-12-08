// swift-tools-version: 5.9
import PackageDescription

// 如果以后 ios/App 切到 SPM（Capacitor 7 支持），这个名字必须和
// Capacitor CLI 的 fixName("yb-speech") 一致：YbSpeech
let package = Package(
    name: "YbSpeech",
    platforms: [.iOS(.v14)],
    products: [
        .library(
            name: "YbSpeech",
            targets: ["YbSpeechPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/ionic-team/capacitor-swift-pm.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "YbSpeechPlugin",
            dependencies: [
                .product(name: "Capacitor", package: "capacitor-swift-pm")
            ],
            path: "ios/Sources/YbSpeechPlugin")
    ]
)
