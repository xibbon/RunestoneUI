// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import Foundation
import PackageDescription

let runestoneDependency: Package.Dependency
if ProcessInfo.processInfo.environment["XOGOT_LOCAL_RUNESTONE"] == "1" {
    runestoneDependency = .package(path: "../Runestone")
} else {
    runestoneDependency = .package(url: "https://github.com/xibbon/Runestone", branch: "main")
}

let package = Package(
    name: "RunestoneUI",
    defaultLocalization: "en",
    platforms: [.iOS(.v17)],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "RunestoneUI",
            targets: ["RunestoneUI"]),
    ],
    dependencies: [
        runestoneDependency
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "RunestoneUI",
            dependencies: [
                .product (name: "Runestone", package: "Runestone")
            ],
            resources: [.process("Resources")]),
        .testTarget(
            name: "RunestoneUITests",
            dependencies: ["RunestoneUI"]),
    ]
)
