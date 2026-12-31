import AVFoundation
import Combine
import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 跟焦强度：直接决定允许放大（裁切）多少。
/// 裁切越少 → 主体更容易偏离正中；裁切越多 → 主体更严格居中。
enum CenteringLevel: String, CaseIterable, Identifiable {
    case loose
    case normal
    case tight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .loose: return "裁切少"
        case .normal: return "标准"
        case .tight: return "更居中"
        }
    }

    var zoomCap: CGFloat {
        switch self {
        case .loose: return 1.35
        case .normal: return 1.9
        case .tight: return 2.8
        }
    }
}

struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("import-\(UUID().uuidString).mov")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

final class AppModel: ObservableObject {
    @Published var jobs: [VideoJob] = []
    @Published var isProcessing = false
    @Published var autoSaveToLibrary = true
    @Published var centeringLevel: CenteringLevel = .normal
    @Published var lastError: String?
    /// AI 学到的习惯说明，直接显示在底栏
    @Published var aiSummary: String = ""
    /// AI 当前建议的档位，用来区分"是我自动填的"还是"用户手动改的"
    @Published var suggestedLevel: CenteringLevel = .normal

    private let engine = FocusEngine()
    private let advisor = AIAdvisor.shared
    /// 用户手动切过跟焦强度，就别再用 AI 建议覆盖他
    private var userTouchedLevel = false

    init() {
        let advice = advisor.advice()
        aiSummary = advice.note
        suggestedLevel = advice.level
    }

    func noteUserChangedLevel() {
        if centeringLevel != suggestedLevel {
            userTouchedLevel = true
        }
    }

    func resetAILearning() {
        advisor.reset()
        userTouchedLevel = false
        let advice = advisor.advice()
        suggestedLevel = advice.level
        aiSummary = advice.note
    }

    func importMovies(_ items: [PhotosPickerItem]) async {
        for item in items {
            do {
                if let movie = try await item.loadTransferable(type: PickedMovie.self) {
                    await addJob(for: movie.url)
                }
            } catch {
                lastError = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    func addJob(for url: URL) async {
        let asset = AVURLAsset(url: url)
        var durationText = "--:--"
        var resolutionText = "--"
        var durationSeconds: Double = 0
        var thumbnail: UIImage?

        do {
            let duration = try await asset.load(.duration)
            durationSeconds = CMTimeGetSeconds(duration)
            durationText = Self.format(seconds: durationSeconds)

            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let naturalSize = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let bounding = CGRect(origin: .zero, size: naturalSize).applying(transform)
                let width = Int(abs(bounding.width).rounded())
                let height = Int(abs(bounding.height).rounded())
                if width > 0, height > 0 {
                    resolutionText = "\(width)×\(height)"
                }
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 320)
            let time = CMTime(seconds: min(0.2, max(CMTimeGetSeconds(duration) * 0.05, 0)),
                              preferredTimescale: 600)
            if let generated = try? await generator.image(at: time) {
                thumbnail = UIImage(cgImage: generated.image)
            }
        } catch {
            lastError = "读取视频信息失败：\(error.localizedDescription)"
        }

        let job = VideoJob(sourceURL: url,
                           displayName: url.deletingPathExtension().lastPathComponent,
                           durationText: durationText,
                           resolutionText: resolutionText,
                           thumbnail: thumbnail)
        job.totalDuration = durationSeconds
        job.trimStart = 0
        job.trimEnd = 0
        // AI 学到的习惯：新导入的视频直接套用上次的处理方式
        let advice = advisor.advice()
        suggestedLevel = advice.level
        if !userTouchedLevel {
            centeringLevel = advice.level
        }
        job.lockSubject = advice.lockSubject
        jobs.append(job)
    }

    func remove(_ job: VideoJob) {
        guard !job.isBusy else { return }
        jobs.removeAll { $0 === job }
    }

    func startProcessing() {
        guard !isProcessing else { return }
        let pending = jobs.filter { job in
            switch job.state {
            case .waiting, .finished, .failed:
                return true
            case .analyzing, .rendering:
                return false
            }
        }
        guard !pending.isEmpty else { return }

        isProcessing = true
        Task {
            for job in pending {
                await run(job)
            }
            isProcessing = false
        }
    }

    private func run(_ job: VideoJob) async {
        job.state = .analyzing
        job.progress = 0
        job.message = job.isTrimmed ? "只处理 \(Self.shortTime(job.trimStart)) – \(Self.shortTime(job.effectiveTrimEnd)) 这一段" : ""
        job.savedToLibrary = false

        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            engine.process(sourceURL: job.sourceURL,
                           subjectRect: job.subjectRect,
                           subjectTime: job.subjectTime,
                           lockSubject: job.lockSubject,
                           zoomCap: centeringLevel.zoomCap,
                           trimStart: job.trimStart,
                           trimEnd: job.effectiveTrimEnd,
                           progress: { stage, value in
                               DispatchQueue.main.async {
                                   job.state = (stage == .analyzing) ? .analyzing : .rendering
                                   job.progress = value
                               }
                           },
                           completion: { outcome in
                               continuation.resume(returning: outcome)
                           })
        }

        switch result {
        case .success(let url):
            job.outputURL = url
            job.progress = 1
            job.state = .finished
            job.message = ""
            // 把这次的选择喂给 AI，下次导入就会自动贴近这套习惯
            advisor.record(level: centeringLevel,
                           autoSave: autoSaveToLibrary,
                           lockSubject: job.lockSubject,
                           trimUsed: job.isTrimmed)
            aiSummary = advisor.advice().note
            if autoSaveToLibrary {
                saveToLibrary(job)
            }
        case .failure(let error):
            job.state = .failed
            job.message = error.localizedDescription
        }
    }

    /// 存相册。失败时把原因同时写到任务行和顶部弹窗，不让它静默失败。
    func saveToLibrary(_ job: VideoJob) {
        guard let url = job.outputURL else { return }
        job.savedToLibrary = false
        PhotoLibrarySaver.save(videoAt: url) { outcome in
            switch outcome {
            case .success:
                job.savedToLibrary = true
                job.message = ""
            case .failure(let error):
                job.message = error.localizedDescription
                self.lastError = error.localizedDescription
            }
        }
    }

    private static func format(seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", minutes, secs)
    }

    static func shortTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let tenths = Int(((seconds - Double(total)) * 10).rounded())
        return String(format: "%d:%02d.%d", total / 60, total % 60, tenths)
    }
}
