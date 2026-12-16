import CSherpaOnnxBridge
import Darwin
import Foundation
import MeetingFocusTodoCore
import OSLog

public enum SpeakerExtractorError: LocalizedError {
    case libraryNotFound([String])
    case modelNotFound([String])
    case dlopenFailed(String)
    case missingSymbol(String)
    case extractorInitFailed
    case insufficientAudio

    public var errorDescription: String? {
        switch self {
        case .libraryNotFound:
            return "未找到开源声纹动态库（libsherpa-onnx-c-api.dylib），请先运行 scripts/fetch-voiceprint-deps.sh 或重新打包应用。"
        case .modelNotFound:
            return "未找到 3D-Speaker 声纹模型文件，请先运行 scripts/fetch-voiceprint-deps.sh 或重新打包应用。"
        case .dlopenFailed(let detail):
            return "加载 sherpa-onnx 动态库失败：\(detail)"
        case .missingSymbol(let symbol):
            return "sherpa-onnx 动态库缺少符号：\(symbol)"
        case .extractorInitFailed:
            return "初始化 3D-Speaker 声纹提取器失败。"
        case .insufficientAudio:
            return "有效人声时长不足，请靠近麦克风正常语速多说几秒。"
        }
    }
}

public protocol SpeakerEmbeddingExtracting: Sendable {
    var modelName: String { get }
    var embeddingDimension: Int { get }
    func extractEmbedding(from samples: [Float], sampleRate: Int) throws -> [Float]
}

public final class SherpaSpeakerExtractor: SpeakerEmbeddingExtracting, @unchecked Sendable {
    public static let defaultModelFileName = "3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
    private static let logger = Logger(subsystem: "com.local.MeetingFocusTodo", category: "SherpaSpeakerExtractor")

    private typealias CreateExtractorFn = @convention(c) (UnsafePointer<SherpaOnnxSpeakerEmbeddingExtractorConfig>) -> UnsafeRawPointer?
    private typealias DestroyExtractorFn = @convention(c) (UnsafeRawPointer?) -> Void
    private typealias DimFn = @convention(c) (UnsafeRawPointer?) -> Int32
    private typealias CreateStreamFn = @convention(c) (UnsafeRawPointer?) -> UnsafeRawPointer?
    private typealias DestroyStreamFn = @convention(c) (UnsafeRawPointer?) -> Void
    private typealias AcceptWaveformFn = @convention(c) (UnsafeRawPointer?, Int32, UnsafePointer<Float>?, Int32) -> Void
    private typealias InputFinishedFn = @convention(c) (UnsafeRawPointer?) -> Void
    private typealias IsReadyFn = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> Int32
    private typealias ComputeEmbeddingFn = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> UnsafePointer<Float>?
    private typealias DestroyEmbeddingFn = @convention(c) (UnsafePointer<Float>?) -> Void

    public let modelName: String
    public let embeddingDimension: Int

    private let lock = NSLock()
    private let onnxHandle: UnsafeMutableRawPointer?
    private let sherpaHandle: UnsafeMutableRawPointer
    private let extractorPtr: UnsafeRawPointer

    private let destroyExtractorFn: DestroyExtractorFn
    private let createStreamFn: CreateStreamFn
    private let destroyStreamFn: DestroyStreamFn
    private let acceptWaveformFn: AcceptWaveformFn
    private let inputFinishedFn: InputFinishedFn
    private let isReadyFn: IsReadyFn
    private let computeEmbeddingFn: ComputeEmbeddingFn
    private let destroyEmbeddingFn: DestroyEmbeddingFn

    public init(
        libraryDirectory: URL? = nil,
        modelURL: URL? = nil,
        numThreads: Int32 = 2
    ) throws {
        let resolvedLibDir = try libraryDirectory ?? Self.locateLibraryDirectory()
        let resolvedModelURL = try modelURL ?? Self.locateModelURL()
        self.modelName = resolvedModelURL.lastPathComponent

        let onnxPath = resolvedLibDir.appendingPathComponent("libonnxruntime.dylib").path
        let sherpaPath = resolvedLibDir.appendingPathComponent("libsherpa-onnx-c-api.dylib").path

        var loadedOnnx: UnsafeMutableRawPointer?
        if FileManager.default.fileExists(atPath: onnxPath) {
            loadedOnnx = dlopen(onnxPath, RTLD_NOW | RTLD_GLOBAL)
            if loadedOnnx == nil {
                let err = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
                Self.logger.error("Failed to dlopen libonnxruntime.dylib: \(err, privacy: .public)")
                throw SpeakerExtractorError.dlopenFailed(err)
            }
        }

        guard let loadedSherpa = dlopen(sherpaPath, RTLD_NOW | RTLD_LOCAL) else {
            let err = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            if let loadedOnnx { dlclose(loadedOnnx) }
            Self.logger.error("Failed to dlopen libsherpa-onnx-c-api.dylib: \(err, privacy: .public)")
            throw SpeakerExtractorError.dlopenFailed(err)
        }

        func loadSymbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let raw = dlsym(loadedSherpa, name) else {
                throw SpeakerExtractorError.missingSymbol(name)
            }
            return unsafeBitCast(raw, to: type)
        }

        do {
            let createExtractor: CreateExtractorFn = try loadSymbol("SherpaOnnxCreateSpeakerEmbeddingExtractor", as: CreateExtractorFn.self)
            let destroyExtractor: DestroyExtractorFn = try loadSymbol("SherpaOnnxDestroySpeakerEmbeddingExtractor", as: DestroyExtractorFn.self)
            let dimFn: DimFn = try loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorDim", as: DimFn.self)
            let createStream: CreateStreamFn = try loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorCreateStream", as: CreateStreamFn.self)
            let destroyStream: DestroyStreamFn = try loadSymbol("SherpaOnnxDestroyOnlineStream", as: DestroyStreamFn.self)
            let acceptWaveform: AcceptWaveformFn = try loadSymbol("SherpaOnnxOnlineStreamAcceptWaveform", as: AcceptWaveformFn.self)
            let inputFinished: InputFinishedFn = try loadSymbol("SherpaOnnxOnlineStreamInputFinished", as: InputFinishedFn.self)
            let isReady: IsReadyFn = try loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorIsReady", as: IsReadyFn.self)
            let computeEmbedding: ComputeEmbeddingFn = try loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding", as: ComputeEmbeddingFn.self)
            let destroyEmbedding: DestroyEmbeddingFn = try loadSymbol("SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding", as: DestroyEmbeddingFn.self)

            let createdExtractor: UnsafeRawPointer? = resolvedModelURL.path.withCString { modelCStr in
                "cpu".withCString { providerCStr in
                    var config = SherpaOnnxSpeakerEmbeddingExtractorConfig(
                        model: modelCStr,
                        num_threads: max(1, numThreads),
                        debug: 0,
                        provider: providerCStr
                    )
                    return createExtractor(&config)
                }
            }

            guard let extractor = createdExtractor else {
                throw SpeakerExtractorError.extractorInitFailed
            }

            let dim = Int(dimFn(extractor))
            guard dim > 0 else {
                destroyExtractor(extractor)
                throw SpeakerExtractorError.extractorInitFailed
            }

            self.onnxHandle = loadedOnnx
            self.sherpaHandle = loadedSherpa
            self.extractorPtr = extractor
            self.embeddingDimension = dim
            self.destroyExtractorFn = destroyExtractor
            self.createStreamFn = createStream
            self.destroyStreamFn = destroyStream
            self.acceptWaveformFn = acceptWaveform
            self.inputFinishedFn = inputFinished
            self.isReadyFn = isReady
            self.computeEmbeddingFn = computeEmbedding
            self.destroyEmbeddingFn = destroyEmbedding

            Self.logger.info("Loaded original FP32 3D-Speaker CAM++ model \(self.modelName, privacy: .public) (dim=\(dim, privacy: .public))")
        } catch {
            dlclose(loadedSherpa)
            if let loadedOnnx { dlclose(loadedOnnx) }
            throw error
        }
    }

    deinit {
        destroyExtractorFn(extractorPtr)
        dlclose(sherpaHandle)
        if let onnxHandle {
            dlclose(onnxHandle)
        }
    }

    public func extractEmbedding(from samples: [Float], sampleRate: Int = 16_000) throws -> [Float] {
        guard samples.count >= sampleRate / 3 else {
            throw SpeakerExtractorError.insufficientAudio
        }

        lock.lock()
        defer { lock.unlock() }

        guard let stream = createStreamFn(extractorPtr) else {
            throw SpeakerExtractorError.extractorInitFailed
        }
        defer { destroyStreamFn(stream) }

        samples.withUnsafeBufferPointer { buffer in
            acceptWaveformFn(stream, Int32(sampleRate), buffer.baseAddress, Int32(buffer.count))
        }
        inputFinishedFn(stream)

        guard isReadyFn(extractorPtr, stream) != 0,
              let rawVector = computeEmbeddingFn(extractorPtr, stream) else {
            throw SpeakerExtractorError.insufficientAudio
        }
        defer { destroyEmbeddingFn(rawVector) }

        let vector = Array(UnsafeBufferPointer(start: rawVector, count: embeddingDimension))
        return SpeakerSimilarity.l2Normalized(vector)
    }

    // MARK: - Resource Discovery

    public static func locateLibraryDirectory() throws -> URL {
        var candidates: [URL] = []

        if let frameworks = Bundle.main.privateFrameworksURL {
            candidates.append(frameworks)
        }
        if let executableURL = Bundle.main.executableURL {
            let contentsDir = executableURL.deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(contentsDir.appendingPathComponent("Frameworks", isDirectory: true))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("lib", isDirectory: true))
        }

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Vendor/sherpa-onnx/lib", isDirectory: true))

        for dir in candidates {
            let dylib = dir.appendingPathComponent("libsherpa-onnx-c-api.dylib")
            if FileManager.default.fileExists(atPath: dylib.path) {
                return dir
            }
        }

        throw SpeakerExtractorError.libraryNotFound(candidates.map(\.path))
    }

    public static func locateModelURL() throws -> URL {
        var candidates: [URL] = []

        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("models/\(defaultModelFileName)"))
            candidates.append(resources.appendingPathComponent(defaultModelFileName))
        }
        if let executableURL = Bundle.main.executableURL {
            let contentsDir = executableURL.deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(contentsDir.appendingPathComponent("Resources/models/\(defaultModelFileName)"))
        }

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        candidates.append(appSupport.appendingPathComponent("MeetingFocusTodo/models/\(defaultModelFileName)"))

        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Vendor/sherpa-onnx/models/\(defaultModelFileName)"))

        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }

        throw SpeakerExtractorError.modelNotFound(candidates.map(\.path))
    }
}
