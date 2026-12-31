import PhotosUI
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var markingJob: VideoJob?
    @State private var comparingJob: VideoJob?

    var body: some View {
        NavigationStack {
            Group {
                if model.jobs.isEmpty {
                    ContentUnavailableView {
                        Label("还没有视频", systemImage: "video.badge.plus")
                    } description: {
                        Text("从相册导入视频，在首帧划一下标出要跟随的主体，剩下的跟踪和稳定会自动跑完。")
                    } actions: {
                        PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .videos) {
                            Text("选择视频")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(model.jobs) { job in
                            JobRowView(job: job,
                                       onMark: { markingJob = job },
                                       onCompare: { comparingJob = job },
                                       onRemove: { model.remove(job) })
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("焦点稳定")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .videos) {
                        Image(systemName: "plus")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
            .onChange(of: pickerItems) { _, newValue in
                guard !newValue.isEmpty else { return }
                let items = newValue
                pickerItems = []
                Task { await model.importMovies(items) }
            }
            .sheet(item: $markingJob) { job in
                SubjectMarkView(job: job)
                    .environmentObject(model)
            }
            .sheet(item: $comparingJob) { job in
                CompareView(job: job)
            }
            .alert("出错了", isPresented: Binding(
                get: { model.lastError != nil },
                set: { if !$0 { model.lastError = nil } }
            )) {
                Button("知道了", role: .cancel) { model.lastError = nil }
            } message: {
                Text(model.lastError ?? "")
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            Toggle("处理完自动存入相册", isOn: $model.autoSaveToLibrary)
                .font(.footnote)

            Button {
                model.startProcessing()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                    Text(model.isProcessing ? "处理中…" : "开始跟踪稳定")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isProcessing || model.jobs.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }
}
