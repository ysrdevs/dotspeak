// Timing and parity check of the Core ML models from Swift. Not part of the app.
//
//   xcrun swiftc -O -o /tmp/transcribe-bench Scripts/convert/bench.swift
//   /tmp/transcribe-bench models/transcribe2-nano clip.wav [encoderUnits] [decoderUnits] [language] [mode] [suffix] [decoderSuffix]
//
// The first argument is the folder of either model (models/transcribe2-nano or models/transcribe2).
// units: ALL, CPU_AND_GPU, CPU_AND_NE, CPU_ONLY. language: en, de, ... or auto.
// mode: verbatim or clean. suffix: "" for Encoder/Decoder, "8" for Encoder8/Decoder8;
// decoderSuffix, when given, names the decoder on its own ("6" "8" is Encoder6 with Decoder8).
// The clip must be 16 kHz. No dither here. A clip longer than the model's window is cut as
// spec.json's "chunking" says and the times of its pieces are added up.
// Prints load and run times, the peak memory of the process (its own, and with the pages of the
// weight files counted), the token ids and the text.

import AVFoundation
import CoreML
import Foundation

let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args[1])
func arg(_ i: Int, _ fallback: String) -> String { args.count > i ? args[i] : fallback }
func units(_ s: String) -> MLComputeUnits {
    switch s {
    case "CPU_ONLY": return .cpuOnly
    case "CPU_AND_GPU": return .cpuAndGPU
    case "CPU_AND_NE": return .cpuAndNeuralEngine
    default: return .all
    }
}
func seconds(_ body: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
}
func load(_ name: String, _ u: MLComputeUnits) throws -> MLModel {
    let config = MLModelConfiguration()
    config.computeUnits = u
    var model: MLModel!
    let t = try seconds { model = try MLModel(contentsOf: dir.appendingPathComponent(name + ".mlmodelc"), configuration: config) }
    print(String(format: "load %@: %.2f s", name, t))
    return model
}
/// The most memory this process has held at once, in MB (what Activity Monitor calls its memory).
func peakMemory() -> Double {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return ok == 0 ? Double(info.ri_lifetime_max_phys_footprint) / 1_048_576 : -1
}
/// The most of this process that has been in RAM at once, in MB. Unlike peakMemory this counts the
/// pages of the weight files that were read in, which the system can drop again when it runs short.
func peakResident() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576
}

let spec = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("spec.json"))) as! [String: Any]
let vocab = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("vocab.json"))) as! [String]
let promptSpec = spec["prompt"] as! [String: Any]
let language = arg(5, "en")
let mode = arg(6, "verbatim")
var prompt = (promptSpec["prefix_ids"] as! [Int]).map(Int32.init)
prompt.append(Int32((promptSpec["mode_ids"] as! [String: Int])[mode]!))
prompt.append(Int32(language == "auto" ? promptSpec["auto_language_id"] as! Int : (promptSpec["language_ids"] as! [String: Int])[language]!))
let eos = Int32((spec["decoder"] as! [String: Any])["eos_id"] as! Int)
let maxTokens = (spec["decoder"] as! [String: Any])["max_tokens"] as! Int
let maxSamples = (spec["mel"] as! [String: Any])["max_samples"] as! Int
let chunking = spec["chunking"] as! [String: Any]
let searchSamples = chunking["search_samples"] as! Int
let energyWindow = chunking["energy_window_samples"] as! Int
let tokenizer = spec["tokenizer"] as! [String: Any]
let lastSpecial = tokenizer["last_special_id"] as! Int
let firstByte = tokenizer["byte_token_first_id"] as! Int

let suffix = arg(7, "")
let decoderSuffix = arg(8, suffix)
let frontend = try load("Frontend", .cpuOnly)
let encoder = try load("Encoder" + suffix, units(arg(3, "CPU_AND_GPU")))
let decoder = try load("Decoder" + decoderSuffix, units(arg(4, "CPU_AND_GPU")))
print(String(format: "peak memory after load: %.0f MB", peakMemory()))

// Audio: 16 kHz, first channel, as float.
let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[2]))
precondition(file.processingFormat.sampleRate == 16000, "16 kHz audio expected")
let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
try file.read(into: buffer)
let count = Int(buffer.frameLength)
let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: count))

// Pieces of at most maxSamples, cut at the quietest 0.1 s among the last 5 s of each stretch.
var pieces: [Range<Int>] = []
var start = 0
while start < count {
    if start + maxSamples >= count {
        pieces.append(start..<count)
        break
    }
    let lo = start + maxSamples - searchSamples
    var best = Float.infinity
    var cut = lo
    var i = 0
    while i < searchSamples - energyWindow {
        var sum: Float = 0
        for j in 0..<energyWindow { sum += samples[lo + i + j] * samples[lo + i + j] }
        let energy = (sum / Float(energyWindow)).squareRoot()
        if energy < best {
            best = energy
            cut = lo + i
        }
        i += energyWindow
    }
    cut = max(start + 1, min(cut, count))
    pieces.append(start..<cut)
    start = cut
}

let audio = try MLMultiArray(shape: [1, NSNumber(value: maxSamples)], dataType: .float32)
let audioLength = try MLMultiArray(shape: [1], dataType: .int32)
let token = try MLMultiArray(shape: [1, 1], dataType: .int32)
let position = try MLMultiArray(shape: [1], dataType: .int32)

for run in 0..<3 {
    var tFeatures = 0.0, tEncoder = 0.0, tDecoder = 0.0
    var steps = 0
    var all: [[Int32]] = []
    for piece in pieces {
        audio.withUnsafeMutableBytes { raw, _ in
            let p = raw.bindMemory(to: Float.self)
            p.initialize(repeating: 0)
            for i in piece { p[i - piece.lowerBound] = samples[i] }
        }
        audioLength[0] = NSNumber(value: Int32(piece.count))
        var features: MLFeatureProvider!
        tFeatures += try seconds {
            features = try frontend.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio, "audio_length": audioLength]))
        }
        var encoded: MLFeatureProvider!
        tEncoder += try seconds { encoded = try encoder.prediction(from: features) }

        // One state per piece; the encoder outputs go in unchanged at every step.
        let state = decoder.makeState()
        var tokens = prompt
        var pos = 0
        tDecoder += try seconds {
            while tokens.count < maxTokens {
                token[0] = NSNumber(value: tokens[pos])
                position[0] = NSNumber(value: Int32(pos))
                let input = try MLDictionaryFeatureProvider(dictionary: [
                    "token": token, "position": position,
                    "cross_k": encoded.featureValue(for: "cross_k")!,
                    "cross_v": encoded.featureValue(for: "cross_v")!,
                    "cross_mask": encoded.featureValue(for: "cross_mask")!,
                ])
                let out = try decoder.prediction(from: input, using: state)
                pos += 1
                if pos < tokens.count { continue }  // still feeding the prompt
                let next = out.featureValue(for: "next_token")!.multiArrayValue![0].int32Value
                tokens.append(next)
                if next == eos { break }
            }
        }
        steps += pos
        all.append(tokens)
    }
    print(String(format: "run %d: features %.1f ms, encoder %.1f ms, decoder %.1f ms (%d steps, %.2f ms/step), total %.1f ms",
                 run, tFeatures * 1000, tEncoder * 1000, tDecoder * 1000, steps, tDecoder * 1000 / Double(steps),
                 (tFeatures + tEncoder + tDecoder) * 1000))
    if run == 2 {
        var texts: [String] = []
        for tokens in all {
            var bytes = [UInt8]()
            for id in tokens.map(Int.init) where id > lastSpecial {
                if id < firstByte + 256 { bytes.append(UInt8(id - firstByte)) } else { bytes += Array(vocab[id].replacingOccurrences(of: "▁", with: " ").utf8) }
            }
            print("tokens", tokens.map(String.init).joined(separator: ","))
            texts.append(String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        print("text", texts.filter { !$0.isEmpty }.joined(separator: " "))
        print(String(format: "peak memory: %.0f MB, peak resident: %.0f MB", peakMemory(), peakResident()))
    }
}
