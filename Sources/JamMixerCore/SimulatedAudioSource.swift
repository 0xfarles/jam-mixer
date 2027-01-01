import Foundation

public enum SimulatedSourceKind: String, CaseIterable, Identifiable, Sendable {
    case guitarArpeggio = "sim_guitar_arpeggio"
    case guideHarmonicPad = "sim_guide_pad"
    case stereoSineMinus18dB = "sim_sine_stereo"
    case leftOnlyToneMinus12dB = "sim_left_only"
    case rightOnlyToneMinus12dB = "sim_right_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .guitarArpeggio:
            return "Sim Guitar · Plucked Riff (-6 dBFS)"
        case .guideHarmonicPad:
            return "Sim Guide · Warm Chord Pad (-8 dBFS)"
        case .stereoSineMinus18dB:
            return "Sim Calibration · 440 Hz Stereo (-18 dBFS)"
        case .leftOnlyToneMinus12dB:
            return "Sim Check · Left Only 330 Hz (-12 dBFS)"
        case .rightOnlyToneMinus12dB:
            return "Sim Check · Right Only 550 Hz (-12 dBFS)"
        }
    }
}

public enum SimulatedAudioSource {
    /// Generates a loop-seamless 48 kHz stereo PCM buffer outside the audio callback.
    public static func makeBuffer(kind: SimulatedSourceKind) -> StereoPCMBuffer {
        let sr = AudioConstants.sampleRateDouble
        switch kind {
        case .stereoSineMinus18dB:
            let frames = AudioConstants.sampleRate // 1.0 s = exact integer cycles for 440 Hz
            let amp = Float(DSPMath.dbToLinear(-18.0))
            return StereoPCMBuffer(frameCount: frames, label: kind.displayName) { left, right, count in
                for i in 0..<count {
                    let phase = 2.0 * Double.pi * 440.0 * Double(i) / sr
                    let s = Float(sin(phase)) * amp
                    left[i] = s
                    right[i] = s
                }
            }

        case .leftOnlyToneMinus12dB:
            let frames = AudioConstants.sampleRate
            let amp = Float(DSPMath.dbToLinear(-12.0))
            return StereoPCMBuffer(frameCount: frames, label: kind.displayName) { left, right, count in
                for i in 0..<count {
                    let phase = 2.0 * Double.pi * 330.0 * Double(i) / sr
                    left[i] = Float(sin(phase)) * amp
                    right[i] = 0.0
                }
            }

        case .rightOnlyToneMinus12dB:
            let frames = AudioConstants.sampleRate
            let amp = Float(DSPMath.dbToLinear(-12.0))
            return StereoPCMBuffer(frameCount: frames, label: kind.displayName) { left, right, count in
                for i in 0..<count {
                    let phase = 2.0 * Double.pi * 550.0 * Double(i) / sr
                    left[i] = 0.0
                    right[i] = Float(sin(phase)) * amp
                }
            }

        case .guitarArpeggio:
            // 8.0 seconds, 16 eighth-note plucks over Dm9 -> G13 turnaround
            let durationSeconds = 8.0
            let frames = Int(durationSeconds * sr)
            let notesHz: [Double] = [
                293.66, 349.23, 440.00, 523.25, 659.25, 523.25, 440.00, 349.23,
                196.00, 293.66, 349.23, 493.88, 659.25, 493.88, 392.00, 329.63
            ]
            let stepFrames = frames / notesHz.count
            let peakTarget = DSPMath.dbToLinear(-6.0)

            return StereoPCMBuffer(frameCount: frames, label: kind.displayName) { left, right, count in
                var maxAbs = 1e-6
                for i in 0..<count {
                    let stepIdx = min(i / stepFrames, notesHz.count - 1)
                    let localFrame = i - stepIdx * stepFrames
                    let t = Double(localFrame) / sr
                    let freq = notesHz[stepIdx]

                    // Fast pluck attack (3 ms) + natural string harmonic decay
                    let attack = min(1.0, t / 0.003)
                    let bodyEnv = exp(-t * 4.2)
                    let brightEnv = exp(-t * 11.0)
                    let seamFade: Double = {
                        let rem = Double(stepFrames - localFrame) / sr
                        return rem < 0.008 ? (rem / 0.008) : 1.0
                    }()

                    let h1 = sin(2.0 * Double.pi * freq * t)
                    let h2 = 0.42 * sin(2.0 * Double.pi * (freq * 2.0) * t + 0.3)
                    let h3 = 0.22 * brightEnv * sin(2.0 * Double.pi * (freq * 3.0) * t + 0.7)
                    let h4 = 0.10 * brightEnv * sin(2.0 * Double.pi * (freq * 4.0) * t + 1.1)

                    let mono = attack * bodyEnv * seamFade * (h1 + h2 + h3 + h4)
                    // Subtle stereo cabinet spread
                    let panOffset = 0.06 * sin(2.0 * Double.pi * 0.5 * (Double(i) / sr))
                    let lSample = mono * (0.95 + panOffset)
                    let rSample = mono * (0.95 - panOffset)
                    maxAbs = max(maxAbs, abs(lSample), abs(rSample))
                    left[i] = Float(lSample)
                    right[i] = Float(rSample)
                }

                let norm = Float(peakTarget / maxAbs)
                for i in 0..<count {
                    left[i] *= norm
                    right[i] *= norm
                }
            }

        case .guideHarmonicPad:
            // 8.0 seconds, 4 warm Rhodes-like chords (2.0 s each) with softseam envelope
            let durationSeconds = 8.0
            let frames = Int(durationSeconds * sr)
            let chords: [[Double]] = [
                [146.83, 261.63, 329.63, 349.23, 440.00], // Dm9
                [196.00, 246.94, 329.63, 349.23, 440.00], // G13
                [130.81, 246.94, 293.66, 329.63, 392.00], // Cmaj9
                [110.00, 220.00, 277.18, 329.63, 392.00]  // A7
            ]
            let chordFrames = frames / chords.count
            let peakTarget = DSPMath.dbToLinear(-8.0)

            return StereoPCMBuffer(frameCount: frames, label: kind.displayName) { left, right, count in
                var maxAbs = 1e-6
                for i in 0..<count {
                    let chordIdx = min(i / chordFrames, chords.count - 1)
                    let localFrame = i - chordIdx * chordFrames
                    let localT = Double(localFrame) / sr
                    let chordDur = Double(chordFrames) / sr

                    // Smooth cosine cross-envelope per chord so chord & loop boundaries are click-free
                    let fadeIn = localT < 0.04 ? 0.5 * (1.0 - cos(Double.pi * localT / 0.04)) : 1.0
                    let rem = chordDur - localT
                    let fadeOut = rem < 0.06 ? 0.5 * (1.0 - cos(Double.pi * max(0.0, rem) / 0.06)) : 1.0
                    let sustainDecay = 0.72 + 0.28 * exp(-localT * 1.1)
                    let env = fadeIn * fadeOut * sustainDecay

                    var sumL = 0.0
                    var sumR = 0.0
                    let globalT = Double(i) / sr
                    for (vIdx, freq) in chords[chordIdx].enumerated() {
                        let weight = vIdx == 0 ? 0.40 : 0.22
                        // Gentle stereo tine chorus detune (+/- 0.35 Hz)
                        let sL = sin(2.0 * Double.pi * (freq - 0.18) * globalT)
                            + 0.15 * sin(2.0 * Double.pi * (freq * 2.0) * globalT)
                        let sR = sin(2.0 * Double.pi * (freq + 0.18) * globalT + 0.4)
                            + 0.15 * sin(2.0 * Double.pi * (freq * 2.0) * globalT + 0.4)
                        sumL += weight * sL
                        sumR += weight * sR
                    }

                    let lSample = env * sumL
                    let rSample = env * sumR
                    maxAbs = max(maxAbs, abs(lSample), abs(rSample))
                    left[i] = Float(lSample)
                    right[i] = Float(rSample)
                }

                let norm = Float(peakTarget / maxAbs)
                for i in 0..<count {
                    left[i] *= norm
                    right[i] *= norm
                }
            }
        }
    }
}
