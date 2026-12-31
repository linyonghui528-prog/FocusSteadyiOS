import AVFoundation
import SwiftUI
import Vision

struct SubjectMarkView: View {
    @ObservedObject var job: VideoJob
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var frame: UIImage?
    @State private var isLoading = true
    @State private var rect: CGRect = .zero
    @State private var dragAnchor: CGPoint?
    @State private var hint: String = "在画面上拖动，框出要一直跟住的主体"

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                preview
                    .frame(maxHeight: .infinity)

                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                HStack(spacing: 12) {
                    Button {
                        autoDetect()
                    } label: {
                        Label("自动识别", systemImage: "person.crop.rectangle")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        rect = .zero
                        hint = "已清空，不框主体则只做画面防抖"
                    } label: {
                        Label("清空", systemImage: "eraser")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button {
                        job.subjectRect = rect.width > 0.02 ? rect : nil
                        dismiss()
                    } label: {
                        Text("保存")
                            .fontWeight(.semibold)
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
                await loadFrame()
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
                    ProgressView("正在读取首帧…")
                        .frame(width: size.width, height: size.height)
                } else {
                    Text("首帧读取失败，可以用自动识别重试")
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
                            hint = "框已选好，点保存即可"
                        }
                    }
            )
            .clipped()
        }
        .aspectRatio(previewAspect, contentMode: .fit)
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

    private func loadFrame() async {
        guard frame == nil else { return }
        isLoading = true
        defer { isLoading = false }
        let asset = AVURLAsset(url: job.sourceURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        do {
            let duration = try await asset.load(.duration)
            let time = CMTime(seconds: min(0.2, max(CMTimeGetSeconds(duration) * 0.05, 0)),
                              preferredTimescale: 600)
            let generated = try await generator.image(at: time)
            frame = UIImage(cgImage: generated.image)
            if let existing = job.subjectRect {
                rect = existing
                hint = "已有主体框，可重新拖动修改"
            }
        } catch {
            hint = "首帧读取失败：\(error.localizedDescription)"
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
