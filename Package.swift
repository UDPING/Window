// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "Window", platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.21.0")],
    targets: [
        .target(name: "LoginPrompt"),
        .executableTarget(name: "Ask", dependencies: ["LoginPrompt"]),
        .executableTarget(name: "Window", dependencies: ["SwiftTerm"]),
        .testTarget(name: "WindowTests", dependencies: ["Window","LoginPrompt"])
    ])
