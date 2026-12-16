// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetingFocusTodo",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MeetingFocusTodoCore",
            targets: ["MeetingFocusTodoCore"]
        ),
        .executable(
            name: "MeetingFocusTodoApp",
            targets: ["MeetingFocusTodoApp"]
        ),
        .executable(
            name: "JotSpeakerHelper",
            targets: ["JotSpeakerHelper"]
        )
    ],
    targets: [
        .target(
            name: "CSherpaOnnxBridge",
            path: "Sources/CSherpaOnnxBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MeetingFocusTodoCore",
            path: "Sources/MeetingFocusTodoCore"
        ),
        .target(
            name: "SpeakerVerificationSherpa",
            dependencies: ["CSherpaOnnxBridge", "MeetingFocusTodoCore"],
            path: "Sources/SpeakerVerificationSherpa"
        ),
        .executableTarget(
            name: "MeetingFocusTodoApp",
            dependencies: ["MeetingFocusTodoCore"],
            path: "Sources/MeetingFocusTodoApp"
        ),
        .executableTarget(
            name: "JotSpeakerHelper",
            dependencies: ["MeetingFocusTodoCore", "SpeakerVerificationSherpa"],
            path: "Sources/JotSpeakerHelper"
        ),
        .testTarget(
            name: "MeetingFocusTodoCoreTests",
            dependencies: ["MeetingFocusTodoCore", "SpeakerVerificationSherpa"],
            path: "Tests/MeetingFocusTodoCoreTests"
        )
    ]
)
