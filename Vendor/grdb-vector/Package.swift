// swift-tools-version:6.1

import PackageDescription

let package = Package(
    name: "GRDBVector",
    platforms: [
        .iOS(.v13),
        .macOS(.v10_15),
        .tvOS(.v13),
        .watchOS(.v7),
    ],
    products: [
        .library(name: "GRDB", targets: ["GRDB"]),
    ],
    targets: [
        .target(
            name: "SQLiteExtensions",
            path: "Sources/GRDBCustom/Sources/SQLiteExtensions",
            publicHeadersPath: "include",
            cSettings: [
                .define("SQLITE_ENABLE_FTS5"),
                .define("SQLITE_ENABLE_SNAPSHOT"),
                .unsafeFlags(["-w"]),
            ]
        ),
        .target(
            name: "GRDB",
            dependencies: ["SQLiteExtensions"],
            path: "Sources/GRDBCustom/GRDB",
            resources: [.copy("PrivacyInfo.xcprivacy")],
            swiftSettings: [
                .define("GRDBCUSTOMSQLITE"),
                .define("SQLITE_ENABLE_FTS5"),
                .define("SQLITE_ENABLE_SNAPSHOT"),
                .define("SQLITE_DISABLE_SNAPSHOT", .when(platforms: [.linux])),
                .unsafeFlags(["-suppress-warnings"]),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
