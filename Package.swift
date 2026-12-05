// swift-tools-version: 6.0
//
// DSLoadKit : toute la logique de DSLoad qui ne dépend pas de l'interface
// (client API Synology, authentification OTP, modèles, analyse des liens,
// boîte de réception partagée avec les extensions).
//
// Le paquet compile aussi sous Linux pour pouvoir lancer `swift test` sans Mac ;
// le code propre à Apple (Trousseau, épinglage TLS) est isolé derrière
// `#if canImport(Security)`.

import PackageDescription

let package = Package(
    name: "DSLoadKit",
    defaultLocalization: "fr",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "DSLoadKit", targets: ["DSLoadKit"]),
    ],
    targets: [
        .target(name: "DSLoadKit"),
        .testTarget(name: "DSLoadKitTests", dependencies: ["DSLoadKit"]),
    ]
)
