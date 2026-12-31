import AVFoundation
import Combine
import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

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
    @Published var lastError: String?

    private let engine = FocusEngine()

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
        var thumbnail: UIImage?

        do {
            let duration = try await asset.load(.duration)
            durationText = Self.format(seconds: CMTimeGetSeconds(duration))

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
        job.message = ""
        job.savedToLibrary = false

        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            engine.process(sourceURL: job.sourceURL,
                           subjectRect: job.subjectRect,
                           subjectTime: job.subjectTime,
                           lockSubject: job.lockSubject,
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
            if autoSaveToLibrary {
                PhotoLibrarySaver.save(videoAt: url) { outcome in
                    if case .success = outcome {
                        job.savedToLibrary = true
                    } else if case .failure(let error) = outcome {
                        job.message = error.localizedDescription
                    }
                }
            }
        case .failure(let error):
            job.state = .failed
            job.message = error.localizedDescription
        }
    }

    private static func format(seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", minutes, secs)
    }
}
