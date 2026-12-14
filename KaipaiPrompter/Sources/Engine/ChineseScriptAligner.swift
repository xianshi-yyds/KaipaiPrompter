import Foundation

// MARK: - 词元与视觉行数据结构

public struct AlignedScriptToken: Equatable, Sendable {
    public let index: Int
    public let surface: String
    public let normalized: String
    public let pinyin: String
    public let accentFoldedPinyin: String
    public let charOffset: Int
    public let charLength: Int
}

public struct PrompterDisplayLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let text: String
    public let globalCharStart: Int
    public let globalCharEnd: Int
    public let startTokenIndex: Int
    public let endTokenIndex: Int
}

public struct SpeechAlignmentOutcome: Equatable, Sendable {
    public let cursorTokenIndex: Int
    public let matched: Bool
    public let triggeredRedoCommand: Bool
    public let jumpedAcrossSentences: Bool
    public let confidence: Double
}

// MARK: - 新一代多尺度 + 跨句即时追词 + 拼音/口音容错中文对齐引擎 (v2)

public struct ChineseScriptAligner: Sendable {

    public let rawText: String
    public let tokens: [AlignedScriptToken]

    public init(scriptText: String) {
        self.rawText = scriptText
        self.tokens = Self.tokenize(scriptText)
    }

    // MARK: - 分词与拼音特征提取

    public static func tokenize(_ text: String) -> [AlignedScriptToken] {
        var result: [AlignedScriptToken] = []
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            let ch = chars[i]

            if isCJKIdeograph(ch) {
                let surface = String(ch)
                let norm = canonicalChineseChar(ch)
                let py = toPinyin(surface)
                result.append(AlignedScriptToken(
                    index: result.count,
                    surface: surface,
                    normalized: norm,
                    pinyin: py,
                    accentFoldedPinyin: foldMandarinAccent(py),
                    charOffset: i,
                    charLength: 1
                ))
                i += 1
            } else if ch.isNumber {
                let surface = String(ch)
                let py = digitPinyin(ch)
                result.append(AlignedScriptToken(
                    index: result.count,
                    surface: surface,
                    normalized: surface,
                    pinyin: py,
                    accentFoldedPinyin: foldMandarinAccent(py),
                    charOffset: i,
                    charLength: 1
                ))
                i += 1
            } else if ch.isLetter {
                let start = i
                var wordChars: [Character] = []
                while i < chars.count && (chars[i].isLetter || chars[i] == "'") {
                    if chars[i] != "'" {
                        wordChars.append(chars[i])
                    }
                    i += 1
                }
                if !wordChars.isEmpty {
                    let surface = String(wordChars)
                    let norm = surface.lowercased()
                    result.append(AlignedScriptToken(
                        index: result.count,
                        surface: surface,
                        normalized: norm,
                        pinyin: norm,
                        accentFoldedPinyin: norm,
                        charOffset: start,
                        charLength: i - start
                    ))
                }
            } else {
                i += 1
            }
        }

        return result
    }

    /// 将文稿切分为适合悬浮提词卡片阅读的短句视觉行
    public func buildDisplayLines(maxCharsPerLine: Int) -> [PrompterDisplayLine] {
        let clampedLimit = max(7, min(30, maxCharsPerLine))
        let chars = Array(rawText)
        guard !chars.isEmpty else { return [] }

        var rawRanges: [(start: Int, end: Int)] = []
        var lineStart = 0
        var visualWidth = 0

        let breakPunctuation: Set<Character> = ["，", "。", "！", "？", "；", "：", "、", ",", ".", "!", "?", ";"]

        var idx = 0
        while idx < chars.count {
            let ch = chars[idx]
            if ch == "\n" {
                if idx > lineStart {
                    rawRanges.append((lineStart, idx))
                }
                idx += 1
                lineStart = idx
                visualWidth = 0
                continue
            }

            visualWidth += Self.isCJKIdeograph(ch) ? 2 : 1

            let currentSpan = idx - lineStart + 1
            let hitSoftPunctuation = breakPunctuation.contains(ch) && visualWidth >= Int(Double(clampedLimit * 2) * 0.55)
            let hitHardLimit = visualWidth >= clampedLimit * 2
            let midEnglishWord = ch.isLetter && (idx + 1 < chars.count) && chars[idx + 1].isLetter

            if (hitSoftPunctuation || (hitHardLimit && !midEnglishWord)) && currentSpan > 0 {
                var endIdx = idx + 1
                if endIdx < chars.count && breakPunctuation.contains(chars[endIdx]) {
                    endIdx += 1
                }
                rawRanges.append((lineStart, endIdx))
                idx = endIdx
                lineStart = idx
                visualWidth = 0
                continue
            }

            idx += 1
        }

        if lineStart < chars.count {
            rawRanges.append((lineStart, chars.count))
        }

        var lines: [PrompterDisplayLine] = []
        var fallbackTokenCursor = 0

        for (rangeStart, rangeEnd) in rawRanges {
            let sliceText = String(chars[rangeStart..<rangeEnd]).trimmingCharacters(in: .newlines)
            if sliceText.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }

            let matchingTokens = tokens.filter { tok in
                tok.charOffset >= rangeStart && tok.charOffset < rangeEnd
            }

            let startTok: Int
            let endTok: Int
            if let first = matchingTokens.first, let last = matchingTokens.last {
                startTok = first.index
                endTok = last.index + 1
                fallbackTokenCursor = endTok
            } else {
                startTok = fallbackTokenCursor
                endTok = fallbackTokenCursor
            }

            lines.append(PrompterDisplayLine(
                id: lines.count,
                text: sliceText,
                globalCharStart: rangeStart,
                globalCharEnd: rangeEnd,
                startTokenIndex: startTok,
                endTokenIndex: endTok
            ))
        }

        return lines
    }

    /// 根据当前 Token 游标查找视觉行号，并在读过当前行 60% 后平滑前瞻，保证下一句提前进入镜头黄金视线位
    public static func scrollTargetLineIndex(forTokenCursor cursor: Int, in lines: [PrompterDisplayLine]) -> Int {
        guard !lines.isEmpty else { return 0 }
        for line in lines {
            if cursor < line.endTokenIndex {
                let lineLen = max(1, line.endTokenIndex - line.startTokenIndex)
                let progressInLine = Double(max(0, cursor - line.startTokenIndex)) / Double(lineLen)
                if progressInLine >= 0.65 && line.id + 1 < lines.count {
                    return line.id + 1
                }
                return line.id
            }
        }
        return lines[lines.count - 1].id
    }

    // MARK: - 双阶段多尺度局部对齐算法（近邻跟读 + 零等待跨句即时跳抓）

    public func align(
        recognizedTranscript: String,
        currentCursor: Int,
        elapsedSinceLastMatch: TimeInterval = 0,
        allowRedoVoiceCommand: Bool = true,
        visibleTokenRange: Range<Int>? = nil
    ) -> SpeechAlignmentOutcome {
        guard !tokens.isEmpty else {
            return SpeechAlignmentOutcome(cursorTokenIndex: 0, matched: false, triggeredRedoCommand: false, jumpedAcrossSentences: false, confidence: 0)
        }

        let cleanCursor = max(0, min(currentCursor, tokens.count))
        let recTokens = Self.tokenize(recognizedTranscript)
        guard recTokens.count >= 2 else {
            return SpeechAlignmentOutcome(cursorTokenIndex: cleanCursor, matched: false, triggeredRedoCommand: false, jumpedAcrossSentences: false, confidence: 0)
        }

        // 1. 检测语音口令“重来”
        if allowRedoVoiceCommand && recTokens.count >= 2 {
            let tail2 = Array(recTokens.suffix(2))
            let firstIsChong = (tail2[0].surface == "重" || tail2[0].pinyin == "chong" || tail2[0].pinyin == "zhong")
            let secondIsLai = (tail2[1].surface == "来" || tail2[1].pinyin == "lai")
            if firstIsChong && secondIsLai && !scriptNearCursorContainsChongLai(cursor: cleanCursor) {
                return SpeechAlignmentOutcome(
                    cursorTokenIndex: cleanCursor,
                    matched: false,
                    triggeredRedoCommand: true,
                    jumpedAcrossSentences: false,
                    confidence: 1.0
                )
            }
        }

        // 2. 清理尾部独立语气词
        let filteredRec = stripPureFillerTail(recTokens, nearCursor: cleanCursor)
        guard filteredRec.count >= 2 else {
            return SpeechAlignmentOutcome(cursorTokenIndex: cleanCursor, matched: false, triggeredRedoCommand: false, jumpedAcrossSentences: false, confidence: 0)
        }

        // 3. 阶段一：近邻舒适区多尺度匹配（结合剪映 setSpeechTrackingRange 可见区滑动窗口防跳行）
        var nearStart = max(0, cleanCursor - 5)
        var nearEnd = min(tokens.count, cleanCursor + 58)
        if let vis = visibleTokenRange, !vis.isEmpty {
            let clampedVisStart = max(0, vis.lowerBound - 4)
            let clampedVisEnd = min(tokens.count, vis.upperBound + 24)
            if cleanCursor >= clampedVisStart && cleanCursor <= clampedVisEnd {
                nearStart = max(nearStart, clampedVisStart)
                nearEnd = min(tokens.count, max(nearEnd, clampedVisEnd))
            }
        }
        let nearScales = candidateWindowSizes(for: filteredRec.count, includeShort2: cleanCursor < 6)

        if let nearHit = searchBestLocalAlignment(
            filteredRec: filteredRec,
            scales: nearScales,
            searchStart: nearStart,
            searchEnd: nearEnd,
            anchorCursor: cleanCursor,
            localityWeight: 0.0028,
            backwardPenalty: 0.22,
            minBaseThreshold: 0.54
        ) {
            let proposed = min(tokens.count, nearHit.endTokenIndex)
            // 防抖：抑制流式识别微调带来的 1~5 字回退，保持顺滑单向推进
            if proposed < cleanCursor && (cleanCursor - proposed) <= 5 {
                return SpeechAlignmentOutcome(
                    cursorTokenIndex: cleanCursor,
                    matched: true,
                    triggeredRedoCommand: false,
                    jumpedAcrossSentences: false,
                    confidence: nearHit.rawSim
                )
            }
            return SpeechAlignmentOutcome(
                cursorTokenIndex: proposed,
                matched: true,
                triggeredRedoCommand: false,
                jumpedAcrossSentences: proposed > cleanCursor + 18,
                confidence: nearHit.rawSim
            )
        }

        // 4. 阶段二：零等待跨句/跨段即时追词（用户已经跳读到后面几句或整段时，用 4~8 字高置信度短语直接瞬移锁定！）
        if filteredRec.count >= 4 {
            let wideStart = max(0, cleanCursor + 25)
            let wideEnd = min(tokens.count, cleanCursor + (elapsedSinceLastMatch > 2.5 ? 360 : 220))
            if wideEnd - wideStart >= 4 {
                let wideScales = candidateWindowSizes(for: filteredRec.count, includeShort2: false).filter { $0 >= 4 }
                // 宽域跳抓要求更高的内容匹配度 (0.76) 避免高频双字词误跳，但几乎不加距离惩罚，读到哪立刻跟到哪！
                if let wideHit = searchBestLocalAlignment(
                    filteredRec: filteredRec,
                    scales: wideScales,
                    searchStart: wideStart,
                    searchEnd: wideEnd,
                    anchorCursor: cleanCursor,
                    localityWeight: 0.0004,
                    backwardPenalty: 0.35,
                    minBaseThreshold: 0.74
                ) {
                    return SpeechAlignmentOutcome(
                        cursorTokenIndex: min(tokens.count, wideHit.endTokenIndex),
                        matched: true,
                        triggeredRedoCommand: false,
                        jumpedAcrossSentences: true,
                        confidence: wideHit.rawSim
                    )
                }
            }

            // 亦支持用户长时间失配后往回重读上一段 (> 2.5s)
            if elapsedSinceLastMatch > 2.5 && cleanCursor > 8 {
                let backStart = max(0, cleanCursor - 80)
                let backEnd = cleanCursor
                let backScales = candidateWindowSizes(for: filteredRec.count, includeShort2: false).filter { $0 >= 5 }
                if !backScales.isEmpty,
                   let backHit = searchBestLocalAlignment(
                    filteredRec: filteredRec,
                    scales: backScales,
                    searchStart: backStart,
                    searchEnd: backEnd,
                    anchorCursor: cleanCursor,
                    localityWeight: 0.001,
                    backwardPenalty: 0.0,
                    minBaseThreshold: 0.80
                   ) {
                    return SpeechAlignmentOutcome(
                        cursorTokenIndex: min(tokens.count, backHit.endTokenIndex),
                        matched: true,
                        triggeredRedoCommand: false,
                        jumpedAcrossSentences: true,
                        confidence: backHit.rawSim
                    )
                }
            }
        }

        // 5. 全稿末尾收尾检测（最后剩余不足 4 字时）
        if cleanCursor < tokens.count && (tokens.count - cleanCursor) <= 5 {
            let rem = tokens.count - cleanCursor
            let tailN = min(rem, filteredRec.count)
            if tailN >= 1 {
                let qTail = Array(filteredRec.suffix(tailN))
                let sTail = Array(tokens.suffix(tailN))
                let dist = weightedPhoneticEditDistance(sTail, qTail)
                let sim = 1.0 - dist / Double(tailN)
                if sim >= 0.65 {
                    return SpeechAlignmentOutcome(
                        cursorTokenIndex: tokens.count,
                        matched: true,
                        triggeredRedoCommand: false,
                        jumpedAcrossSentences: false,
                        confidence: sim
                    )
                }
            }
        }

        return SpeechAlignmentOutcome(
            cursorTokenIndex: cleanCursor,
            matched: false,
            triggeredRedoCommand: false,
            jumpedAcrossSentences: false,
            confidence: 0
        )
    }

    private struct LocalAlignmentHit {
        let endTokenIndex: Int
        let rawSim: Double
        let effectiveScore: Double
    }

    private func candidateWindowSizes(for recCount: Int, includeShort2: Bool) -> [Int] {
        var sizes: [Int] = []
        for s in [7, 5, 4, 3] where recCount >= s {
            sizes.append(s)
        }
        if includeShort2 && recCount >= 2 {
            sizes.append(2)
        }
        return sizes
    }

    /// 在指定区间内用半全局局部对齐（支持句内漏字 1~2 字或插入口头禅）寻找最佳锚点终点
    private func searchBestLocalAlignment(
        filteredRec: [AlignedScriptToken],
        scales: [Int],
        searchStart: Int,
        searchEnd: Int,
        anchorCursor: Int,
        localityWeight: Double,
        backwardPenalty: Double,
        minBaseThreshold: Double
    ) -> LocalAlignmentHit? {
        guard searchEnd > searchStart else { return nil }
        let regionLen = searchEnd - searchStart

        var bestHit: LocalAlignmentHit? = nil

        for winN in scales {
            guard regionLen >= winN else { continue }
            let query = Array(filteredRec.suffix(winN))

            // 短窗口提高门槛防单双字误触发；长窗口享额外长度置信奖励
            let scaleThreshold: Double
            let lengthBonus: Double
            switch winN {
            case 2:
                scaleThreshold = max(minBaseThreshold, 0.84)
                lengthBonus = 0.0
            case 3:
                scaleThreshold = max(minBaseThreshold, 0.72)
                lengthBonus = 0.02
            case 4:
                scaleThreshold = max(minBaseThreshold, 0.62)
                lengthBonus = 0.05
            case 5:
                scaleThreshold = minBaseThreshold
                lengthBonus = 0.07
            default:
                scaleThreshold = max(0.50, minBaseThreshold - 0.04)
                lengthBonus = 0.10
            }

            // 允许候选脚本片段长度在 [winN-1 ... winN+2] 浮动（完美兼容口播时跳读1~2个虚词如“还有/这个”！）
            let minSpan = max(winN, winN)
            let maxSpan = min(regionLen, winN + 2)

            let lastStart = searchEnd - minSpan
            guard lastStart >= searchStart else { continue }

            for candStart in searchStart...lastStart {
                // 首先做 O(1) 轻量级首尾快速剪枝：如果 query 里没有任何一个 token 与候选窗口内的拼音近似，直接跳过 DP！
                let sliceMaxEnd = min(searchEnd, candStart + maxSpan)
                let probeSlice = tokens[candStart..<sliceMaxEnd]
                var quickOverlap = 0
                for q in query {
                    if probeSlice.contains(where: { $0.accentFoldedPinyin == q.accentFoldedPinyin || $0.normalized == q.normalized }) {
                        quickOverlap += 1
                    }
                }
                if Double(quickOverlap) / Double(winN) < 0.45 {
                    continue
                }

                // 在 [winN ... maxSpan] 中选最佳贴合子段（兼容漏字跳词）
                let endUpper = min(searchEnd, candStart + maxSpan)
                for candEnd in (candStart + winN)...endUpper {
                    let scriptSlice = Array(tokens[candStart..<candEnd])
                    let dist = weightedPhoneticEditDistance(scriptSlice, query)
                    let denom = Double(max(winN, scriptSlice.count))
                    let rawSim = max(0.0, 1.0 - dist / denom)

                    if rawSim < scaleThreshold { continue }

                    let distance = abs(candStart - anchorCursor)
                    let locality = 1.0 / (1.0 + localityWeight * Double(distance))
                    var effective = (rawSim + lengthBonus) * locality
                    if candEnd < anchorCursor {
                        effective -= backwardPenalty
                    }

                    if effective >= scaleThreshold {
                        if bestHit == nil || effective > bestHit!.effectiveScore {
                            bestHit = LocalAlignmentHit(
                                endTokenIndex: candEnd,
                                rawSim: rawSim,
                                effectiveScore: effective
                            )
                        }
                    }
                }
            }
        }

        return bestHit
    }

    // MARK: - 拼音加权编辑距离

    private func weightedPhoneticEditDistance(_ a: [AlignedScriptToken], _ b: [AlignedScriptToken]) -> Double {
        if a.isEmpty { return Double(b.count) }
        if b.isEmpty { return Double(a.count) }

        var prev = (0...b.count).map { Double($0) }
        var curr = [Double](repeating: 0, count: b.count + 1)

        for i in 1...a.count {
            curr[0] = Double(i)
            let tokA = a[i - 1]
            for j in 1...b.count {
                let tokB = b[j - 1]
                let subCost = tokenSubstitutionCost(tokA, tokB)
                let insCost: Double = (tokB.surface == "十" || tokB.surface == "百" || tokB.surface == "千") ? 0.18 : 0.88
                let delCost: Double = (tokA.surface == "十" || tokA.surface == "百" || tokA.surface == "千") ? 0.18 : 0.85

                curr[j] = min(
                    prev[j] + delCost,
                    curr[j - 1] + insCost,
                    prev[j - 1] + subCost
                )
            }
            prev = curr
        }
        return prev[b.count]
    }

    private func tokenSubstitutionCost(_ a: AlignedScriptToken, _ b: AlignedScriptToken) -> Double {
        if a.normalized == b.normalized { return 0.0 }
        if !a.pinyin.isEmpty && a.pinyin == b.pinyin { return 0.05 }
        if !a.accentFoldedPinyin.isEmpty && a.accentFoldedPinyin == b.accentFoldedPinyin { return 0.20 }
        return 1.0
    }

    private func scriptNearCursorContainsChongLai(cursor: Int) -> Bool {
        let lo = max(0, cursor - 4)
        let hi = min(tokens.count, cursor + 12)
        guard hi - lo >= 2 else { return false }
        for k in lo..<(hi - 1) {
            let firstMatch = (tokens[k].surface == "重" || tokens[k].pinyin == "chong")
            let secondMatch = (tokens[k + 1].surface == "来" || tokens[k + 1].pinyin == "lai")
            if firstMatch && secondMatch { return true }
        }
        return false
    }

    private func stripPureFillerTail(_ recTokens: [AlignedScriptToken], nearCursor cursor: Int) -> [AlignedScriptToken] {
        let fillers: Set<String> = ["嗯", "呃", "额", "啊", "噢", "诶"]
        let lo = max(0, cursor - 2)
        let hi = min(tokens.count, cursor + 10)
        let nearbySurfaces = Set(tokens[lo..<hi].map(\.surface))

        return recTokens.filter { tok in
            if fillers.contains(tok.surface) && !nearbySurfaces.contains(tok.surface) {
                return false
            }
            return true
        }
    }

    // MARK: - 字符与拼音工具

    public static func isCJKIdeograph(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF,
                 0x4E00...0x9FFF,
                 0xF900...0xFAFF,
                 0x20000...0x2FA1F:
                return true
            default:
                return false
            }
        }
    }

    private static func canonicalChineseChar(_ ch: Character) -> String {
        switch ch {
        case "零", "〇": return "0"
        case "一", "幺": return "1"
        case "二", "两": return "2"
        case "三": return "3"
        case "四": return "4"
        case "五": return "5"
        case "六": return "6"
        case "七": return "7"
        case "八": return "8"
        case "九": return "9"
        default: return String(ch)
        }
    }

    private static func digitPinyin(_ ch: Character) -> String {
        switch ch {
        case "0": return "ling"
        case "1": return "yi"
        case "2": return "er"
        case "3": return "san"
        case "4": return "si"
        case "5": return "wu"
        case "6": return "liu"
        case "7": return "qi"
        case "8": return "ba"
        case "9": return "jiu"
        default: return String(ch)
        }
    }

    private static func toPinyin(_ str: String) -> String {
        guard let latin = str.applyingTransform(.toLatin, reverse: false),
              let stripped = latin.applyingTransform(.stripCombiningMarks, reverse: false) else {
            return str.lowercased()
        }
        return stripped
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
    }

    private static func foldMandarinAccent(_ py: String) -> String {
        guard !py.isEmpty else { return py }
        var s = py
        if s.hasPrefix("zh") {
            s = "z" + s.dropFirst(2)
        } else if s.hasPrefix("ch") {
            s = "c" + s.dropFirst(2)
        } else if s.hasPrefix("sh") {
            s = "s" + s.dropFirst(2)
        } else if s.hasPrefix("l") {
            s = "n" + s.dropFirst(1)
        }

        if s.hasSuffix("ang") {
            s = String(s.dropLast(1))
        } else if s.hasSuffix("eng") {
            s = String(s.dropLast(1))
        } else if s.hasSuffix("ing") {
            s = String(s.dropLast(1))
        }
        return s
    }
}
