import CoreGraphics
import Foundation

/// 小尺寸灰度帧，用来给运动估计做"位移正确性校验"：
/// Vision 返回的位移方向如果理解反了，稳定会变成放大抖动，
/// 这里用两张图的灰度差直接投票选出正确方向。
struct GrayFrame {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init?(cgImage: CGImage, targetWidth: Int) {
        let sourceWidth = max(cgImage.width, 1)
        let sourceHeight = max(cgImage.height, 1)
        let scale = CGFloat(targetWidth) / CGFloat(sourceWidth)
        let w = max(16, Int((CGFloat(sourceWidth) * scale).rounded()))
        let h = max(16, Int((CGFloat(sourceHeight) * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceGray()
        var buffer = [UInt8](repeating: 0, count: w * h)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: base,
                                          width: w,
                                          height: h,
                                          bitsPerComponent: 8,
                                          bytesPerRow: w,
                                          space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                return false
            }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }

        self.width = w
        self.height = h
        self.pixels = buffer
    }

    /// 以 self 为"当前帧"、other 为"上一帧"，比较把上一帧整体平移 (shiftX, shiftY) 后与当前帧的灰度平均差。
    /// 坐标系：x 向右为正，y 向下为正（图片行方向）。
    func meanAbsDiff(with other: GrayFrame, shiftX: Int, shiftY: Int) -> Double {
        guard width == other.width, height == other.height else { return .infinity }

        let xStart = max(0, shiftX)
        let xEnd = min(width, width + shiftX)
        let yStart = max(0, shiftY)
        let yEnd = min(height, height + shiftY)
        guard xStart < xEnd, yStart < yEnd else { return .infinity }

        var sum = 0
        var count = 0
        for y in yStart..<yEnd {
            let currentRow = y * width
            let otherRow = (y - shiftY) * width
            for x in xStart..<xEnd {
                let a = Int(pixels[currentRow + x])
                let b = Int(other.pixels[otherRow + (x - shiftX)])
                sum += abs(a - b)
                count += 1
            }
        }
        guard count > 0 else { return .infinity }
        return Double(sum) / Double(count)
    }
}
