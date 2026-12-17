import Foundation

/// 一次交给系统语音连续朗读的文本块。
///
/// AVSpeechSynthesizer 每换一条 utterance 都会重新起调，并在两条之间插入固定静默；
/// 一句一条地念，听起来就像每句都重新开口，句与句之间没有正常说话的连贯感。
/// 把连续的多句拼成一段交给同一条 utterance，句读就由系统按标点自然处理。
public struct SpeechChunk: Equatable, Sendable {
    public let text: String
    /// 这个块覆盖的句子下标（闭区间，对应 SpeechQueue 的 sentences）。
    public let firstIndex: Int
    public let lastIndex: Int
    /// 每一句在 text 里的 UTF-16 起点偏移，和 `willSpeakRangeOfSpeechString` 的坐标系一致。
    public let sentenceOffsets: [Int]

    public init(text: String,
                firstIndex: Int,
                lastIndex: Int,
                sentenceOffsets: [Int]) {
        self.text = text
        self.firstIndex = firstIndex
        self.lastIndex = lastIndex
        self.sentenceOffsets = sentenceOffsets
    }

    /// 根据块内 UTF-16 偏移，换算回它正在念的句子下标。
    /// 落在两句之间的空白/换行上时，归到前面那一句（和队列 `index(containing:)` 一致）。
    public func sentenceIndex(atUTF16Offset offset: Int) -> Int {
        guard !sentenceOffsets.isEmpty else { return firstIndex }
        var found = 0
        for (index, start) in sentenceOffsets.enumerated() where start <= offset {
            found = index
        }
        return min(firstIndex + found, lastIndex)
    }
}

/// 把朗读队列里的连续句子拼成一次连续朗读的文本块。
public enum SpeechChunker {
    /// 一块大约 2–4 句。
    ///
    /// 太小（一句一块）会退回"每句重新起调"；太大则整章一口气交给合成器，
    /// 既拖慢暂停响应，又让高亮和自动翻页跟不上。240 个字符大约是 40–60 秒中文，
    /// 足够让系统把句间的停顿和语调读自然，也还能随时停下。
    public static let defaultMaxLength = 240

    /// 从 `start` 句开始，往后尽量多拼几句，直到超过 `maxLength`。
    /// 至少包含起始那一句；块文本直接切原章节，段间换行等原始排版都会保留。
    public static func chunk(in source: NSString,
                             sentences: [SpeechSentence],
                             from start: Int,
                             maxLength: Int = defaultMaxLength) -> SpeechChunk? {
        guard sentences.indices.contains(start) else { return nil }

        let first = sentences[start]
        let origin = first.location
        var end = first.location + first.length
        var lastIndex = start
        var offsets = [0]
        var index = start + 1

        while index < sentences.count {
            let sentence = sentences[index]
            let candidateEnd = max(end, sentence.location + sentence.length)
            guard candidateEnd - origin <= maxLength else { break }
            // 已经攒了半块以上，且这一句另起一段：在这里收尾，让块边界落在段与段之间，
            // 听起来像正常翻段，而不是把一段话拦腰截断。
            if end - origin >= maxLength / 2,
               startsNewParagraph(in: source, previous: sentences[index - 1], current: sentence) {
                break
            }
            end = candidateEnd
            lastIndex = index
            offsets.append(sentence.location - origin)
            index += 1
        }

        let clampedEnd = min(max(end, origin), source.length)
        let length = clampedEnd - origin
        guard length > 0 else { return nil }

        let text = source.substring(with: NSRange(location: origin, length: length))
        return SpeechChunk(text: text,
                           firstIndex: start,
                           lastIndex: lastIndex,
                           sentenceOffsets: offsets)
    }

    /// 两句之间是否隔着换行（也即后一句是新的自然段）。
    private static func startsNewParagraph(in source: NSString,
                                           previous: SpeechSentence,
                                           current: SpeechSentence) -> Bool {
        let gapStart = max(previous.location + previous.length, 0)
        let gapEnd = min(current.location, source.length)
        guard gapEnd > gapStart else { return false }
        var cursor = gapStart
        while cursor < gapEnd {
            let character = source.character(at: cursor)
            if character == 0x000A || character == 0x000D { return true }
            cursor += 1
        }
        return false
    }
}