// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CosetTypeset",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CosetTypeset", targets: ["CosetTypeset"]),
        .executable(name: "coset-bench", targets: ["TypesetBench"]),
    ],
    targets: [
        .target(name: "CosetTypeset", resources: [.copy("Typeset.sb"), .copy("Pages.sb")]),
        .executableTarget(name: "TypesetBench", dependencies: ["CosetTypeset"]),
        .testTarget(name: "CosetTypesetTests", dependencies: ["CosetTypeset"]),
    ]
)
