import SwiftUI

struct JobRowView: View {
    @ObservedObject var job: VideoJob
    var onMark: () -> Void
    var onCompare: () -> Void
    var onSave: () -> Void
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(job.resolutionText) · \(job.durationText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    statusLine
                }
                Spacer(minLength: 0)
            }

            if job.isBusy {
                ProgressView(value: job.progress)
                Text("\(Int(job.progress * 100))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(action: onMark) {
                    Label(job.subjectRect == nil ? "标记主体" : "已标主体",
                          systemImage: job.subjectRect == nil ? "scope" : "scope.fill")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .disabled(job.isBusy)

                if job.outputURL != nil {
                    Button(action: onCompare) {
                        Label("前后对比", systemImage: "rectangle.split.2x1")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }

                if job.outputURL != nil && !job.savedToLibrary {
                    Button(action: onSave) {
                        Label("存相册", systemImage: "square.and.arrow.down")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "trash")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .disabled(job.isBusy)
            }
        }
        .padding(.vertical, 6)
    }

    private var thumbnail: some View {
        Group {
            if let image = job.thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "film")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 76, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var statusLine: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            if job.subjectRect != nil {
                Text("跟随起点 \(Self.timeText(job.subjectTime))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if job.isTrimmed {
                Text("只导出 \(AppModel.shortTime(job.trimStart)) – \(AppModel.shortTime(job.effectiveTrimEnd))（\(String(format: "%.1f", job.trimDuration))s）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if job.savedToLibrary {
                Text("已存入相册")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !job.message.isEmpty {
                Text(job.message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
    }

    private var statusText: String {
        switch job.state {
        case .waiting:
            return job.subjectRect == nil ? "等待处理（纯防抖）" : "等待处理（跟随主体）"
        case .analyzing, .rendering:
            return job.state.label
        case .finished:
            return "已生成"
        case .failed:
            return "处理失败"
        }
    }

    private static func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let total = Int(seconds)
        let tenths = Int((seconds - Double(total)) * 10)
        return String(format: "%d:%02d.%d", total / 60, total % 60, tenths)
    }

    private var statusColor: Color {
        switch job.state {
        case .waiting: return .secondary
        case .analyzing, .rendering: return .orange
        case .finished: return .green
        case .failed: return .red
        }
    }
}
