// Word timestamps from Swift with the Core ML files: reference_words.py in Swift. Not part of the app.
//
//   xcrun swiftc -O -o /tmp/transcribe-words Scripts/convert/words.swift
//   /tmp/transcribe-words models/transcribe2-nano clip.wav [language] [mode] [suffix] [timing] [timingUnits]
//   /tmp/transcribe-words models/transcribe2-nano --labels words.json
//
// language: en, de, ... or auto. mode: verbatim or clean. suffix: "" for Encoder/Decoder, "8" for
// Encoder8/Decoder8. timing: the name of the timing model (Timing, Timing8, ...). timingUnits: ALL,
// CPU_AND_GPU, CPU_AND_NE, CPU_ONLY. The clip must be 16 kHz. No dither here.
// Prints the token ids, the text, the words with their times as JSON, and what the timing step costs.
//
// --labels reads a JSON list of [text, language or null] and prints, for each, the words and their
// CTC labels as JSON: the text half of the work on its own, to compare with reference_words.py.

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
/// Peak memory footprint of this process in MB (what Activity Monitor shows), and peak resident size
/// (which also counts mapped weight files).
func peakMemory() -> Double {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return ok == 0 ? Double(info.ri_lifetime_max_phys_footprint) / 1_048_576 : -1
}
func peakResident() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576
}
func json(_ name: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent(name)))
}

// ---------------------------------------------------------------- text to labels
//
// Everything here works on Unicode scalars, never on String or Character: Swift compares strings by
// canonical equivalence ("j" + U+030C equals U+01F0), and these steps must tell the two apart.

typealias Scalars = [Unicode.Scalar]

/// Byte-pair merging as the `tokenizers` library does it. `merges` maps (left << 32 | right) to (rank, merged id).
/// The pair of lowest rank goes first, the leftmost among equals. An entry of the queue that is out of date is
/// still used if the pair now at its place merges into the same id.
func bpe(_ ids: [Int], _ merges: [UInt64: (rank: Int, id: Int)]) -> [Int] {
    var symbols = ids
    let count = symbols.count
    var previous = Array(-1..<(count - 1))
    var following = Array(1..<(count + 1))
    if count > 0 { following[count - 1] = -1 }
    var alive = [Bool](repeating: true, count: count)
    var queue: [(rank: Int, at: Int, id: Int)] = []
    func merge(_ a: Int, _ b: Int) -> (rank: Int, id: Int)? { merges[UInt64(a) << 32 | UInt64(b)] }
    for i in 0..<max(count - 1, 0) {
        if let hit = merge(symbols[i], symbols[i + 1]) { queue.append((hit.rank, i, hit.id)) }
    }
    while !queue.isEmpty {
        var best = 0
        for q in 1..<queue.count where (queue[q].rank, queue[q].at) < (queue[best].rank, queue[best].at) { best = q }
        let top = queue.remove(at: best)
        let at = top.at
        if !alive[at] || following[at] == -1 { continue }
        let right = following[at]
        guard let now = merge(symbols[at], symbols[right]), now.id == top.id else { continue }
        symbols[at] = top.id
        alive[right] = false
        following[at] = following[right]
        if following[at] != -1 { previous[following[at]] = at }
        if previous[at] != -1, let hit = merge(symbols[previous[at]], symbols[at]) { queue.append((hit.rank, previous[at], hit.id)) }
        if following[at] != -1, let hit = merge(symbols[at], symbols[following[at]]) { queue.append((hit.rank, at, hit.id)) }
    }
    return symbols.indices.filter { alive[$0] }.map { symbols[$0] }
}

/// One of the two tokenizers: scalars to ids, then merges. A scalar that is not in the vocabulary becomes its
/// UTF-8 bytes (ids byteFirst + byte).
struct Tokens {
    var single: [Unicode.Scalar: Int] = [:]
    var merges: [UInt64: (rank: Int, id: Int)] = [:]
    var byteFirst: Int

    init(vocab: [String?], merges list: [[Int]], byteFirst: Int) {
        self.byteFirst = byteFirst
        for (id, token) in vocab.enumerated() {
            if let token, token.unicodeScalars.count == 1 { single[token.unicodeScalars.first!] = id }
        }
        for (rank, m) in list.enumerated() { merges[UInt64(m[0]) << 32 | UInt64(m[1])] = (rank, m[2]) }
    }

    func encode(_ text: Scalars) -> [Int] {
        var ids: [Int] = []
        for scalar in text {
            if let id = single[scalar] { ids.append(id) } else { ids += String(scalar).utf8.map { byteFirst + Int($0) } }
        }
        return bpe(ids, merges)
    }
}

func isSpace(_ s: Unicode.Scalar) -> Bool { s.properties.isWhitespace || (0x1C...0x1F).contains(s.value) }
func isDigit(_ s: Unicode.Scalar) -> Bool {
    let c = s.properties.generalCategory
    return c == .decimalNumber || c == .otherNumber
}
func isMark(_ s: Unicode.Scalar) -> Bool {
    let c = s.properties.generalCategory
    return c == .nonspacingMark || c == .spacingMark || c == .enclosingMark
}
/// Unicode categories C (other), P (punctuation) and S (symbol).
func isDropped(_ s: Unicode.Scalar) -> Bool {
    switch s.properties.generalCategory {
    case .control, .format, .surrogate, .privateUse, .unassigned,
         .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
         .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
        return true
    default:
        return false
    }
}

let space: Unicode.Scalar = " "
let dot: Unicode.Scalar = "."
let marker: Unicode.Scalar = "\u{2581}"

/// What the CTC head spells for a word: lower case, no punctuation. See ctc_text in reference_words.py.
func ctcText(_ word: Scalars, recompose: [[UInt32]: Scalars]) -> Scalars {
    var text = String(String.UnicodeScalarView(word))
    // NFKC, then case folding. Foundation's NFKC leaves some sequences unordered and uncomposed where a
    // compatibility mapping yields a combining mark (halfwidth katakana with a voiced mark); NFC after it mends that.
    text = text.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
    text = text.folding(options: [.caseInsensitive], locale: nil)
    var s: Scalars = []
    for scalar in text.unicodeScalars {  // every run of white space becomes one space
        if isSpace(scalar) { if s.last != space { s.append(space) } } else { s.append(scalar) }
    }
    if s.count > 2 {
        for i in 1..<(s.count - 1) where s[i].value == 0x066B && isDigit(s[i - 1]) && isDigit(s[i + 1]) { s[i] = dot }
    }
    var kept: Scalars = []
    for (i, scalar) in s.enumerated() {
        if scalar == dot {
            if i > 0 && i < s.count - 1 && isDigit(s[i - 1]) && isDigit(s[i + 1]) { kept.append(scalar) }
        } else if !isDropped(scalar) {
            kept.append(scalar)
        }
    }
    while kept.first == space { kept.removeFirst() }
    while kept.last == space { kept.removeLast() }
    // A scalar with the marks that follow it; a cluster under 6 UTF-8 bytes is replaced as a whole by what the
    // shortest of its beginnings that is in the table stands for.
    var out: Scalars = []
    var i = 0
    while i < kept.count {
        var j = i + 1
        while j < kept.count && isMark(kept[j]) { j += 1 }
        let cluster = Array(kept[i..<j])
        var replaced: Scalars?
        if cluster.reduce(0, { $0 + String($1).utf8.count }) < 6 {
            for n in 1...cluster.count {
                if let hit = recompose[cluster[0..<n].map(\.value)] { replaced = hit; break }
            }
        }
        out += replaced ?? cluster
        i = j
    }
    return out
}

/// Whether most letters are Chinese characters or kana (is_cjk_text in reference.py).
func isCJK(_ text: String) -> Bool {
    var letters = 0, cjk = 0
    for s in text.unicodeScalars {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: break
        default: continue
        }
        letters += 1
        let c = s.value
        if (0x4E00...0x9FFF).contains(c) || (0x3400...0x4DBF).contains(c) || (0x20000...0x2A6DF).contains(c) || (0x2A700...0x2B73F).contains(c)
            || (0x2B740...0x2B81F).contains(c) || (0x2B820...0x2CEAF).contains(c) || (0xF900...0xFAFF).contains(c) || (0x2F800...0x2FA1F).contains(c)
            || (0x3040...0x30FF).contains(c) || (0x31F0...0x31FF).contains(c) || (0xFF66...0xFF9F).contains(c) { cjk += 1 }
    }
    return 2 * cjk > letters
}

struct WordLabels {
    let blank: Int
    let recompose: [[UInt32]: Scalars]
    let ctc: Tokens
    let text: Tokens
    let textVocab: [String]
    let textByteFirst: Int
    let tokenByTokenLanguages: Set<String>

    init(tables: [String: Any], vocab: [String]) {
        let c = tables["ctc"] as! [String: Any]
        let t = tables["text"] as! [String: Any]
        blank = c["blank_id"] as! Int
        tokenByTokenLanguages = Set(c["token_by_token_languages"] as! [String])
        var table: [[UInt32]: Scalars] = [:]
        for entry in tables["recompose"] as! [[[Int]]] { table[entry[0].map(UInt32.init)] = entry[1].map { Unicode.Scalar(UInt32($0))! } }
        recompose = table
        ctc = Tokens(vocab: (tables["vocab"] as! [Any]).map { $0 as? String }, merges: tables["merges"] as! [[Int]], byteFirst: c["byte_first_id"] as! Int)
        textByteFirst = t["byte_first_id"] as! Int
        text = Tokens(vocab: vocab, merges: tables["text_merges"] as! [[Int]], byteFirst: textByteFirst)
        textVocab = vocab
    }

    func tokenByToken(_ text: String, _ language: String?) -> Bool {
        if let language { return tokenByTokenLanguages.contains(language) }
        return isCJK(text)
    }

    /// The words to time. Chinese and Japanese: the pieces the tokenizer cuts the text into. Otherwise: what
    /// stands between spaces.
    func split(_ text: String, tokenByToken: Bool) -> [Scalars] {
        let scalars = Array(text.unicodeScalars)
        if !tokenByToken { return scalars.split(separator: space, omittingEmptySubsequences: false).map(Array.init) }
        var words: [Scalars] = []
        for id in self.text.encode([marker] + scalars.map { $0 == space ? marker : $0 }) {
            if id >= textByteFirst && id < textByteFirst + 256 {
                words.append(["\u{FFFD}"])  // a single byte of a character outside the vocabulary: no label, no time
            } else {
                var piece = textVocab[id].unicodeScalars.map { $0 == marker ? space : $0 }
                if piece.first == space { piece.removeFirst() }
                words.append(piece)
            }
        }
        return words
    }

    func labels(_ word: Scalars) -> [Int] {
        let s = ctcText(word, recompose: recompose)
        if s.isEmpty { return [] }
        return ctc.encode([marker] + s.map { $0 == space ? marker : $0 }).filter { $0 != blank }
    }

    func words(_ text: String, _ language: String?) -> [(word: String, labels: [Int])] {
        split(text, tokenByToken: tokenByToken(text, language)).map { (String(String.UnicodeScalarView($0)), labels($0)) }
    }
}

// ---------------------------------------------------------------- times

/// Which CTC class each frame stands for: the best path that spells `labels` in order (ctc_align.py).
/// `logProb(frame, class)` reads Timing's output. States are blank, label 0, blank, label 1, ..., blank.
func forcedAlign(frames: Int, labels: [Int], blank: Int, logProb: (Int, Int) -> Float) -> [Int] {
    let states = 2 * labels.count + 1
    func cls(_ state: Int) -> Int { state % 2 == 0 ? blank : labels[state / 2] }
    var maySkip = [Bool](repeating: false, count: states)
    for k in 1..<max(labels.count, 1) where labels[k] != labels[k - 1] { maySkip[2 * k + 1] = true }
    var alpha = [Float](repeating: -.infinity, count: states)
    var next = alpha
    alpha[0] = logProb(0, blank)
    alpha[1] = logProb(0, labels[0])
    var back = [UInt8](repeating: 0, count: frames * states)
    for t in 1..<max(frames, 1) {
        for s in 0..<states {
            let stay = alpha[s]
            let step = s >= 1 ? alpha[s - 1] : -.infinity
            let skip = s >= 2 && maySkip[s] ? alpha[s - 2] : -.infinity
            var best = stay
            var move: UInt8 = 0
            if skip > step && skip > stay {
                best = skip
                move = 2
            } else if step > stay && step > skip {
                best = step
                move = 1
            }
            next[s] = best + logProb(t, cls(s))
            back[t * states + s] = move
        }
        swap(&alpha, &next)
    }
    var state = alpha[states - 1] > alpha[states - 2] ? states - 1 : states - 2
    var path = [Int](repeating: blank, count: frames)
    for t in stride(from: frames - 1, through: 0, by: -1) {
        path[t] = cls(state)
        state -= Int(back[t * states + state])
    }
    return path
}

/// (first frame, frame after the last) of every label: each run of equal classes that are not the blank.
func mergeSpans(_ path: [Int], blank: Int) -> [(Int, Int)] {
    var spans: [(Int, Int)] = []
    var start = 0
    for t in 1...path.count where t == path.count || path[t] != path[start] {
        if path[start] != blank { spans.append((start, t)) }
        start = t
    }
    return spans
}

struct Word {
    var text: String
    var start: Double
    var end: Double
}

/// The words with a label, each with its start and end in seconds from the start of the window.
/// `frames` = ceil(validMelFrames / 8); nil if the frames are too few for the labels.
func timeWords(_ words: [(word: String, labels: [Int])], frames: Int, validMelFrames: Int, blank: Int, logProb: (Int, Int) -> Float) -> [Word]? {
    let labels = words.flatMap(\.labels)
    if labels.isEmpty { return [] }
    let repeats = zip(labels, labels.dropFirst()).filter { $0 == $1 }.count
    // A label needs a frame, and one more between two equal labels. If they do not suffice, every frame is used twice.
    guard let split = [1, 2].first(where: { frames * $0 >= labels.count + repeats }) else { return nil }
    let path = forcedAlign(frames: frames * split, labels: labels, blank: blank) { t, c in logProb(t / split, c) }
    let spans = mergeSpans(path, blank: blank)
    let step = 8 / split  // mel frames (10 ms) per aligned frame
    var timed: [Word] = []
    var at = 0
    for (word, wordLabels) in words where !wordLabels.isEmpty {
        let first = spans[at], last = spans[at + wordLabels.count - 1]
        at += wordLabels.count
        timed.append(Word(text: word, start: Double(first.0 * step) / 100, end: Double(min(last.1 * step, validMelFrames)) / 100))
    }
    return timed
}

// ---------------------------------------------------------------- main

let tables = try json("timing.json") as! [String: Any]
let vocab = try json("vocab.json") as! [String]
let wordLabels = WordLabels(tables: tables, vocab: vocab)
func jsonLine(_ value: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]), as: UTF8.self)
}

if args[2] == "--labels" {
    let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [[Any]]
    var out: [Any] = []
    let t = seconds {
        for c in cases {
            let words = wordLabels.words(c[0] as! String, c[1] as? String)
            // scalar values, so that nothing is lost to JSON or to string comparison
            out.append(words.map { [$0.word.unicodeScalars.map { Int($0.value) }, $0.labels] as [Any] })
        }
    }
    FileHandle.standardError.write(Data(String(format: "%d texts in %.2f s\n", cases.count, t).utf8))
    print(jsonLine(out))
    exit(0)
}

let spec = try json("spec.json") as! [String: Any]
let promptSpec = spec["prompt"] as! [String: Any]
let languageArg = arg(3, "en")
let language: String? = languageArg == "auto" ? nil : languageArg
let mode = arg(4, "verbatim")
var prompt = (promptSpec["prefix_ids"] as! [Int]).map(Int32.init)
prompt.append(Int32((promptSpec["mode_ids"] as! [String: Int])[mode]!))
prompt.append(Int32(language == nil ? promptSpec["auto_language_id"] as! Int : (promptSpec["language_ids"] as! [String: Int])[language!]!))
let eos = Int32((spec["decoder"] as! [String: Any])["eos_id"] as! Int)
let maxTokens = (spec["decoder"] as! [String: Any])["max_tokens"] as! Int
let maxSamples = (spec["mel"] as! [String: Any])["max_samples"] as! Int
let hop = (spec["mel"] as! [String: Any])["hop_length"] as! Int
let chunking = spec["chunking"] as! [String: Any]
let searchSamples = chunking["search_samples"] as! Int
let energyWindow = chunking["energy_window_samples"] as! Int
let tokenizer = spec["tokenizer"] as! [String: Any]
let lastSpecial = tokenizer["last_special_id"] as! Int
let firstByte = tokenizer["byte_token_first_id"] as! Int

let suffix = arg(5, "")
let frontend = try load("Frontend", .cpuOnly)
let encoder = try load("Encoder" + suffix, .cpuAndGPU)
let decoder = try load("Decoder" + suffix, .cpuOnly)
let timing = try load(arg(6, "Timing"), units(arg(7, "CPU_AND_GPU")))

let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[2]))
precondition(file.processingFormat.sampleRate == 16000, "16 kHz audio expected")
let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
try file.read(into: buffer)
let count = Int(buffer.frameLength)
let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: count))

// Pieces of at most maxSamples, cut as spec.json's "chunking" says (as in bench.swift).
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

for run in 0..<4 {
    var tModel = 0.0, tAlign = 0.0, tText = 0.0, tRest = 0.0
    var all: [[Int32]] = []
    var texts: [String] = []
    var words: [Word] = []
    var untimed = 0
    for piece in pieces {
        audio.withUnsafeMutableBytes { raw, _ in
            let p = raw.bindMemory(to: Float.self)
            p.initialize(repeating: 0)
            for i in piece { p[i - piece.lowerBound] = samples[i] }
        }
        audioLength[0] = NSNumber(value: Int32(piece.count))
        var features: MLFeatureProvider!
        var tokens = prompt
        tRest += try seconds {
            features = try frontend.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio, "audio_length": audioLength]))
            let encoded = try encoder.prediction(from: features)
            let state = decoder.makeState()
            var pos = 0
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
                if pos < tokens.count { continue }
                let next = out.featureValue(for: "next_token")!.multiArrayValue![0].int32Value
                tokens.append(next)
                if next == eos { break }
            }
        }
        all.append(tokens)
        var bytes = [UInt8]()
        for id in tokens.map(Int.init) where id > lastSpecial {
            if id < firstByte + 256 { bytes.append(UInt8(id - firstByte)) } else { bytes += Array(vocab[id].replacingOccurrences(of: "▁", with: " ").utf8) }
        }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        texts.append(text)

        // The timing step: the same features go to the timing model, then the text is laid over its frames.
        var logProbs: MLMultiArray!
        tModel += try seconds { logProbs = try timing.prediction(from: features).featureValue(for: "ctc_logprobs")!.multiArrayValue! }
        var labelled: [(word: String, labels: [Int])] = []
        tText += seconds { labelled = wordLabels.words(text, language) }
        let valid = piece.count / hop
        let frames = (valid + 7) / 8
        var timed: [Word]?
        tAlign += seconds {
            precondition(logProbs.dataType == .float32)
            // The array need not be packed: go by its strides.
            let frameStride = logProbs.strides[1].intValue, classStride = logProbs.strides[2].intValue
            logProbs.withUnsafeBufferPointer(ofType: Float.self) { p in
                timed = timeWords(labelled, frames: frames, validMelFrames: valid, blank: wordLabels.blank) { t, c in p[t * frameStride + c * classStride] }
            }
        }
        let offset = Double(piece.lowerBound) / 16000
        if let timed {
            words += timed.map { Word(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
        } else {
            untimed += 1
        }
    }
    print(String(format: "run %d: text %.1f ms; timing model %.1f ms, labels %.2f ms, alignment %.2f ms", run, tRest * 1000, tModel * 1000, tText * 1000, tAlign * 1000))
    if run == 3 {
        print("tokens", jsonLine(all.map { $0.map(Int.init) }))
        print("text", jsonLine(texts))
        print("words", jsonLine(words.map { [$0.text, ($0.start * 100).rounded() / 100, ($0.end * 100).rounded() / 100] as [Any] }))
        if untimed > 0 { print("windows without times:", untimed) }
        print(String(format: "peak memory: %.0f MB, peak resident: %.0f MB", peakMemory(), peakResident()))
    }
}
