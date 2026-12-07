import Foundation

// MARK: - 词元与视觉行数据结构

public struct AlignedScriptToken: Equatable, Sendable {
    public let index: Int
    public let surface: String
    public let normalized: String
    public let pinyin: String
    public let accentFoldedPinyin: String
    /// 在原始文稿 Character 序列中的位置偏移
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
    public let confidence: Double
}

// MARK: - 中文拼音+同音字+平翘舌前后鼻音容错语速对齐器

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
                // 过滤口语中偶尔夹杂但无需强卡住的数字量词“十/百”不做跳过，而是正常入列并做数字归一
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
                // 连续英文单词聚合为一个 token (例如 "AI", "iPhone", "App")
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

    /// 将文稿按悬浮卡片当前宽度与字号切分为舒适阅读短句行，保留精确字符与 Token 映射
    public func buildDisplayLines(maxCharsPerLine: Int) -> [PrompterDisplayLine] {
        let clampedLimit = max(7, min(32, maxCharsPerLine))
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
            let hitSoftPunctuation = breakPunctuation.contains(ch) && visualWidth >= Int(Double(clampedLimit * 2) * 0.58)
            let hitHardLimit = visualWidth >= clampedLimit * 2

            // 若下一个字符仍是英文字母，则把当前英文词走完再断行
            let midEnglishWord = ch.isLetter && (idx + 1 < chars.count) && chars[idx + 1].isLetter

            if (hitSoftPunctuation || (hitHardLimit && !midEnglishWord)) && currentSpan > 0 {
                // 如果紧接着下一个字符是标点符号，把标点一并收入本行避免行首孤立标点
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

        // 为每一行绑定起止 Token 索引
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

    /// 根据当前 Token 游标查找对应的视觉行号
    public static func lineIndex(forTokenCursor cursor: Int, in lines: [PrompterDisplayLine]) -> Int {
        guard !lines.isEmpty else { return 0 }
        for line in lines {
            if cursor < line.endTokenIndex {
                return line.id
            }
        }
        return lines[lines.count - 1].id
    }

    // MARK: - 实时滑动窗口语音对齐核心算法

    public func align(
        recognizedTranscript: String,
        currentCursor: Int,
        elapsedSinceLastMatch: TimeInterval = 0,
        allowRedoVoiceCommand: Bool = true
    ) -> SpeechAlignmentOutcome {
        guard !tokens.isEmpty else {
            return SpeechAlignmentOutcome(cursorTokenIndex: 0, matched: false, triggeredRedoCommand: false, confidence: 0)
        }

        let cleanCursor = max(0, min(currentCursor, tokens.count))
        let recTokens = Self.tokenize(recognizedTranscript)
        guard recTokens.count >= 2 else {
            return SpeechAlignmentOutcome(cursorTokenIndex: cleanCursor, matched: false, triggeredRedoCommand: false, confidence: 0)
        }

        // 1. 检测语音口令“重来”（兼容多音字“重”单字转拼音为 zhong / chong）
        if allowRedoVoiceCommand && recTokens.count >= 2 {
            let tail2 = Array(recTokens.suffix(2))
            let firstIsChong = (tail2[0].surface == "重" || tail2[0].pinyin == "chong" || tail2[0].pinyin == "zhong")
            let secondIsLai = (tail2[1].surface == "来" || tail2[1].pinyin == "lai")
            if firstIsChong && secondIsLai && !scriptNearCursorContainsChongLai(cursor: cleanCursor) {
                return SpeechAlignmentOutcome(
                    cursorTokenIndex: cleanCursor,
                    matched: false,
                    triggeredRedoCommand: true,
                    confidence: 1.0
                )
            }
        }

        // 2. 清理尾部独立语气词（“嗯”、“呃”、“啊”），若原稿附近不含该字则剥离
        let filteredRec = stripPureFillerTail(recTokens, nearCursor: cleanCursor)
        guard filteredRec.count >= 2 else {
            return SpeechAlignmentOutcome(cursorTokenIndex: cleanCursor, matched: false, triggeredRedoCommand: false, confidence: 0)
        }

        // 3. 动态窗口长度：刚开口 2~3 个字即可敏捷响应，连续朗读时采用 6 字窗口稳健防误跳
        let bufN = min(6, filteredRec.count)
        let querySlice = Array(filteredRec.suffix(bufN))

        // 4. 搜索区间：长时间脱稿即兴发挥 (>3.8s) 后自动拓宽前瞻范围，支持跳段接续
        let isWidened = elapsedSinceLastMatch > 3.8
        let lookBack = isWidened ? 18 : 6
        let lookAhead = isWidened ? 110 : 38

        let searchStart = max(0, cleanCursor - lookBack)
        let searchEnd = min(tokens.count, cleanCursor + lookAhead)
        let lastCandidate = searchEnd - bufN

        guard lastCandidate >= searchStart else {
            // 已接近全稿末尾最后几个字：尝试缩减匹配窗口完成收尾
            if cleanCursor < tokens.count {
                let remaining = tokens.count - cleanCursor
                let tailN = min(remaining, filteredRec.count)
                if tailN >= 1 {
                    let qTail = Array(filteredRec.suffix(tailN))
                    let sTail = Array(tokens.suffix(tailN))
                    let dist = weightedPhoneticEditDistance(sTail, qTail)
                    let sim = 1.0 - (dist / Double(tailN))
                    if sim >= 0.65 {
                        return SpeechAlignmentOutcome(
                            cursorTokenIndex: tokens.count,
                            matched: true,
                            triggeredRedoCommand: false,
                            confidence: sim
                        )
                    }
                }
            }
            return SpeechAlignmentOutcome(cursorTokenIndex: cleanCursor, matched: false, triggeredRedoCommand: false, confidence: 0)
        }

        let localityWeight: Double = isWidened ? 0.004 : 0.016
        let backwardPenalty: Double = 0.28
        // 短窗口(2~3字)提高门槛防止单双字巧合跳行；长窗口(4~6字)放宽容错适应吞字/数字连读
        let requiredThreshold: Double = (bufN <= 2) ? 0.78 : ((bufN == 3) ? 0.66 : 0.52)

        var bestEffectiveScore: Double = -.infinity
        var bestRawSimilarity: Double = 0
        var bestCandidateStart: Int = -1

        for cand in searchStart...lastCandidate {
            let candidateSlice = Array(tokens[cand..<(cand + bufN)])
            let editDist = weightedPhoneticEditDistance(candidateSlice, querySlice)
            let rawSim = max(0.0, 1.0 - (editDist / Double(bufN)))

            // 距离当前游标越近优先级越高，防止相同高频词跳到下文远处
            let distanceFromCursor = abs(cand - cleanCursor)
            let localityFactor = 1.0 / (1.0 + localityWeight * Double(distanceFromCursor))
            var effective = rawSim * localityFactor

            if cand + bufN < cleanCursor {
                effective -= backwardPenalty
            }

            if effective > bestEffectiveScore {
                bestEffectiveScore = effective
                bestRawSimilarity = rawSim
                bestCandidateStart = cand
            }
        }

        guard bestCandidateStart >= 0, bestEffectiveScore >= requiredThreshold else {
            return SpeechAlignmentOutcome(
                cursorTokenIndex: cleanCursor,
                matched: false,
                triggeredRedoCommand: false,
                confidence: max(0, bestRawSimilarity)
            )
        }

        let proposedCursor = min(tokens.count, bestCandidateStart + bufN)

        // 5. 防抖策略：流式语音识别在修正局部词句时可能产生 1~4 字的微小回退，保持游标稳态单向推进不乱跳
        if proposedCursor < cleanCursor && (cleanCursor - proposedCursor) <= 5 {
            return SpeechAlignmentOutcome(
                cursorTokenIndex: cleanCursor,
                matched: true,
                triggeredRedoCommand: false,
                confidence: bestRawSimilarity
            )
        }

        return SpeechAlignmentOutcome(
            cursorTokenIndex: proposedCursor,
            matched: true,
            triggeredRedoCommand: false,
            confidence: bestRawSimilarity
        )
    }

    // MARK: - 拼音加权编辑距离（同音字几乎零惩罚，平翘舌/前后鼻音低惩罚）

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
                // 中文数字如 "99" 读作 "九十九" 时多出一个 "十" 字，给 "十/百/千" 极低的插入惩罚 (0.2)
                let insCost: Double = (tokB.surface == "十" || tokB.surface == "百" || tokB.surface == "千") ? 0.20 : 1.0
                let delCost: Double = (tokA.surface == "十" || tokA.surface == "百" || tokA.surface == "千") ? 0.20 : 1.0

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
        if a.normalized == b.normalized {
            return 0.0
        }
        if !a.pinyin.isEmpty && a.pinyin == b.pinyin {
            // 同音字（如“账号”与“帐号”、“在”与“再”）
            return 0.06
        }
        if !a.accentFoldedPinyin.isEmpty && a.accentFoldedPinyin == b.accentFoldedPinyin {
            // 平翘舌 (z/zh, c/ch, s/sh) 或前后鼻音 (in/ing, en/eng, an/ang) 近似口音
            return 0.22
        }
        return 1.0
    }

    private func scriptNearCursorContainsChongLai(cursor: Int) -> Bool {
        let lo = max(0, cursor - 4)
        let hi = min(tokens.count, cursor + 12)
        guard hi - lo >= 2 else { return false }
        for k in lo..<(hi - 1) {
            let firstMatch = (tokens[k].surface == "重" || tokens[k].pinyin == "chong")
            let secondMatch = (tokens[k + 1].surface == "来" || tokens[k + 1].pinyin == "lai")
            if firstMatch && secondMatch {
                return true
            }
        }
        return false
    }

    private func stripPureFillerTail(_ recTokens: [AlignedScriptToken], nearCursor cursor: Int) -> [AlignedScriptToken] {
        let fillers: Set<String> = ["嗯", "呃", "额", "啊", "噢"]
        let lo = max(0, cursor - 2)
        let hi = min(tokens.count, cursor + 8)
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

    /// 折叠常见南北方普通话口音差异：zh/z, ch/c, sh/s, ang/an, eng/en, ing/in, l/n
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
