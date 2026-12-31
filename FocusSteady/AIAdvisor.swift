import Foundation

/// AI 学出来的建议：下次处理自动套用的参数。
struct AIAdvice {
    var level: CenteringLevel
    var autoSave: Bool
    var lockSubject: Bool
    var note: String
    var runCount: Int
}

/// 端上的「自主学习」：不用网络、不训练模型，只做两件事
/// 1. 记住你每次处理时的选择（跟焦强度、是否锁主体、是否自动存相册、有没有掐头去尾），
///    带衰减地做加权统计，下次导入自动套用你最近偏好的组合；
/// 2. 把统计结果翻译成一句人话，告诉你"AI 现在按什么习惯在干活"。
final class AIAdvisor {
    static let shared = AIAdvisor()

    private let defaults = UserDefaults.standard
    private let runsKey = "ai.focus.runs"
    private let levelKey = "ai.focus.levelScores"
    private let autoSaveKey = "ai.focus.autoSaveScore"
    private let lockKey = "ai.focus.lockScore"
    private let trimKey = "ai.focus.trimScore"
    private let decay: Double = 0.92

    private init() {}

    var runCount: Int {
        defaults.integer(forKey: runsKey)
    }

    func record(level: CenteringLevel,
                autoSave: Bool,
                lockSubject: Bool,
                trimUsed: Bool) {
        var scores = levelScores()
        for key in Array(scores.keys) {
            scores[key] = (scores[key] ?? 0) * decay
        }
        scores[level.rawValue] = (scores[level.rawValue] ?? 0) + 1
        defaults.set(scores, forKey: levelKey)

        defaults.set(retained(defaults.double(forKey: autoSaveKey)) + (autoSave ? 1 : 0),
                     forKey: autoSaveKey)
        defaults.set(retained(defaults.double(forKey: lockKey)) + (lockSubject ? 1 : 0),
                     forKey: lockKey)
        defaults.set(retained(defaults.double(forKey: trimKey)) + (trimUsed ? 1 : 0),
                     forKey: trimKey)
        defaults.set(runCount + 1, forKey: runsKey)
    }

    func advice() -> AIAdvice {
        let total = Double(runCount)
        let scores = levelScores()
        var bestLevel = CenteringLevel.normal
        var bestScore: Double = -1
        for level in CenteringLevel.allCases {
            let score = scores[level.rawValue] ?? 0
            if score > bestScore {
                bestScore = score
                bestLevel = level
            }
        }

        let autoSaveRatio = total > 0 ? defaults.double(forKey: autoSaveKey) / total : 1
        let lockRatio = total > 0 ? defaults.double(forKey: lockKey) / total : 1
        let trimRatio = total > 0 ? defaults.double(forKey: trimKey) / total : 0

        var parts: [String] = [bestLevel.title]
        let autoSave = autoSaveRatio >= 0.5
        parts.append(autoSave ? "自动存相册" : "不自动存")
        let lock = lockRatio >= 0.5
        if lock {
            parts.append("锁主体")
        }
        if trimRatio >= 0.6 {
            parts.append("常掐头去尾")
        }

        let note: String
        if runCount == 0 {
            note = "AI：还没有你的使用记录，先按标准跑，处理几次后会自动贴合你的习惯"
        } else {
            note = "AI 已按你的习惯：\(parts.joined(separator: " · "))（\(runCount) 次记录）"
        }

        return AIAdvice(level: bestLevel, autoSave: autoSave, lockSubject: lock, note: note, runCount: runCount)
    }

    func reset() {
        defaults.removeObject(forKey: runsKey)
        defaults.removeObject(forKey: levelKey)
        defaults.removeObject(forKey: autoSaveKey)
        defaults.removeObject(forKey: lockKey)
        defaults.removeObject(forKey: trimKey)
    }

    private func retained(_ value: Double) -> Double {
        value * decay
    }

    private func levelScores() -> [String: Double] {
        (defaults.dictionary(forKey: levelKey) as? [String: Double]) ?? [:]
    }
}
