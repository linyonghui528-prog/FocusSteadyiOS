import AVFoundation
import CoreGraphics
import Foundation

enum FocusError: LocalizedError {
    case noVideoTrack
    case readerFailed(String)
    case writerFailed(String)
    case renderFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack:
            return "这个视频没有可用的视频轨道"
        case .readerFailed(let message):
            return "读取视频失败：\(message)"
        case .writerFailed(let message):
            return "写入视频失败：\(message)"
        case .renderFailed(let message):
            return "画面处理失败：\(message)"
        }
    }
}

/// 把原始 asset 组装成一个"已经摆正方向"的合成：后续所有解码出来的帧都是正立的，
/// 不必在每个环节重复处理旋转，避免方向算错导致输出横躺。
struct PreparedComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let videoTrack: AVMutableCompositionTrack
    let audioTrack: AVMutableCompositionTrack?
    let renderSize: CGSize
    let duration: CMTime
    let frameRate: Float
    /// 裁切起点（秒），用于把"框选帧的绝对时间"换算到裁切后的时间轴
    let startOffset: Double
}

enum CompositionFactory {

    /// - Parameters:
    ///   - trimStart: 掐头，从第几秒开始
    ///   - trimEnd: 去尾，到第几秒结束；<=0 表示到结尾
    static func prepare(asset: AVAsset,
                        trimStart: Double = 0,
                        trimEnd: Double = 0) throws -> PreparedComposition {
        guard let sourceVideo = asset.tracks(withMediaType: .video).first else {
            throw FocusError.noVideoTrack
        }
        let assetDuration = asset.duration
        guard assetDuration.seconds > 0.02 else {
            throw FocusError.readerFailed("视频时长异常")
        }

        let total = assetDuration.seconds
        let start = min(max(trimStart, 0), max(total - 0.2, 0))
        var end = (trimEnd > 0) ? min(trimEnd, total) : total
        if end < start + 0.2 { end = min(start + 0.2, total) }
        let keptSeconds = max(0.1, end - start)
        let keptRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                    duration: CMTime(seconds: keptSeconds, preferredTimescale: 600))

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw FocusError.readerFailed("无法创建视频轨道")
        }
        // 只保留选中区间，插入后时间轴自动归零，后续所有时间都相对裁切段
        try videoTrack.insertTimeRange(keptRange, of: sourceVideo, at: .zero)
        videoTrack.preferredTransform = .identity

        var audioTrack: AVMutableCompositionTrack?
        if let sourceAudio = asset.tracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
            do {
                try track.insertTimeRange(keptRange, of: sourceAudio, at: .zero)
                audioTrack = track
            } catch {
                audioTrack = nil
            }
        }
        let duration = composition.duration

        let sourceTransform = sourceVideo.preferredTransform
        let naturalSize = sourceVideo.naturalSize
        let bounding = CGRect(origin: .zero, size: naturalSize).applying(sourceTransform)

        var orientedWidth = abs(bounding.width)
        var orientedHeight = abs(bounding.height)
        if orientedWidth < 4 || orientedHeight < 4 {
            orientedWidth = naturalSize.width
            orientedHeight = naturalSize.height
        }
        // H.264 对奇数尺寸不友好，向下对齐到偶数
        let renderWidth = max(16, (orientedWidth / 2).rounded(.down) * 2)
        let renderHeight = max(16, (orientedHeight / 2).rounded(.down) * 2)
        let renderSize = CGSize(width: renderWidth, height: renderHeight)

        var orientedTransform = sourceTransform
        if abs(bounding.origin.x) > 0.01 || abs(bounding.origin.y) > 0.01 {
            orientedTransform = sourceTransform.concatenating(
                CGAffineTransform(translationX: -bounding.origin.x, y: -bounding.origin.y)
            )
        }
        let fillScale = CGAffineTransform(
            scaleX: renderWidth / max(orientedWidth, 1),
            y: renderHeight / max(orientedHeight, 1)
        )
        let finalTransform = orientedTransform.concatenating(fillScale)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize

        let fps = sourceVideo.nominalFrameRate > 1 ? sourceVideo.nominalFrameRate : 30
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))

        return PreparedComposition(composition: composition,
                                   videoComposition: videoComposition,
                                   videoTrack: videoTrack,
                                   audioTrack: audioTrack,
                                   renderSize: renderSize,
                                   duration: duration,
                                   frameRate: fps,
                                   startOffset: start)
    }

    static func videoOutput(for prepared: PreparedComposition) -> AVAssetReaderVideoCompositionOutput {
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [prepared.videoTrack],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        )
        output.videoComposition = prepared.videoComposition
        output.alwaysCopiesSampleData = false
        return output
    }
}
