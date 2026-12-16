import Foundation

public enum SpeakerHelperRequest: Codable, Equatable, Sendable {
    case enroll(audioPath: String, sampleRate: Int)
    case verify(audioPath: String, sampleRate: Int, profile: VoiceprintProfile, threshold: Float)
}

public struct SpeakerHelperResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let profile: VoiceprintProfile?
    public let matched: Bool?
    public let score: Float?
    public let insufficientAudio: Bool?
    public let error: String?

    public init(
        ok: Bool,
        profile: VoiceprintProfile? = nil,
        matched: Bool? = nil,
        score: Float? = nil,
        insufficientAudio: Bool? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.profile = profile
        self.matched = matched
        self.score = score
        self.insufficientAudio = insufficientAudio
        self.error = error
    }
}

public enum PCMFloatFileCodec {
    public static func write(_ samples: [Float], to url: URL) throws {
        let data = samples.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }
        try data.write(to: url, options: [.atomic])
    }

    public static func read(from url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        let count = data.count / MemoryLayout<Float>.stride
        guard count > 0 else { return [] }
        return data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: Float.self)
            return Array(ptr.prefix(count))
        }
    }
}
