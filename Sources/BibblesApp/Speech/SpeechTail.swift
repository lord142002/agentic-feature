import Foundation

/// Cleans the ends of a spoken clip (raw 16-bit mono PCM). A 20 Dec screen recording had a loud crackle
/// about 0.1 s after each line ended, after a short silence: a burst of clicks, not speech. A short,
/// spiky or hiss-like burst after a silence at the very end is cut off, and both ends fade in and out
/// a few milliseconds so the speakers never pop. Real last words are voiced (few zero crossings, a
/// gentle peak) and stay.
enum SpeechTail {
    struct Result {
        var pcm: Data
        /// How much was cut off the end, in milliseconds (0 when nothing was).
        var trimmedMilliseconds: Int
    }

    static let window = 0.01
    static let longestBurst = 0.3
    static let shortestGap = 0.06
    /// After a long silence, a short sound at the very end is never a last word (a sentence's own pauses
    /// are shorter): cut, whatever it sounds like. 20 Dec, 9:36 PM recording: every line ended, about
    /// 0.5 s after its last word, with the same dense 0.15 s burst, louder than the voice, that the
    /// click-and-hiss test missed.
    static let longSilence = 0.3
    static let shortSound = 0.25
    static let fadeIn = 0.005
    static let fadeOut = 0.015

    static func cleaned(_ pcm: Data, sampleRate: Int = 24_000) -> Result {
        let total = pcm.count / 2
        var samples = [Int16](repeating: 0, count: total)
        _ = samples.withUnsafeMutableBytes { pcm.copyBytes(to: $0, count: total * 2) }
        guard samples.count > sampleRate / 10 else { return Result(pcm: pcm, trimmedMilliseconds: 0) }
        let size = max(1, Int(Double(sampleRate) * window))
        let count = samples.count / size
        let levels: [Double] = (0..<count).map { index in
            let part = samples[(index * size)..<((index + 1) * size)]
            return (part.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(size)).squareRoot()
        }
        let loud = levels.filter { $0 > 60 }.sorted()
        var end = samples.count
        if !loud.isEmpty {
            let speech = loud[min(loud.count - 1, Int(Double(loud.count) * 0.9))]
            let quiet = max(speech * 0.05, 60)
            if let last = levels.lastIndex(where: { $0 > quiet }) {
                // Clicks close together (less than 40 ms apart) are one burst.
                var first = last
                var index = last - 1
                while index >= 0 {
                    if levels[index] > quiet { first = index; index -= 1; continue }
                    var run = 0
                    while index - run >= 0, levels[index - run] <= quiet { run += 1 }
                    guard run < 4, index - run >= 0 else { break }
                    index -= run
                }
                var gap = 0
                while first - gap - 1 >= 0, levels[first - gap - 1] <= quiet { gap += 1 }
                let burstWindows = last - first + 1
                let hasSpeechBefore = levels[..<max(0, first - gap)].contains { $0 > quiet }
                if hasSpeechBefore, Double(burstWindows) * window <= longestBurst, Double(gap) * window >= shortestGap {
                    let part = samples[(first * size)..<min(samples.count, (last + 1) * size)]
                    let afterLongSilence = Double(gap) * window >= longSilence && Double(burstWindows) * window <= shortSound
                    if afterLongSilence || isNoise(part) { end = (first - gap / 2) * size }
                }
            }
        }
        let trimmed = samples.count - end
        samples.removeLast(trimmed)
        fade(&samples, sampleRate: sampleRate)
        let data = samples.withUnsafeBytes { Data($0) }
        return Result(pcm: data, trimmedMilliseconds: trimmed * 1000 / sampleRate)
    }

    /// Clicks (a tall peak over a low level) or hiss (the sign flips on most samples); a voiced sound is neither.
    static func isNoise(_ part: ArraySlice<Int16>) -> Bool {
        guard part.count > 1 else { return false }
        let rms = (part.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(part.count)).squareRoot()
        guard rms > 0 else { return false }
        let peak = Double(part.map { abs(Int($0)) }.max() ?? 0)
        var crossings = 0
        var previous = part.first!
        for sample in part.dropFirst() {
            if (sample >= 0) != (previous >= 0) { crossings += 1 }
            previous = sample
        }
        let crossingRate = Double(crossings) / Double(part.count)
        return peak / rms > 8 || crossingRate > 0.35
    }

    private static func fade(_ samples: inout [Int16], sampleRate: Int) {
        let inCount = min(samples.count / 4, Int(Double(sampleRate) * fadeIn))
        let outCount = min(samples.count / 4, Int(Double(sampleRate) * fadeOut))
        for index in 0..<inCount {
            samples[index] = Int16(Double(samples[index]) * Double(index) / Double(inCount))
        }
        for step in 0..<outCount {
            let index = samples.count - 1 - step
            samples[index] = Int16(Double(samples[index]) * Double(step) / Double(outCount))
        }
    }
}
