// swift-tools-version: 5.9
import PackageDescription

let package = Package(
	name: "QuoteWatchMenuBar",
	platforms: [
		.macOS(.v12),
	],
	targets: [
		.executableTarget(
			name: "QuoteWatchMenuBar",
			path: "Sources/QuoteWatchMenuBar"
		),
	]
)
