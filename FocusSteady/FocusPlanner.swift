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

    /// 跟随模式下允许的最大放大倍数（4 倍 = 只留画面中间 1/4 区域）
    static let maxFollowZoom: CGFloat = 4.0
    /// 纯防抖模式下的最大放大倍数
    static let maxStabilizeZoom: CGFloat = 1.35

    /// 把逐帧运动与主体轨迹转成"每帧裁切窗口中心 + 每帧放大倍数"。
    /// 跟随模式严格遵守一条规则：主体始终落在画面正中，为此放大倍数按"窗口必须留在画面内"反推。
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

        // 2. 平滑轨迹：窗口沿平滑轨迹走，窗口偏移 = 实际轨迹 - 平滑轨迹
        let smoothedPath = smooth(contentPath, halfWindow: max(3, Int(fps / 2)))
        var correction = [CGPoint](repeating: .zero, count: count)
        for index in 0..<count {
            correction[index] = CGPoint(x: contentPath[index].x - smoothedPath[index].x,
                                        y: contentPath[index].y - smoothedPath[index].y)
        }

        // 3. 主体轨迹
        var centers = subjectCenters
        if centers.count != count {
            centers = Array(repeating: nil, count: count)
        }
        let firstValid = centers.firstIndex(where: { $0 != nil })
        let useSubject = lockSubject && firstValid != nil

        var subjectPath = [CGPoint](repeating: CGPoint(x: 0.5, y: 0.5), count: count)
        var subjectWeight = [CGFloat](repeating: 0, count: count)
        if useSubject, let seedIndex = firstValid {
            var last: CGPoint?
            for index in 0..<count {
                if let center = centers[index] { last = center }
                if let value = last { subjectPath[index] = value }
            }
            // 标记点之前回填第一个已知位置
            let seedValue = subjectPath[seedIndex]
            if seedIndex > 0 {
                for index in 0..<seedIndex { subjectPath[index] = seedValue }
            }
            // 平滑，窗口比防抖短一些，否则主体跟随会有明显滞后
            subjectPath = smooth(subjectPath, halfWindow: max(2, Int(fps * 0.25)))

            // 从纯防抖平滑过渡到居中跟随，避免标记点前后画面跳一下
            let fade = max(1, Int(fps * 0.5))
            for index in 0..<count {
                if index >= seedIndex {
                    subjectWeight[index] = 1
                } else if index >= seedIndex - fade {
                    subjectWeight[index] = CGFloat(index - (seedIndex - fade)) / CGFloat(fade)
                } else {
                    subjectWeight[index] = 0
                }
            }
        }

        // 4. 纯防抖模式的基础放大倍数
        var maxStabOffset: CGFloat = 0
        for value in correction {
            maxStabOffset = max(maxStabOffset, max(abs(value.x), abs(value.y)))
        }
        maxStabOffset = min(maxStabOffset, 0.45)
        var stabZoom: CGFloat = 1.05
        if maxStabOffset > 0.002 {
            stabZoom = 1 / max(0.1, 1 - 2 * maxStabOffset)
        }
        stabZoom = min(max(stabZoom, 1.05), maxStabilizeZoom)

        // 5. 每帧放大倍数
        var zoomFrames = [CGFloat](repeating: stabZoom, count: count)
        if useSubject {
            // 主体离最近画面边缘越近，窗口得越小（放大越多）才能把它摆到正中
            for index in 0..<count where subjectWeight[index] > 0.01 {
                zoomFrames[index] = max(zoomFrames[index], requiredZoom(for: subjectPath[index]))
            }
            // 用滑动最大值把放大提前"垫"起来，避免主体一靠近边缘就突然拉近
            zoomFrames = slidingMax(zoomFrames, halfWindow: max(2, Int(fps * 0.6)))
            zoomFrames = smoothScalar(zoomFrames, halfWindow: max(2, Int(fps * 0.2)))
            // 平滑之后仍要保证每帧都够用，否则会出现黑边或主体偏心
            for index in 0..<count where subjectWeight[index] > 0.01 {
                zoomFrames[index] = max(zoomFrames[index], requiredZoom(for: subjectPath[index]))
            }
        }

        // 6. 每帧中心：主体权重为 1 时严格落在正中
        var frames = [PlannedFrame](repeating: PlannedFrame(center: CGPoint(x: 0.5, y: 0.5), zoom: stabZoom),
                                    count: count)
        for index in 0..<count {
            let zoom = max(zoomFrames[index], 1.0)
            let limit = max(0, 0.5 - 0.5 / zoom)

            let stabCenter = CGPoint(x: 0.5 + correction[index].x,
                                     y: 0.5 + correction[index].y)
            let weight = useSubject ? subjectWeight[index] : 0
            var target = stabCenter
            if weight > 0 {
                let lock = subjectPath[index]
                target = CGPoint(x: stabCenter.x + (lock.x - stabCenter.x) * weight,
                                 y: stabCenter.y + (lock.y - stabCenter.y) * weight)
            }

            let x = min(max(target.x, limit), 1 - limit)
            let y = min(max(target.y, limit), 1 - limit)
            frames[index] = PlannedFrame(center: CGPoint(x: x, y: y), zoom: zoom)
        }

        let peakZoom = zoomFrames.max() ?? stabZoom
        return FocusPlan(frames: frames,
                         zoom: peakZoom,
                         mode: useSubject ? .follow : .stabilize)
    }

    /// 要把这个点摆到窗口正中，窗口必须小到什么程度：Z >= 0.5 / 到最近边缘的距离
    private static func requiredZoom(for center: CGPoint) -> CGFloat {
        let dx = min(max(center.x, 0), 1)
        let dy = min(max(center.y, 0), 1)
        let edge = max(0.02, min(min(dx, 1 - dx), min(dy, 1 - dy)))
        return min(0.5 / edge, maxFollowZoom)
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

    /// 居中滑动最大值
    private static func slidingMax(_ values: [CGFloat], halfWindow: Int) -> [CGFloat] {
        let count = values.count
        guard count > 0 else { return [] }
        let window = max(0, halfWindow)
        var result = [CGFloat](repeating: 1, count: count)
        for index in 0..<count {
            let lower = max(0, index - window)
            let upper = min(count - 1, index + window)
            var peak: CGFloat = 1
            for cursor in lower...upper {
                peak = max(peak, values[cursor])
            }
            result[index] = peak
        }
        return result
    }

    /// 标量居中滑动平均
    private static func smoothScalar(_ values: [CGFloat], halfWindow: Int) -> [CGFloat] {
        let count = values.count
        guard count > 0 else { return [] }
        let window = max(1, halfWindow)

        var prefix = [Double](repeating: 0, count: count + 1)
        for index in 0..<count {
            prefix[index + 1] = prefix[index] + Double(values[index])
        }

        var result = [CGFloat](repeating: 1, count: count)
        for index in 0..<count {
            let lower = max(0, index - window)
            let upper = min(count, index + window + 1)
            let span = Double(upper - lower)
            result[index] = CGFloat((prefix[upper] - prefix[lower]) / span)
        }
        return result
    }
}
