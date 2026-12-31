import AVFoundation
import SwiftUI
import Vision

struct SubjectMarkView: View {
    @ObservedObject var job: VideoJob
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var frame: UIImage?
    @State private var generator: AVAssetImageGenerator?
    @State private var duration: Double = 0
    @State private var time: Double = 0
    @State private var isLoading = true
    @State private var rect: CGRect = .zero
    @State private var dragAnchor: CGPoint?
    @State private var loadToken = 0
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 0
    @State private var hint: String = "拖动进度条挑一帧（主体最清楚的那帧），再在画面上框住它"

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                preview
                    .frame(maxHeight: .infinity)

                scrubber
                    .padding(.horizontal)

                trimBar

                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                HStack(spacing: 10) {
                    Button {
                        autoDetect()
                    } label: {
                        Label("自动识别", systemImage: "person.crop.rectangle")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        rect = .zero
                        hint = "已清空：不框主体就只做纯画面防抖"
                    } label: {
                        Label("清空", systemImage: "eraser")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button {
                        job.subjectRect = rect.width > 0.02 ? rect : nil
                        // 框选帧必须落在导出范围内，否则跟踪起点会被裁掉
                        var start = trimStart
                        var end = trimEnd
                        if time < start { start = time }
                        if end > 0, time > end { end = time }
                        job.trimStart = start
                        job.trimEnd = end
                        job.subjectTime = time
                        dismiss()
                    } label: {
                        Text("保存").fontWeight(.semibold)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal)
            }
            .padding(.vertical)
            .navigationTitle("标记跟随主体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                await bootstrap()
            }
        }
    }

    private var preview: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                if let frame = frame {
                    Image(uiImage: frame)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                } else if isLoading {
                    ProgressView("正在读取画面…")
                        .frame(width: size.width, height: size.height)
                } else {
                    Text("这一帧读不出来，拖一下进度条换个位置")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(width: size.width, height: size.height)
                }

                if rect.width > 0 {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.accentColor, lineWidth: 2)
                        .background(Color.accentColor.opacity(0.15))
                        .frame(width: rect.width * size.width, height: rect.height * size.height)
                        .offset(x: rect.minX * size.width, y: rect.minY * size.height)
                }

                if isLoading, frame != nil {
                    ProgressView()
                        .padding(8)
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                        .padding(10)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        let anchor = dragAnchor ?? value.startLocation
                        dragAnchor = anchor
                        rect = Self.normalizedRect(from: anchor, to: value.location, in: size)
                    }
                    .onEnded { _ in
                        dragAnchor = nil
                        if rect.width > 0.02 {
                            hint = "框已选好，保存后会从这一帧开始跟踪"
                        }
                    }
            )
            .clipped()
        }
        .aspectRatio(previewAspect, contentMode: .fit)
    }

    /// 掐头去尾：用当前进度指针所在位置当作起点 / 终点
    private var trimBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    setTrimStart()
                } label: {
                    Label("设为起点", systemImage: "arrow.right.to.line")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)

                Button {
                    setTrimEnd()
                } label: {
                    Label("设为终点", systemImage: "arrow.left.to.line")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)

                Button {
                    trimStart = 0
                    trimEnd = 0
                    hint = "已取消裁切，导出整段"
                } label: {
                    Text("整段")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)

                Spacer(minLength: 0)
            }

            Text(trimSummary)
                .font(.caption2)
                .foregroundStyle(trimActive ? Color.accentColor : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal)
    }

    private var trimActive: Bool {
        trimStart > 0.05 || (trimEnd > 0 && duration > 0 && trimEnd < duration - 0.05)
    }

    private var trimSummary: String {
        let end = effectiveTrimEnd
        let length = max(0, end - trimStart)
        if !trimActive {
            return "导出整段（\(Self.format(seconds: duration))）"
        }
        return "导出 \(Self.format(seconds: trimStart)) – \(Self.format(seconds: end))，共 \(String(format: "%.1f", length))s"
    }

    private var effectiveTrimEnd: Double {
        if trimEnd > 0, trimEnd > trimStart + 0.1 { return trimEnd }
        return duration
    }

    private func setTrimStart() {
        let limit = max(0, (trimEnd > 0 ? trimEnd : duration) - 0.2)
        trimStart = min(time, limit)
        hint = "已把当前帧设为起点，只从这一帧往后导出"
    }

    private func setTrimEnd() {
        if time >= duration - 0.15 {
            trimEnd = 0
            hint = "已把终点设到片尾"
            return
        }
        trimEnd = max(time, trimStart + 0.2)
        hint = "已把当前帧设为终点，之后的画面不再导出"
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
            Slider(value: $time, in: 0...max(duration, 0.1)) { editing in
                guard !editing else { return }
                rect = .zero
                hint = "已换到这一帧，请重新框住主体"
                Task { await loadFrame(at: time) }
            }
            .disabled(duration <= 0)

            HStack(spacing: 12) {
                Button {
                    step(-0.1)
                } label: {
                    Image(systemName: "backward.frame.fill")
                }
                .buttonStyle(.borderless)

                Text("\(Self.format(seconds: time)) / \(Self.format(seconds: duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    step(0.1)
                } label: {
                    Image(systemName: "forward.frame.fill")
                }
                .buttonStyle(.borderless)

                Spacer()

                Text("这一帧作为跟踪起点")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// 让几何坐标和画面区域严格对齐，否则框选位置会偏
    private var previewAspect: CGFloat {
        if let frame = frame, frame.size.height > 1 {
            return frame.size.width / frame.size.height
        }
        return 16.0 / 9.0
    }

    private static func normalizedRect(from start: CGPoint, to end: CGPoint, in size: CGSize) -> CGRect {
        guard size.width > 1, size.height > 1 else { return .zero }
        let x0 = min(start.x, end.x) / size.width
        let x1 = max(start.x, end.x) / size.width
        let y0 = min(start.y, end.y) / size.height
        let y1 = max(start.y, end.y) / size.height
        let x = max(0, min(1, x0))
        let y = max(0, min(1, y0))
        let w = max(0, min(1 - x, x1 - x0))
        let h = max(0, min(1 - y, y1 - y0))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func format(seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let total = Int(seconds)
        let minutes = total / 60
        let tenths = Int((seconds - Double(total)) * 10)
        return String(format: "%d:%02d.%d", minutes, total % 60, tenths)
    }

    private func bootstrap() async {
        let asset = AVURLAsset(url: job.sourceURL)
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.maximumSize = CGSize(width: 1280, height: 1280)
        imageGenerator.requestedTimeToleranceBefore = .zero
        imageGenerator.requestedTimeToleranceAfter = .zero
        generator = imageGenerator

        do {
            let loadedDuration = try await asset.load(.duration)
            duration = max(CMTimeGetSeconds(loadedDuration), 0.1)
        } catch {
            hint = "读取时长失败：\(error.localizedDescription)"
        }

        time = min(max(job.subjectTime, 0), max(duration - 0.05, 0))
        trimStart = max(0, min(job.trimStart, duration))
        trimEnd = max(0, min(job.trimEnd, duration))
        if let existing = job.subjectRect {
            rect = existing
            hint = "已保存过标记，可以微调时间或重新框"
        }
        await loadFrame(at: time)
    }

    private func step(_ delta: Double) {
        let target = min(max(time + delta, 0), max(duration - 0.05, 0))
        time = target
        rect = .zero
        hint = "已换到这一帧，请重新框住主体"
        Task { await loadFrame(at: target) }
    }

    private func loadFrame(at target: Double) async {
        loadToken += 1
        let token = loadToken
        guard let generator = generator else {
            isLoading = false
            return
        }
        isLoading = true
        do {
            let cmTime = CMTime(seconds: max(0, min(target, duration)), preferredTimescale: 600)
            let generated = try await generator.image(at: cmTime)
            guard token == loadToken else { return }
            frame = UIImage(cgImage: generated.image)
            if rect.width <= 0.02 {
                hint = "在这一帧上拖动，框住要一直跟住的主体"
            }
        } catch {
            guard token == loadToken else { return }
            hint = "这一帧取不到画面：\(error.localizedDescription)"
        }
        if token == loadToken {
            isLoading = false
        }
    }

    private func autoDetect() {
        guard let cgImage = frame?.cgImage else {
            hint = "还没有可用画面"
            return
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        let humanRequest = VNDetectHumanRectanglesRequest()
        let faceRequest = VNDetectFaceRectanglesRequest()
        do {
            try handler.perform([humanRequest, faceRequest])
        } catch {
            hint = "自动识别失败：\(error.localizedDescription)"
            return
        }

        var candidates: [VNDetectedObjectObservation] = []
        if let humans = humanRequest.results {
            candidates.append(contentsOf: humans)
        }
        if let faces = faceRequest.results {
            candidates.append(contentsOf: faces)
        }

        var best: VNDetectedObjectObservation?
        var bestArea: CGFloat = 0
        for candidate in candidates {
            let box = candidate.boundingBox
            let area = box.width * box.height
            if area > bestArea {
                bestArea = area
                best = candidate
            }
        }

        guard let box = best?.boundingBox else {
            hint = "没识别到人物或人脸，请手动拖一个框"
            return
        }
        rect = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        hint = "已识别到主体，可微调后保存"
    }
}
