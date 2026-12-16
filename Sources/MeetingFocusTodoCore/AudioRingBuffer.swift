import Foundation

public final class AudioRingBuffer: @unchecked Sendable {
    public let sampleRate: Int
    public let capacitySamples: Int

    private let lock = NSLock()
    private var storage: [Float]
    private var writeIndex: Int = 0
    private var count: Int = 0

    public init(sampleRate: Int = 16_000, maxDurationSeconds: Double = 12.0) {
        self.sampleRate = max(1, sampleRate)
        self.capacitySamples = max(1, Int(Double(self.sampleRate) * max(1.0, maxDurationSeconds)))
        self.storage = Array(repeating: 0, count: self.capacitySamples)
    }

    public func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        if samples.count >= capacitySamples {
            let tailStart = samples.count - capacitySamples
            storage.replaceSubrange(0..<capacitySamples, with: samples[tailStart..<samples.count])
            writeIndex = 0
            count = capacitySamples
            return
        }

        let firstChunk = min(samples.count, capacitySamples - writeIndex)
        storage.replaceSubrange(writeIndex..<(writeIndex + firstChunk), with: samples[0..<firstChunk])
        let remaining = samples.count - firstChunk
        if remaining > 0 {
            storage.replaceSubrange(0..<remaining, with: samples[firstChunk..<samples.count])
        }

        writeIndex = (writeIndex + samples.count) % capacitySamples
        count = min(capacitySamples, count + samples.count)
    }

    public func append(floatPointer: UnsafePointer<Float>, count incomingCount: Int) {
        guard incomingCount > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        storage.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            if incomingCount >= capacitySamples {
                let tailOffset = incomingCount - capacitySamples
                base.update(from: floatPointer.advanced(by: tailOffset), count: capacitySamples)
                writeIndex = 0
                count = capacitySamples
                return
            }

            let firstChunk = min(incomingCount, capacitySamples - writeIndex)
            base.advanced(by: writeIndex).update(from: floatPointer, count: firstChunk)
            let remaining = incomingCount - firstChunk
            if remaining > 0 {
                base.update(from: floatPointer.advanced(by: firstChunk), count: remaining)
            }

            writeIndex = (writeIndex + incomingCount) % capacitySamples
            count = min(capacitySamples, count + incomingCount)
        }
    }

    public func append(int16Pointer: UnsafePointer<Int16>, count incomingCount: Int) {
        guard incomingCount > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        let scale: Float = 1.0 / 32768.0
        storage.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            if incomingCount >= capacitySamples {
                let tailOffset = incomingCount - capacitySamples
                let src = int16Pointer.advanced(by: tailOffset)
                for i in 0..<capacitySamples {
                    base[i] = Float(src[i]) * scale
                }
                writeIndex = 0
                count = capacitySamples
                return
            }

            let firstChunk = min(incomingCount, capacitySamples - writeIndex)
            for i in 0..<firstChunk {
                base[writeIndex + i] = Float(int16Pointer[i]) * scale
            }
            let remaining = incomingCount - firstChunk
            if remaining > 0 {
                let src = int16Pointer.advanced(by: firstChunk)
                for i in 0..<remaining {
                    base[i] = Float(src[i]) * scale
                }
            }

            writeIndex = (writeIndex + incomingCount) % capacitySamples
            count = min(capacitySamples, count + incomingCount)
        }
    }

    public func recentSamples(seconds: Double) -> [Float] {
        recentSamples(durationSeconds: seconds, endingSecondsAgo: 0)
    }

    /// Extracts up to `durationSeconds` of audio ending `endingSecondsAgo` before the latest write head,
    /// allowing commit-time speaker verification to trim trailing silence pauses cleanly.
    public func recentSamples(durationSeconds: Double, endingSecondsAgo: Double) -> [Float] {
        let requested = max(0, Int(Double(sampleRate) * durationSeconds))
        let skipTail = max(0, Int(Double(sampleRate) * endingSecondsAgo))
        guard requested > 0 else { return [] }

        lock.lock()
        defer { lock.unlock() }

        guard count > skipTail else { return [] }
        let availableBeforeTail = count - skipTail
        let takeCount = min(requested, availableBeforeTail)
        guard takeCount > 0 else { return [] }

        var end = writeIndex - skipTail
        while end < 0 { end += capacitySamples }
        end %= capacitySamples

        var start = end - takeCount
        while start < 0 { start += capacitySamples }

        if start + takeCount <= capacitySamples {
            return Array(storage[start..<(start + takeCount)])
        } else {
            let firstPart = storage[start..<capacitySamples]
            let secondPart = storage[0..<(takeCount - firstPart.count)]
            var output: [Float] = []
            output.reserveCapacity(takeCount)
            output.append(contentsOf: firstPart)
            output.append(contentsOf: secondPart)
            return output
        }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        writeIndex = 0
        count = 0
    }
}

public struct VoicedAudioExtraction: Sendable {
    public let samples: [Float]
    public let effectiveThreshold: Float
    public let noiseFloorRMS: Float
    public let peakSpeechRMS: Float

    public init(
        samples: [Float],
        effectiveThreshold: Float,
        noiseFloorRMS: Float,
        peakSpeechRMS: Float
    ) {
        self.samples = samples
        self.effectiveThreshold = effectiveThreshold
        self.noiseFloorRMS = noiseFloorRMS
        self.peakSpeechRMS = peakSpeechRMS
    }
}

public enum SpeechActivityFilter {
    /// Extracts voiced audio frames using RMS energy gating with small pre/post hangover padding
    /// so speaker embeddings are not diluted by silent pauses.
    public static func extractVoicedSamples(
        from samples: [Float],
        sampleRate: Int = 16_000,
        frameDurationMs: Int = 20,
        rmsThreshold: Float = 0.012,
        hangoverFrames: Int = 5,
        relativePeakRatio: Float = 0.0,
        noiseFloorMultiplier: Float = 0.0
    ) -> [Float] {
        extractVoicedAudio(
            from: samples,
            sampleRate: sampleRate,
            frameDurationMs: frameDurationMs,
            rmsThreshold: rmsThreshold,
            hangoverFrames: hangoverFrames,
            relativePeakRatio: relativePeakRatio,
            noiseFloorMultiplier: noiseFloorMultiplier
        ).samples
    }

    /// Extracts voiced audio frames along with ambient noise floor / speech energy diagnostics.
    /// When `noiseFloorMultiplier > 0`, lifts the gate above elevated ambient room hum ONLY when
    /// a clear speech-vs-noise contrast exists (`p90 >= max(rmsThreshold * 2.0, p15 * 2.8)`),
    /// preventing continuous speech or soft voices from ever being clipped.
    public static func extractVoicedAudio(
        from samples: [Float],
        sampleRate: Int = 16_000,
        frameDurationMs: Int = 20,
        rmsThreshold: Float = 0.012,
        hangoverFrames: Int = 5,
        relativePeakRatio: Float = 0.0,
        noiseFloorMultiplier: Float = 0.0
    ) -> VoicedAudioExtraction {
        let frameSize = max(1, sampleRate * frameDurationMs / 1000)
        let frameCount = samples.count / frameSize
        guard frameCount > 0 else {
            return VoicedAudioExtraction(
                samples: [],
                effectiveThreshold: rmsThreshold,
                noiseFloorRMS: 0,
                peakSpeechRMS: 0
            )
        }

        var frameRMS = [Float](repeating: 0, count: frameCount)
        for frame in 0..<frameCount {
            let start = frame * frameSize
            let end = start + frameSize
            var sumSq: Float = 0
            for i in start..<end {
                let s = samples[i]
                sumSq += s * s
            }
            frameRMS[frame] = sqrt(sumSq / Float(frameSize))
        }

        let sorted = frameRMS.sorted()
        let p15Index = min(frameCount - 1, max(0, Int(Float(frameCount - 1) * 0.15)))
        let p85Index = min(frameCount - 1, max(0, Int(Float(frameCount - 1) * 0.85)))
        let p90Index = min(frameCount - 1, max(0, Int(Float(frameCount - 1) * 0.90)))
        let p15RMS = sorted[p15Index]
        let p85RMS = sorted[p85Index]
        let p90RMS = sorted[p90Index]

        var effectiveThreshold = rmsThreshold
        if relativePeakRatio > 0 {
            effectiveThreshold = min(0.04, max(effectiveThreshold, p85RMS * relativePeakRatio))
        }
        if noiseFloorMultiplier > 0,
           p15RMS > rmsThreshold * 0.5,
           p90RMS >= max(rmsThreshold * 2.0, p15RMS * 2.8) {
            let noiseAdapted = min(0.035, min(p90RMS * 0.25, p15RMS * noiseFloorMultiplier))
            effectiveThreshold = max(effectiveThreshold, noiseAdapted)
        }

        var active = Array(repeating: false, count: frameCount)
        for frame in 0..<frameCount where frameRMS[frame] >= effectiveThreshold {
            active[frame] = true
        }

        // Expand active mask by hangoverFrames on both sides to keep natural syllable edges
        var keep = active
        for frame in 0..<frameCount where active[frame] {
            let lo = max(0, frame - hangoverFrames)
            let hi = min(frameCount - 1, frame + hangoverFrames)
            for idx in lo...hi {
                keep[idx] = true
            }
        }

        var result: [Float] = []
        result.reserveCapacity(samples.count)
        for frame in 0..<frameCount where keep[frame] {
            let start = frame * frameSize
            result.append(contentsOf: samples[start..<(start + frameSize)])
        }
        return VoicedAudioExtraction(
            samples: result,
            effectiveThreshold: effectiveThreshold,
            noiseFloorRMS: p15RMS,
            peakSpeechRMS: p90RMS
        )
    }

    /// Returns the trailing `tailSeconds` of already-extracted voiced samples when total voiced
    /// duration is at least `minTotalSeconds`, isolating a newly spoken trigger keyword from a
    /// different speaker who was talking immediately beforehand.
    public static func trailingVoicedSlice(
        from voicedSamples: [Float],
        sampleRate: Int = 16_000,
        tailSeconds: Double = 0.80,
        minTotalSeconds: Double = 1.10
    ) -> [Float]? {
        let minSamples = Int(Double(sampleRate) * minTotalSeconds)
        let tailSamples = Int(Double(sampleRate) * tailSeconds)
        guard tailSamples > 0, voicedSamples.count >= minSamples, voicedSamples.count > tailSamples else {
            return nil
        }
        return Array(voicedSamples.suffix(tailSamples))
    }

    /// Splits voiced enrollment audio into up to `maxSegments` overlapping clips so we can build
    /// a stable averaged speaker embedding centroid.
    public static func splitForEnrollment(
        voicedSamples: [Float],
        sampleRate: Int = 16_000,
        segmentSeconds: Double = 2.5,
        maxSegments: Int = 3
    ) -> [[Float]] {
        let minSegmentSamples = max(1, sampleRate) // at least 1.0s
        guard voicedSamples.count >= minSegmentSamples else { return [] }

        let targetSamples = max(minSegmentSamples, Int(Double(sampleRate) * segmentSeconds))
        if voicedSamples.count <= targetSamples || maxSegments <= 1 {
            return [voicedSamples]
        }

        let segmentCount = min(maxSegments, max(2, voicedSamples.count / (targetSamples / 2)))
        let maxStart = voicedSamples.count - targetSamples
        guard segmentCount > 1, maxStart > 0 else { return [voicedSamples] }

        var segments: [[Float]] = []
        segments.reserveCapacity(segmentCount)
        for idx in 0..<segmentCount {
            let start = (idx * maxStart) / (segmentCount - 1)
            segments.append(Array(voicedSamples[start..<(start + targetSamples)]))
        }
        return segments
    }
}
