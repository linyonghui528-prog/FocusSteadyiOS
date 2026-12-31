import Combine
import Foundation
import UIKit

enum JobState: Equatable {
    case waiting
    case analyzing
    case rendering
    case finished
    case failed

    var label: String {
        switch self {
        case .waiting: return "等待处理"
        case .analyzing: return "分析轨迹"
        case .rendering: return "渲染稳定"
        case .finished: return "已生成"
        case .failed: return "处理失败"
        }
    }
}

final class VideoJob: ObservableObject, Identifiable {
    let id = UUID()
    let sourceURL: URL
    let displayName: String
    let durationText: String
    let resolutionText: String
    let thumbnail: UIImage?

    @Published var state: JobState = .waiting
    @Published var progress: Double = 0
    /// 归一化、左上角原点、y 向下的主体框
    @Published var subjectRect: CGRect?
    /// 画这个框时视频停在哪个时间点（秒），跟踪就从这一帧开始
    @Published var subjectTime: Double = 0
    @Published var lockSubject: Bool = true
    @Published var outputURL: URL?
    @Published var savedToLibrary: Bool = false
    @Published var message: String = ""

    init(sourceURL: URL,
         displayName: String,
         durationText: String,
         resolutionText: String,
         thumbnail: UIImage?) {
        self.sourceURL = sourceURL
        self.displayName = displayName
        self.durationText = durationText
        self.resolutionText = resolutionText
        self.thumbnail = thumbnail
    }

    var isBusy: Bool {
        state == .analyzing || state == .rendering
    }
}
