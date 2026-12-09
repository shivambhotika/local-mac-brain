// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Dowse",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "App", targets: ["App"]),
        .library(name: "Engine", targets: ["Engine"]),
        .library(name: "Models", targets: ["Models"]),
        .library(name: "Actions", targets: ["Actions"]),
        .library(name: "Evals", targets: ["Evals"]),
        .library(name: "DesignSystem", targets: ["DesignSystem"]),
        .library(name: "AppUI", targets: ["AppUI"]),
        .library(name: "Docs", targets: ["Docs"])
    ],
    dependencies: [
        .package(path: "Vendor/grdb-vector")
    ],
    targets: [
        .executableTarget(
            name: "ScreenshotTool",
            dependencies: ["AppUI", "DesignSystem", "Engine"],
            path: "ScreenshotTool"
        ),
        .executableTarget(
            name: "App",
            dependencies: ["Engine", "Models", "Actions", "AppUI", "DesignSystem"],
            path: "App"
        ),
        .target(
            name: "Engine",
            dependencies: [
                .product(name: "GRDB", package: "grdb-vector")
            ],
            path: "Engine"
        ),
        .target(
            name: "Models",
            path: "Models"
        ),
        .target(
            name: "Actions",
            dependencies: ["Engine"],
            path: "Actions"
        ),
        .target(
            name: "Evals",
            dependencies: ["Engine"],
            path: "Evals"
        ),
        .target(
            name: "DesignSystem",
            path: "DesignSystem"
        ),
        .target(
            name: "AppUI",
            dependencies: ["Engine", "DesignSystem"],
            path: "AppUI"
        ),
        .target(
            name: "Docs",
            path: "Docs",
            exclude: ["PRD.md", "SPEC.md", "DECISIONS.md", "BUGS.md", "DESIGN.md", "PRODUCT_DECISIONS.md", "ACCESSIBILITY.md", "design"],
            sources: ["DocsModule.swift"]
        ),
        .testTarget(
            name: "EngineTests",
            dependencies: [
                "Engine",
                .product(name: "GRDB", package: "grdb-vector")
            ],
            path: "Tests/EngineTests"
        )
    ]
)
