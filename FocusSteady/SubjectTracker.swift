import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// 主体跟踪：用 Vision 的时序跟踪，锁定用户在首帧划出的框。
/// 跟踪失败时返回上一帧结果，不会让整段处理中断。
final class SubjectTracker {
    private let handler = VNSequenceRequestHandler()
    private var observation: VNDetectedObjectObservation?
    private var lastRect: CGRect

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

        do {
            try handler.perform([request], on: pixelBuffer, orientation: .up)
        } catch {
            return lastRect
        }

        guard let result = request.results?.first as? VNDetectedObjectObservation else {
            return lastRect
        }

        observation = result

        let box = result.boundingBox
        let rect = CGRect(x: box.minX,
                          y: 1 - box.maxY,
                          width: box.width,
                          height: box.height)
        if rect.width > 0.02, rect.height > 0.02 {
            lastRect = rect
        }
        return lastRect
    }
}
