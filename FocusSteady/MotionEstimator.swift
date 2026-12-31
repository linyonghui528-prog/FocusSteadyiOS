import CoreGraphics
import Foundation
import Vision

/// 一帧相对上一帧的全局位移，均为归一化值（占画面宽/高的比例）
struct FrameMotion {
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var confidence: Double = 0
}

/// 相邻帧全局运动估计。
/// 先用 Vision 做平移配准拿到候选位移，再用灰度差验证方向并做 ±1 像素细化，
/// 这样即使对 Vision 的坐标语义理解有偏差，也不会把抖动放大。
final class MotionEstimator {
    private var previousImage: CGImage?
    private var previousGray: GrayFrame?

    func reset() {
        previousImage = nil
        previousGray = nil
    }

    func estimate(current cgImage: CGImage, gray: GrayFrame) -> FrameMotion {
        defer {
            previousImage = cgImage
            previousGray = gray
        }

        guard let lastImage = previousImage,
              let lastGray = previousGray,
              lastGray.width == gray.width,
              lastGray.height == gray.height else {
            return FrameMotion(dx: 0, dy: 0, confidence: 0)
        }

        var seedX = 0
        var seedY = 0

        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: lastImage,
                                                             orientation: .up,
                                                             options: [:])
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            if let observation = request.results?.first as? VNImageTranslationAlignmentObservation {
                let transform = observation.alignmentTransform
                seedX = Int(transform.tx.rounded())
                seedY = -Int(transform.ty.rounded())   // Vision 的 y 轴朝上，换成图片行方向
            }
        } catch {
            seedX = 0
            seedY = 0
        }

        let maxShiftX = max(gray.width / 3, 1)
        let maxShiftY = max(gray.height / 3, 1)
        if abs(seedX) > maxShiftX || abs(seedY) > maxShiftY {
            seedX = 0
            seedY = 0
        }

        var bestX = seedX
        var bestY = seedY
        var bestError = gray.meanAbsDiff(with: lastGray, shiftX: seedX, shiftY: seedY)

        let mirroredError = gray.meanAbsDiff(with: lastGray, shiftX: -seedX, shiftY: -seedY)
        if mirroredError < bestError {
            bestX = -seedX
            bestY = -seedY
            bestError = mirroredError
        }

        var refinedX = bestX
        var refinedY = bestY
        for offsetY in -1...1 {
            for offsetX in -1...1 {
                let error = gray.meanAbsDiff(with: lastGray,
                                             shiftX: bestX + offsetX,
                                             shiftY: bestY + offsetY)
                if error < bestError {
                    bestError = error
                    refinedX = bestX + offsetX
                    refinedY = bestY + offsetY
                }
            }
        }

        // 画面剧烈变化（转场、闪光）时不要硬算，直接当作静止
        let rejectThreshold = 22.0
        guard bestError < rejectThreshold else {
            return FrameMotion(dx: 0, dy: 0, confidence: 0)
        }

        let confidence = max(0, min(1, 1 - bestError / rejectThreshold))
        return FrameMotion(dx: CGFloat(refinedX) / CGFloat(gray.width),
                           dy: CGFloat(refinedY) / CGFloat(gray.height),
                           confidence: confidence)
    }
}
