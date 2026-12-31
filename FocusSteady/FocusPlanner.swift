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

    static let minZoom: CGFloat = 1.05
    /// 纯防抖模式下的最大放大倍数
    static let maxStabilizeZoom: CGFloat = 1.35

    /// 把逐帧运动与主体轨迹转成裁切方案。
    ///
    /// 两条硬规则：
    /// 1. 整段视频只用一个恒定放大倍数 —— 绕不逐帧变焦，否则画面会一直放大缩小地抖；
    /// 2. 在这个倍数允许的范围内，窗口中心直接贴着主体走，主体落在画面正中。
    ///
    /// - Parameters:
    ///   - zoomCap: 放大上限。越小裁切越少、主体越容易偏离正中；越大越居中、裁切越多。
    ///   - smoothScale: 平滑窗口倍数，引擎按实际抖动量级给出。
    static func build(motions: [FrameMotion],
                      subjectCenters: [CGPoint?],
                      frameRate: Float,
                      lockSubject: Bool,
                      zoomCap: CGFloat,
                      smoothScale: CGFloat = 1.0) -> FocusPlan {
        let count = motions.count
        guard count > 0 else {
            return FocusPlan(frames: [], zoom: minZoom, mode: .stabilize)
        }
        let fps = max(frameRate, 24)
        let cap = max(minZoom, zoomCap)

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
        //    smoothScale 由引擎按实际抖动量级给出：抖得厉害的段用更宽的窗，压得更彻底
        let stabilizedWindow = max(3, Int(Double(fps) / 2 * Double(max(0.4, min(smoothScale, 2.0)))))
        let smoothedPath = smooth(contentPath, halfWindow: stabilizedWindow)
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
            // 平滑窗口放宽一些，把跟踪框的抖动吃掉（代价是主体跟随稍有滞后）
            subjectPath = smooth(subjectPath, halfWindow: max(3, Int(fps * 0.4)))

            // 从纯防抖平滑过渡到居中跟随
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
        var stabZoom = minZoom
        if maxStabOffset > 0.002 {
            stabZoom = 1 / max(0.1, 1 - 2 * maxStabOffset)
        }
        stabZoom = min(max(stabZoom, minZoom), maxStabilizeZoom)

        // 5. 跟随模式的恒定放大倍数
        //    取锁定段"所需放大"的 85 分位再封顶，而不是取最大值：
        //    避免某一帧主体贴到画面边上，就把整段视频都裁成特写。
        var zoom = stabZoom
        if useSubject {
            var required: [CGFloat] = []
            for index in 0..<count where subjectWeight[index] > 0.5 {
                required.append(requiredZoom(for: subjectPath[index], cap: cap))
            }
            if required.isEmpty {
                for index in 0..<count {
                    required.append(requiredZoom(for: subjectPath[index], cap: cap))
                }
            }
            let sorted = required.sorted()
            let pickIndex = min(sorted.count - 1,
                                Int((Double(sorted.count - 1) * 0.85).rounded()))
            zoom = min(max(sorted[pickIndex], minZoom), cap)
            zoom = max(zoom, stabZoom)
        }

        // 6. 每帧中心：放大恒定，主体在放得下的地方严格居中
        let limit = max(0, 0.5 - 0.5 / zoom)
        var frames = [PlannedFrame](repeating: PlannedFrame(center: CGPoint(x: 0.5, y: 0.5), zoom: zoom),
                                    count: count)
        for index in 0..<count {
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

        return FocusPlan(frames: frames, zoom: zoom, mode: useSubject ? .follow : .stabilize)
    }

    /// 要把这个点摆到窗口正中，窗口必须小到什么程度：Z >= 0.5 / 到最近边缘的距离
    private static func requiredZoom(for center: CGPoint, cap: CGFloat) -> CGFloat {
        let dx = min(max(center.x, 0), 1)
        let dy = min(max(center.y, 0), 1)
        let edge = max(0.02, min(min(dx, 1 - dx), min(dy, 1 - dy)))
        return min(0.5 / edge, cap)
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
