import Foundation
import OSLog

public protocol MarkdownFileStoring: Sendable {
    func load(from path: String) throws -> String
    func save(_ content: String, to path: String) throws
}

public struct LocalMarkdownFileStore: MarkdownFileStoring {
    private static let logger = Logger(subsystem: "com.local.MeetingFocusTodo", category: "MarkdownFileStore")

    public init() {}

    public func load(from path: String) throws -> String {
        let expandedPath = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        Self.logger.debug("Loading markdown file at \(url.lastPathComponent, privacy: .public)")

        guard FileManager.default.fileExists(atPath: url.path) else {
            return ""
        }

        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            Self.logger.error("Failed to load markdown file: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    public func save(_ content: String, to path: String) throws {
        let expandedPath = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        let directory = url.deletingLastPathComponent()

        Self.logger.debug("Saving markdown file at \(url.lastPathComponent, privacy: .public)")

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = content.data(using: .utf8) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            try data.write(to: url, options: [.atomic])
        } catch {
            Self.logger.error("Failed to save markdown file: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

public struct ConfigurationStore: Sendable {
    private static let logger = Logger(subsystem: "com.local.MeetingFocusTodo", category: "ConfigurationStore")
    public let fileURL: URL

    public init(fileURL: URL = ConfigurationStore.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("MeetingFocusTodo", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    public func load() -> AppConfiguration {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return AppConfiguration()
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            return try decoder.decode(AppConfiguration.self, from: data)
        } catch {
            Self.logger.error("Failed to decode configuration, falling back to defaults: \(error.localizedDescription, privacy: .public)")
            return AppConfiguration()
        }
    }

    public func save(_ configuration: AppConfiguration) throws {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(configuration)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            Self.logger.error("Failed to save configuration: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}
