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
}

enum CompositionFactory {

    static func prepare(asset: AVAsset) throws -> PreparedComposition {
        guard let sourceVideo = asset.tracks(withMediaType: .video).first else {
            throw FocusError.noVideoTrack
        }
        let duration = asset.duration
        guard duration.seconds > 0.02 else {
            throw FocusError.readerFailed("视频时长异常")
        }

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw FocusError.readerFailed("无法创建视频轨道")
        }
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceVideo, at: .zero)
        videoTrack.preferredTransform = .identity

        var audioTrack: AVMutableCompositionTrack?
        if let sourceAudio = asset.tracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) {
            do {
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceAudio, at: .zero)
                audioTrack = track
            } catch {
                audioTrack = nil
            }
        }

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
                                   frameRate: fps)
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
