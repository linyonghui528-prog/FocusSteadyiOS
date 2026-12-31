import CoreGraphics
import Foundation

enum FocusPlanMode: String {
    case stabilize = "纯防抖"
    case follow = "主体跟随"
}

struct PlannedFrame {
    var center: CGPoint      // 归一化，左上角原点：裁切窗口中心
    var zoom: CGFloat        // 放大倍数，越大裁切越多
}

struct FocusPlan {
    var frames: [PlannedFrame]
    var zoom: CGFloat
    var mode: FocusPlanMode
}

enum FocusPlanner {

    /// 把逐帧运动与主体轨迹转成"每帧裁切窗口中心 + 固定放大倍数"
    static func build(motions: [FrameMotion],
                      subjectCenters: [CGPoint?],
                      frameRate: Float,
                      lockSubject: Bool) -> FocusPlan {
        let count = motions.count
        guard count > 0 else {
            return FocusPlan(frames: [], zoom: 1.05, mode: .stabilize)
        }
        let fps = max(frameRate, 24)

        // 1. 累积位移：contentPath[i] = 画面内容相对首帧整体平移了多少
        var contentPath = [CGPoint](repeating: .zero, count: count)
        var accumulated = CGPoint.zero
        for index in 0..<count {
            if index > 0 {
                accumulated.x += motions[index].dx
                accumulated.y += motions[index].dy
            }
            contentPath[index] = accumulated
        }

        // 2. 平滑轨迹。裁切窗口要沿平滑轨迹走，所以窗口偏移 = 实际轨迹 - 平滑轨迹，
        //    剩下的高频抖动被抵消掉，同时偏移量天然有界，不会把画面带走。
        let smoothedPath = smooth(contentPath, halfWindow: max(3, Int(fps / 2)))
        var correction = [CGPoint](repeating: .zero, count: count)
        for index in 0..<count {
            correction[index] = CGPoint(x: contentPath[index].x - smoothedPath[index].x,
                                        y: contentPath[index].y - smoothedPath[index].y)
        }

        // 3. 主体轨迹（缺失帧用上一帧结果顶替）
        var centers = subjectCenters
        if centers.count != count {
            centers = Array(repeating: nil, count: count)
        }
        var useSubject = lockSubject && centers.contains(where: { $0 != nil })
        var subjectPath = [CGPoint](repeating: CGPoint(x: 0.5, y: 0.5), count: count)
        if useSubject {
            var last: CGPoint?
            for index in 0..<count {
                if let center = centers[index] { last = center }
                if let value = last { subjectPath[index] = value }
            }
            subjectPath = smooth(subjectPath, halfWindow: max(4, Int(fps)))
        } else {
            useSubject = false
        }

        // 4. 每帧需要的偏移量
        var offsets = [CGPoint](repeating: .zero, count: count)
        for index in 0..<count {
            if useSubject {
                offsets[index] = CGPoint(x: subjectPath[index].x - 0.5,
                                         y: subjectPath[index].y - 0.5)
            } else {
                offsets[index] = correction[index]
            }
        }

        var maxOffset: CGFloat = 0
        for offset in offsets {
            maxOffset = max(maxOffset, max(abs(offset.x), abs(offset.y)))
        }
        maxOffset = min(maxOffset, 0.45)

        // 5. 由偏移量反推所需放大倍数：窗口要能整体留在画面内
        let maxZoom: CGFloat = useSubject ? 1.8 : 1.35
        var zoom: CGFloat = 1.05
        if maxOffset > 0.002 {
            zoom = 1 / max(0.1, 1 - 2 * maxOffset)
        }
        zoom = min(max(zoom, 1.05), maxZoom)

        // 6. 放大倍数封顶后，按可容纳的偏移量等比压缩，保证不出现黑边
        let budget = max(0.0, 0.5 - 0.5 / zoom)
        let gain = maxOffset > 0.0001 ? min(1.0, budget / maxOffset) : 1.0
        let limit = 0.5 - 0.5 / zoom

        var frames = [PlannedFrame](repeating: PlannedFrame(center: CGPoint(x: 0.5, y: 0.5), zoom: zoom),
                                    count: count)
        for index in 0..<count {
            var x = 0.5 + offsets[index].x * gain
            var y = 0.5 + offsets[index].y * gain
            x = min(max(x, limit), 1 - limit)
            y = min(max(y, limit), 1 - limit)
            frames[index] = PlannedFrame(center: CGPoint(x: x, y: y), zoom: zoom)
        }

        return FocusPlan(frames: frames, zoom: zoom, mode: useSubject ? .follow : .stabilize)
    }

    /// 居中滑动平均，prefix sum 实现，O(n)
    private static func smooth(_ points: [CGPoint], halfWindow: Int) -> [CGPoint] {
        let count = points.count
        guard count > 0 else { return [] }
        let window = max(1, halfWindow)

        var prefixX = [Double](repeating: 0, count: count + 1)
        var prefixY = [Double](repeating: 0, count: count + 1)
        for index in 0..<count {
            prefixX[index + 1] = prefixX[index] + Double(points[index].x)
            prefixY[index + 1] = prefixY[index] + Double(points[index].y)
        }

        var result = [CGPoint](repeating: .zero, count: count)
        for index in 0..<count {
            let lower = max(0, index - window)
            let upper = min(count, index + window + 1)
            let span = Double(upper - lower)
            result[index] = CGPoint(x: (prefixX[upper] - prefixX[lower]) / span,
                                    y: (prefixY[upper] - prefixY[lower]) / span)
        }
        return result
    }
}
