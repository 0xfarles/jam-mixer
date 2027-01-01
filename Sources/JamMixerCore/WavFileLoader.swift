import Foundation

public enum WavLoadError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound(path: String)
    case unreadableFile(path: String, reason: String)
    case notRiffWave(label: String)
    case missingFormatChunk(label: String)
    case missingDataChunk(label: String)
    case unsupportedEncoding(formatTag: UInt16, bitsPerSample: UInt16)
    case unsupportedSampleRate(found: Int, expected: Int)
    case unsupportedChannelCount(found: Int, expected: Int)
    case emptyAudio(label: String)
    case corruptDataChunk(reason: String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "File not found: \((path as NSString).lastPathComponent)"
        case .unreadableFile(let path, let reason):
            return "Cannot read \((path as NSString).lastPathComponent): \(reason)"
        case .notRiffWave(let label):
            return "Invalid WAV header in \(label) (expected RIFF/WAVE)"
        case .missingFormatChunk(let label):
            return "Missing WAV fmt chunk in \(label)"
        case .missingDataChunk(let label):
            return "Missing WAV audio data chunk in \(label)"
        case .unsupportedEncoding(let tag, let bits):
            return "Unsupported WAV encoding (tag \(tag), \(bits)-bit; requires uncompressed PCM)"
        case .unsupportedSampleRate(let found, let expected):
            return "Unsupported sample rate \(found) Hz (requires \(expected) Hz stereo PCM)"
        case .unsupportedChannelCount(let found, let expected):
            return "Unsupported channel count (\(found) ch; requires \(expected)-channel stereo)"
        case .emptyAudio(let label):
            return "WAV file \(label) contains zero audio frames"
        case .corruptDataChunk(let reason):
            return "Corrupt WAV data: \(reason)"
        }
    }
}

public enum WavFileLoader {
    private static let extensibleSubFormatTail: [UInt8] = [
        0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71
    ]

    /// Decodes a 48 kHz 2-channel uncompressed PCM WAV outside the audio callback.
    /// Rejects non-48 kHz, non-stereo, compressed, missing, or truncated files loudly without resampling.
    public static func load(url: URL) throws -> StereoPCMBuffer {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw WavLoadError.fileNotFound(path: path)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw WavLoadError.unreadableFile(path: path, reason: error.localizedDescription)
        }
        return try load(data: data, label: url.lastPathComponent)
    }

    public static func load(data: Data, label: String) throws -> StereoPCMBuffer {
        guard data.count >= 12 else {
            throw WavLoadError.notRiffWave(label: label)
        }

        return try data.withUnsafeBytes { raw -> StereoPCMBuffer in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                throw WavLoadError.notRiffWave(label: label)
            }

            func readFourCC(_ offset: Int) -> String {
                let slice = UnsafeBufferPointer(start: base.advanced(by: offset), count: 4)
                return String(decoding: slice, as: UTF8.self)
            }

            func readU16LE(_ offset: Int) -> UInt16 {
                let b0 = UInt16(base[offset])
                let b1 = UInt16(base[offset + 1]) << 8
                return b0 | b1
            }

            func readU32LE(_ offset: Int) -> UInt32 {
                let b0 = UInt32(base[offset])
                let b1 = UInt32(base[offset + 1]) << 8
                let b2 = UInt32(base[offset + 2]) << 16
                let b3 = UInt32(base[offset + 3]) << 24
                return b0 | b1 | b2 | b3
            }

            guard readFourCC(0) == "RIFF", readFourCC(8) == "WAVE" else {
                throw WavLoadError.notRiffWave(label: label)
            }

            var resolvedFormatTag: UInt16?
            var channels: UInt16 = 0
            var sampleRate: UInt32 = 0
            var bitsPerSample: UInt16 = 0

            var dataPayloadOffset: Int?
            var dataPayloadSize: Int = 0

            var cursor = 12
            while cursor + 8 <= data.count {
                let chunkID = readFourCC(cursor)
                let chunkSize = Int(readU32LE(cursor + 4))
                let payloadStart = cursor + 8
                let payloadEnd = payloadStart + chunkSize

                if chunkID == "fmt " {
                    guard chunkSize >= 16, payloadEnd <= data.count else {
                        throw WavLoadError.corruptDataChunk(reason: "Truncated fmt chunk in \(label)")
                    }
                    let rawTag = readU16LE(payloadStart)
                    channels = readU16LE(payloadStart + 2)
                    sampleRate = readU32LE(payloadStart + 4)
                    bitsPerSample = readU16LE(payloadStart + 14)

                    if rawTag == 0xFFFE {
                        guard chunkSize >= 40 else {
                            throw WavLoadError.unsupportedEncoding(formatTag: rawTag, bitsPerSample: bitsPerSample)
                        }
                        let subTag = readU16LE(payloadStart + 24)
                        var guidMatches = true
                        for idx in 0..<12 {
                            if base[payloadStart + 26 + idx] != extensibleSubFormatTail[idx] {
                                guidMatches = false
                                break
                            }
                        }
                        resolvedFormatTag = guidMatches ? subTag : rawTag
                    } else {
                        resolvedFormatTag = rawTag
                    }
                } else if chunkID == "data" {
                    guard resolvedFormatTag != nil else {
                        throw WavLoadError.missingFormatChunk(label: label)
                    }
                    guard payloadEnd <= data.count else {
                        throw WavLoadError.corruptDataChunk(
                            reason: "Truncated data chunk (\(data.count - payloadStart) of \(chunkSize) bytes available)"
                        )
                    }
                    dataPayloadOffset = payloadStart
                    dataPayloadSize = chunkSize
                    break
                } else {
                    guard payloadEnd <= data.count else {
                        throw WavLoadError.corruptDataChunk(reason: "Chunk '\(chunkID)' extends past end of file")
                    }
                }

                let paddedChunkSize = chunkSize + (chunkSize & 1)
                cursor = payloadStart + paddedChunkSize
            }

            guard let formatTag = resolvedFormatTag else {
                throw WavLoadError.missingFormatChunk(label: label)
            }

            guard Int(sampleRate) == AudioConstants.sampleRate else {
                throw WavLoadError.unsupportedSampleRate(found: Int(sampleRate), expected: AudioConstants.sampleRate)
            }

            guard Int(channels) == AudioConstants.channelCount else {
                throw WavLoadError.unsupportedChannelCount(found: Int(channels), expected: AudioConstants.channelCount)
            }

            let isSupportedIntPCM = (formatTag == 1) && (bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32)
            let isSupportedFloatPCM = (formatTag == 3) && (bitsPerSample == 32)
            guard isSupportedIntPCM || isSupportedFloatPCM else {
                throw WavLoadError.unsupportedEncoding(formatTag: formatTag, bitsPerSample: bitsPerSample)
            }

            guard let dataStart = dataPayloadOffset else {
                throw WavLoadError.missingDataChunk(label: label)
            }

            let bytesPerSample = Int(bitsPerSample) / 8
            let bytesPerFrame = bytesPerSample * AudioConstants.channelCount
            guard dataPayloadSize % bytesPerFrame == 0 else {
                throw WavLoadError.corruptDataChunk(reason: "Data byte count (\(dataPayloadSize)) is not frame-aligned")
            }

            let frameCount = dataPayloadSize / bytesPerFrame
            guard frameCount > 0 else {
                throw WavLoadError.emptyAudio(label: label)
            }

            return StereoPCMBuffer(frameCount: frameCount, sampleRate: AudioConstants.sampleRate, label: label) { leftOut, rightOut, count in
                let src = base.advanced(by: dataStart)

                switch (formatTag, bitsPerSample) {
                case (1, 16):
                    let invScale: Float = 1.0 / 32768.0
                    for frame in 0..<count {
                        let byteIdx = frame * 4
                        let lU16 = UInt16(src[byteIdx]) | (UInt16(src[byteIdx + 1]) << 8)
                        let rU16 = UInt16(src[byteIdx + 2]) | (UInt16(src[byteIdx + 3]) << 8)
                        leftOut[frame] = Float(Int16(bitPattern: lU16)) * invScale
                        rightOut[frame] = Float(Int16(bitPattern: rU16)) * invScale
                    }

                case (1, 24):
                    let invScale: Float = 1.0 / 8388608.0
                    for frame in 0..<count {
                        let byteIdx = frame * 6
                        let lRaw = Int32(src[byteIdx]) | (Int32(src[byteIdx + 1]) << 8) | (Int32(Int8(bitPattern: src[byteIdx + 2])) << 16)
                        let rRaw = Int32(src[byteIdx + 3]) | (Int32(src[byteIdx + 4]) << 8) | (Int32(Int8(bitPattern: src[byteIdx + 5])) << 16)
                        leftOut[frame] = Float(lRaw) * invScale
                        rightOut[frame] = Float(rRaw) * invScale
                    }

                case (1, 32):
                    let invScale: Double = 1.0 / 2147483648.0
                    for frame in 0..<count {
                        let byteIdx = frame * 8
                        let lU32 = UInt32(src[byteIdx])
                            | (UInt32(src[byteIdx + 1]) << 8)
                            | (UInt32(src[byteIdx + 2]) << 16)
                            | (UInt32(src[byteIdx + 3]) << 24)
                        let rU32 = UInt32(src[byteIdx + 4])
                            | (UInt32(src[byteIdx + 5]) << 8)
                            | (UInt32(src[byteIdx + 6]) << 16)
                            | (UInt32(src[byteIdx + 7]) << 24)
                        leftOut[frame] = Float(Double(Int32(bitPattern: lU32)) * invScale)
                        rightOut[frame] = Float(Double(Int32(bitPattern: rU32)) * invScale)
                    }

                case (3, 32):
                    for frame in 0..<count {
                        let byteIdx = frame * 8
                        let lBits = UInt32(src[byteIdx])
                            | (UInt32(src[byteIdx + 1]) << 8)
                            | (UInt32(src[byteIdx + 2]) << 16)
                            | (UInt32(src[byteIdx + 3]) << 24)
                        let rBits = UInt32(src[byteIdx + 4])
                            | (UInt32(src[byteIdx + 5]) << 8)
                            | (UInt32(src[byteIdx + 6]) << 16)
                            | (UInt32(src[byteIdx + 7]) << 24)
                        let lVal = Float(bitPattern: lBits)
                        let rVal = Float(bitPattern: rBits)
                        leftOut[frame] = lVal.isFinite ? lVal : 0.0
                        rightOut[frame] = rVal.isFinite ? rVal : 0.0
                    }

                default:
                    break
                }
            }
        }
    }

    /// Encodes planar float channels into a standard 16-bit PCM WAV byte buffer (useful for tests & fixtures).
    public static func encode16BitWAVData(
        interleavedChannels: [[Float]],
        sampleRate: Int = AudioConstants.sampleRate
    ) -> Data {
        let numChannels = interleavedChannels.count
        let frameCount = interleavedChannels.first?.count ?? 0
        let bytesPerSample = 2
        let blockAlign = numChannels * bytesPerSample
        let byteRate = sampleRate * blockAlign
        let dataChunkSize = frameCount * blockAlign
        let riffChunkSize = 36 + dataChunkSize

        var out = Data(capacity: 44 + dataChunkSize)

        func appendASCII(_ str: String) {
            out.append(contentsOf: str.utf8)
        }
        func appendU16LE(_ val: UInt16) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func appendU32LE(_ val: UInt32) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendU32LE(UInt32(riffChunkSize))
        appendASCII("WAVE")

        appendASCII("fmt ")
        appendU32LE(16)
        appendU16LE(1) // PCM
        appendU16LE(UInt16(numChannels))
        appendU32LE(UInt32(sampleRate))
        appendU32LE(UInt32(byteRate))
        appendU16LE(UInt16(blockAlign))
        appendU16LE(16) // 16-bit

        appendASCII("data")
        appendU32LE(UInt32(dataChunkSize))

        for frame in 0..<frameCount {
            for ch in 0..<numChannels {
                let clamped = min(max(interleavedChannels[ch][frame], -1.0), 0.9999695)
                let scaled = Int16((clamped * 32768.0).rounded())
                var le = scaled.littleEndian
                withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
            }
        }
        return out
    }
}
