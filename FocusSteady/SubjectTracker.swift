import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// 主体跟踪：用 Vision 的时序跟踪，锁定用户在首帧划出的框。
///
/// 自愈能力（"自主学习"的一半）：如果跟踪连续多帧失财，就在当前帧用显著性检测
/// 重新找一次主体，挑一个位置最接近上一帧、尺寸又没离谱的候选框重建跟踪器，
/// 而不是像以前一样一路沿用旧框直到画面跟着跑偏。
final class SubjectTracker {
    private let handler = VNSequenceRequestHandler()
    private var observation: VNDetectedObjectObservation?
    private var lastRect: CGRect
    private var missStreak = 0
    private let maxMissStreak = 6
    private(set) var recoveryCount = 0

    /// rect 使用"归一化 + 左上角为原点 + y 向下"的坐标，便于直接对接 SwiftUI
    init?(rectNormalizedTopLeft rect: CGRect) {
        guard rect.width > 0.01, rect.height > 0.01 else { return nil }
        let visionRect = CGRect(x: rect.minX,
                                y: 1 - rect.maxY,
                                width: rect.width,
                                height: rect.height)
        observation = VNDetectedObjectObservation(boundingBox: visionRect)
        lastRect = rect
    }

    func track(pixelBuffer: CVPixelBuffer) -> CGRect? {
        guard let current = observation else { return lastRect }

        let request = VNTrackObjectRequest(detectedObjectObservation: current)
        request.trackingLevel = .fast

        var succeeded = false
        do {
            try handler.perform([request], on: pixelBuffer, orientation: .up)
            if let result = request.results?.first as? VNDetectedObjectObservation {
                let box = result.boundingBox
                let rect = CGRect(x: box.minX,
                                  y: 1 - box.maxY,
                                  width: box.width,
                                  height: box.height)
                if rect.width > 0.02, rect.height > 0.02 {
                    observation = result
                    lastRect = rect
                    succeeded = true
                }
            }
        } catch {
            succeeded = false
        }

        if succeeded {
            missStreak = 0
            return lastRect
        }

        missStreak += 1
        if missStreak >= maxMissStreak, let recovered = recover(pixelBuffer: pixelBuffer) {
            missStreak = 0
            recoveryCount += 1
            return recovered
        }
        return lastRect
    }

    /// 跟踪丢失后的重新捕获：显著性检测出几个候选，挑位置最近、尺寸最像上一个框的
    private func recover(pixelBuffer: CVPixelBuffer) -> CGRect? {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        let imageHandler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try imageHandler.perform([request])
        } catch {
            return nil
        }

        guard let saliency = request.results?.first,
              let objects = saliency.salientObjects,
              !objects.isEmpty else { return nil }

        let anchor = CGPoint(x: lastRect.midX, y: lastRect.midY)
        var best: VNDetectedObjectObservation?
        var bestScore: CGFloat = -1

        for candidate in objects {
            let box = candidate.boundingBox
            let width = box.width
            let height = box.height
            guard width > 0.02, height > 0.02 else { continue }
            // 尺寸不能和上一个框差太远，否则等于跳到别的物体上
            let sizeRatio = max(width / max(lastRect.width, 0.01),
                                height / max(lastRect.height, 0.01))
            guard sizeRatio > 0.35, sizeRatio < 2.8 else { continue }

            let center = CGPoint(x: box.midX, y: 1 - box.midY)
            let distance = hypot(center.x - anchor.x, center.y - anchor.y)
            guard distance < 0.4 else { continue }

            let score = (0.4 - distance) * 2 + (1.0 - abs(1.0 - sizeRatio)) * 0.3
            if score > bestScore {
                bestScore = score
                best = candidate
            }
        }

        guard let box = best?.boundingBox else { return nil }
        let rect = CGRect(x: box.minX,
                          y: 1 - box.maxY,
                          width: box.width,
                          height: box.height)
        observation = VNDetectedObjectObservation(boundingBox: box)
        lastRect = rect
        return rect
    }
}
