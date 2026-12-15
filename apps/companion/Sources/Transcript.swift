import Foundation

struct SpeechSlice {
    let part: Int
    let localStart: Double
    let offset: Double
    let duration: Double

    // A legacy recording may be a single long file. Keep its requests short as well.
    static func make(_ durations: [Double]) -> [Self] {
        var base = 0.0
        var result: [Self] = []
        for (index, duration) in durations.enumerated() {
            var start = 0.0
            while start < duration {
                let seconds = min(duration - start, 50)
                result.append(Self(part: index, localStart: start, offset: base + start, duration: seconds))
                start += seconds
            }
            base += duration
        }
        return result
    }
}

struct Transcript: Codable, Equatable {
    struct Line: Codable, Equatable {
        let offset: Double
        let text: String
    }

    struct Word {
        let start: Double
        let duration: Double
        let range: NSRange
    }

    let locale: String
    let total: Int
    var completed = 0
    var lines: [Line] = []
    var done: Bool { completed == total }

    // Keep the recognizer's punctuation, spacing and UTF-16 ranges. Never move
    // timestamps across a pause or treat recording time as wall-clock time.
    static func group(_ text: String, words: [Word], slice: SpeechSlice) -> [Line] {
        let source = text as NSString
        let valid = words.filter {
            $0.start >= 0 && $0.start < slice.duration && $0.range.location >= 0 &&
            $0.range.location < source.length && $0.range.length <= source.length - $0.range.location
        }
        guard let first = valid.first else {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? [] : [Line(offset: slice.offset, text: clean)]
        }
        var result: [Line] = []
        var start = first.start
        var cursor = 0
        var previous = first
        func emit(to end: Int) {
            guard end > cursor else { return }
            let line = source.substring(with: NSRange(location: cursor, length: end - cursor))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { result.append(Line(offset: slice.offset + start, text: line)) }
            cursor = end
        }
        for word in valid.dropFirst() where word.range.location > previous.range.location {
            let tail = source.substring(with: NSRange(location: previous.range.location,
                                                       length: word.range.location - previous.range.location))
            let stop = tail.rangeOfCharacter(from: CharacterSet(charactersIn: "。！？!?\n.")) != nil
            if stop || word.start - previous.start - previous.duration > 1 || word.start - start >= 9 {
                emit(to: word.range.location)
                start = word.start
            }
            previous = word
        }
        emit(to: source.length)
        return result
    }
}
