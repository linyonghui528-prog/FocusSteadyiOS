import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// 前后对比：左原片、右成品，同步播放
struct CompareView: View {
    @ObservedObject var job: VideoJob
    @Environment(\.dismiss) private var dismiss

    @State private var originalPlayer = AVPlayer()
    @State private var processedPlayer = AVPlayer()
    @State private var isPlaying = false
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 1) {
                    pane(title: "原片", player: originalPlayer)
                    pane(title: "成品", player: processedPlayer)
                }
                .background(Color.black)

                controls
            }
            .background(Color(.systemBackground))
            .navigationTitle("前后对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        teardown()
                        dismiss()
                    }
                }
            }
            .onAppear(perform: setup)
            .onDisappear(perform: teardown)
        }
    }

    private func pane(title: String, player: AVPlayer) -> some View {
        ZStack(alignment: .topLeading) {
            PlayerLayerView(player: player)
                .background(Color.black)
            Text(title)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.5))
                .foregroundStyle(.white)
                .clipShape(Capsule())
                .padding(8)
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 24) {
                Button {
                    togglePlayback()
                } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }

                Button {
                    seekToStart()
                } label: {
                    Image(systemName: "gobackward")
                        .font(.system(size: 22))
                }
            }
            .padding(.top, 16)

            Text("左边是原始素材，右边是跟踪稳定后的结果")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
    }

    private func setup() {
        originalPlayer.replaceCurrentItem(with: AVPlayerItem(url: job.sourceURL))
        originalPlayer.isMuted = false
        processedPlayer.isMuted = true

        if let outputURL = job.outputURL {
            processedPlayer.replaceCurrentItem(with: AVPlayerItem(url: outputURL))
        }

        timeObserver = originalPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10),
            queue: .main
        ) { time in
            let processedTime = processedPlayer.currentTime()
            let gap = abs(CMTimeGetSeconds(processedTime) - CMTimeGetSeconds(time))
            if gap > 0.15 {
                processedPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: originalPlayer.currentItem,
            queue: .main
        ) { _ in
            isPlaying = false
            originalPlayer.seek(to: .zero)
            processedPlayer.seek(to: .zero)
        }
    }

    private func togglePlayback() {
        if isPlaying {
            originalPlayer.pause()
            processedPlayer.pause()
            isPlaying = false
        } else {
            let time = originalPlayer.currentTime()
            processedPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            originalPlayer.play()
            processedPlayer.play()
            isPlaying = true
        }
    }

    private func seekToStart() {
        let zero = CMTime.zero
        originalPlayer.seek(to: zero)
        processedPlayer.seek(to: zero)
    }

    private func teardown() {
        originalPlayer.pause()
        processedPlayer.pause()
        if let timeObserver = timeObserver {
            originalPlayer.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver = endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}

private final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            playerLayer.player = newValue
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = UIColor.black.cgColor
        }
    }
}

private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        uiView.player = player
    }
}
