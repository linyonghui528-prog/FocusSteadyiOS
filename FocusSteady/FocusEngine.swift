import AVFoundation
import CoreImage
import CoreVideo
import Foundation

enum ProcessingStage: String {
    case analyzing = "分析轨迹"
    case rendering = "渲染稳定"
}

/// 处理流程：两遍扫描。
/// 第一遍只读低分辨率帧，算全局运动 + 主体轨迹，得到每帧裁切方案；
/// 第二遍按原分辨率重新解码，按方案裁切放大并写盘，音频原样透传。
final class FocusEngine {
    private let queue = DispatchQueue(label: "focussteady.engine", qos: .userInitiated)
    private let context = CIContext(options: [CIContextOption.cacheIntermediates: false])

    struct AnalysisData {
        var motions: [FrameMotion]
        var centers: [CGPoint?]
        var shakeLevel: Double
    }

    func process(sourceURL: URL,
                 subjectRect: CGRect?,
                 subjectTime: Double,
                 lockSubject: Bool,
                 zoomCap: CGFloat,
                 trimStart: Double,
                 trimEnd: Double,
                 progress: @escaping (ProcessingStage, Double) -> Void,
                 completion: @escaping (Result<URL, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            do {
                let asset = AVURLAsset(url: sourceURL)
                let prepared = try CompositionFactory.prepare(asset: asset,
                                                              trimStart: trimStart,
                                                              trimEnd: trimEnd)
                let analysis = try self.analyze(prepared: prepared,
                                                subjectRect: subjectRect,
                                                subjectTime: subjectTime,
                                                progress: progress)
                // 抖动越厉害，平滑窗口拉得越宽 —— 由实际运动量级自适应，不再写死
                let smoothScale = max(0.6, min(1.6, 0.85 + analysis.shakeLevel * 90))
                let plan = FocusPlanner.build(motions: analysis.motions,
                                              subjectCenters: analysis.centers,
                                              frameRate: prepared.frameRate,
                                              lockSubject: lockSubject,
                                              zoomCap: zoomCap,
                                              smoothScale: CGFloat(smoothScale))
                guard !plan.frames.isEmpty else {
                    throw FocusError.renderFailed("没有解析出任何画面")
                }
                let output = try self.render(asset: asset,
                                             plan: plan,
                                             trimStart: trimStart,
                                             trimEnd: trimEnd,
                                             progress: progress)
                completion(.success(output))
            } catch {
                completion(.failure(error))
            }
        }
    }

    // MARK: - 第一遍：分析

    private func analyze(prepared: PreparedComposition,
                         subjectRect: CGRect?,
                         subjectTime: Double,
                         progress: @escaping (ProcessingStage, Double) -> Void) throws -> AnalysisData {

        let reader = try AVAssetReader(asset: prepared.composition)
        let output = CompositionFactory.videoOutput(for: prepared)
        guard reader.canAdd(output) else {
            throw FocusError.readerFailed("无法添加分析输出")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw FocusError.readerFailed(reader.error?.localizedDescription ?? "分析读取器启动失败")
        }

        let estimator = MotionEstimator()
        var tracker: SubjectTracker?
        // 用户在进度条上挑的那一帧才是跟踪起点：框是按那一帧画的。
        // 掐头去尾后时间轴归零，所以先把绝对时间换算成裁切段内的相对时间。
        let relativeTime = max(0, subjectTime - prepared.startOffset)
        let seedIndex = max(0, Int((relativeTime * Double(prepared.frameRate)).rounded()))

        let seconds = max(prepared.duration.seconds, 0.1)
        let totalFrames = max(1, Int(seconds * Double(prepared.frameRate)))
        let analysisScale = min(1.0, 640.0 / max(prepared.renderSize.width, 1))
        let analysisWidth = prepared.renderSize.width * analysisScale
        let analysisHeight = prepared.renderSize.height * analysisScale
        let analysisRect = CGRect(x: 0, y: 0, width: analysisWidth, height: analysisHeight)

        var motions: [FrameMotion] = []
        var centers: [CGPoint?] = []
        var lastCenter: CGPoint?
        var index = 0

        while let sample = output.copyNextSampleBuffer() {
            autoreleasepool {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let image = CIImage(cvPixelBuffer: buffer)
                let scaled = image.transformed(by: CGAffineTransform(scaleX: analysisScale,
                                                                     y: analysisScale))
                if let cgImage = context.createCGImage(scaled, from: analysisRect),
                   let gray = GrayFrame(cgImage: cgImage, targetWidth: 240) {
                    motions.append(estimator.estimate(current: cgImage, gray: gray))
                } else {
                    motions.append(FrameMotion())
                }

                if index >= seedIndex {
                    if tracker == nil, let rect = subjectRect {
                        tracker = SubjectTracker(rectNormalizedTopLeft: rect)
                    }
                    if let tracker = tracker {
                        if let box = tracker.track(pixelBuffer: buffer) {
                            lastCenter = CGPoint(x: box.midX, y: box.midY)
                        }
                        centers.append(lastCenter)
                    } else {
                        centers.append(nil)
                    }
                } else {
                    centers.append(nil)
                }

                index += 1
                let fraction = min(1.0, Double(index) / Double(totalFrames))
                progress(.analyzing, fraction * 0.45)
            }
        }

        if motions.isEmpty {
            // 极端情况：一帧都没解出来，退化成不裁切的直通
            motions = [FrameMotion()]
            centers = [nil]
        }

        // 抖动量级：逐帧位移的平均幅值（用来决定平滑窗口放多宽）
        var magnitudeSum: Double = 0
        for motion in motions {
            magnitudeSum += sqrt(Double(motion.dx * motion.dx + motion.dy * motion.dy))
        }
        let shakeLevel = magnitudeSum / Double(max(1, motions.count))

        return AnalysisData(motions: motions, centers: centers, shakeLevel: shakeLevel)
    }

    // MARK: - 第二遍：渲染

    private func render(asset: AVAsset,
                        plan: FocusPlan,
                        trimStart: Double,
                        trimEnd: Double,
                        progress: @escaping (ProcessingStage, Double) -> Void) throws -> URL {

        let prepared = try CompositionFactory.prepare(asset: asset,
                                                      trimStart: trimStart,
                                                      trimEnd: trimEnd)
        let width = Int(prepared.renderSize.width)
        let height = Int(prepared.renderSize.height)
        let fps = max(prepared.frameRate, 24)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("FocusSteady-\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        let reader = try AVAssetReader(asset: prepared.composition)
        let videoOutput = CompositionFactory.videoOutput(for: prepared)
        guard reader.canAdd(videoOutput) else {
            throw FocusError.readerFailed("无法添加渲染输出")
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack = prepared.audioTrack {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            if reader.canAdd(out) {
                reader.add(out)
                audioOutput = out
            }
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let bitrate = min(60_000_000, max(4_000_000, Int(Double(width * height) * Double(fps) * 0.12)))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ] as [String: Any]
        ]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw FocusError.writerFailed("无法添加视频写入")
        }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )

        // 音频走透传：outputSettings 为 nil 时，格式由第一个样本自动确定，避免转码失败
        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        guard writer.startWriting() else {
            throw FocusError.writerFailed(writer.error?.localizedDescription ?? "写入器启动失败")
        }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            writer.cancelWriting()
            throw FocusError.readerFailed(reader.error?.localizedDescription ?? "读取器启动失败")
        }

        let group = DispatchGroup()
        let renderQueue = DispatchQueue(label: "focussteady.render")
        let audioQueue = DispatchQueue(label: "focussteady.audio")
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let renderSize = CGSize(width: width, height: height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let totalFrames = max(1, plan.frames.count)
        var frameIndex = 0

        group.enter()
        videoInput.requestMediaDataWhenReady(on: renderQueue) { [weak self] in
            guard let self = self else {
                group.leave()
                return
            }
            while videoInput.isReadyForMoreMediaData {
                guard let sample = videoOutput.copyNextSampleBuffer() else {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                guard let buffer = CMSampleBufferGetImageBuffer(sample),
                      let pool = adaptor.pixelBufferPool else { continue }

                let index = max(0, min(frameIndex, plan.frames.count - 1))
                let planned = plan.frames[index]
                let image = self.makeFrameImage(buffer: buffer, planned: planned, size: renderSize)

                var target: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target)
                if let target = target {
                    self.context.render(image, to: target, bounds: bounds, colorSpace: colorSpace)
                    adaptor.append(target, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sample))
                }

                frameIndex += 1
                let fraction = min(1.0, Double(frameIndex) / Double(totalFrames))
                progress(.rendering, 0.45 + fraction * 0.55)
            }
        }

        if let audioInput = audioInput, let audioOutput = audioOutput {
            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    guard let sample = audioOutput.copyNextSampleBuffer() else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    audioInput.append(sample)
                }
            }
        }

        group.wait()

        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()

        if writer.status == .failed {
            throw FocusError.writerFailed(writer.error?.localizedDescription ?? "写入失败")
        }
        if reader.status == .failed {
            throw FocusError.readerFailed(reader.error?.localizedDescription ?? "读取失败")
        }
        return outputURL
    }

    /// 把一帧按"裁切窗口中心 + 放大倍数"重投影到输出尺寸
    private func makeFrameImage(buffer: CVPixelBuffer, planned: PlannedFrame, size: CGSize) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer)
        let zoom = max(planned.zoom, 1.0)

        // planned.center 用左上角原点、y 向下；CIImage 用左下角原点、y 向上
        let centerX = planned.center.x * size.width
        let centerY = (1 - planned.center.y) * size.height

        let shift = CGAffineTransform(translationX: size.width / 2 - centerX,
                                      y: size.height / 2 - centerY)
        let scale = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
            .scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -size.width / 2, y: -size.height / 2)

        let transformed = image.transformed(by: shift.concatenating(scale))
        return transformed.cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
    }
}
