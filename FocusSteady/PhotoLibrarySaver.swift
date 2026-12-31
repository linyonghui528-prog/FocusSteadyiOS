import Foundation
import Photos

enum PhotoLibrarySaver {
    enum SaveError: LocalizedError {
        case notAuthorized
        case failed

        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                return "没有相册写入权限，请到系统设置里打开"
            case .failed:
                return "保存到相册失败"
            }
        }
    }

    static func save(videoAt url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(.failure(SaveError.notAuthorized)) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .video, fileURL: url, options: nil)
            }, completionHandler: { success, error in
                DispatchQueue.main.async {
                    if success {
                        completion(.success(()))
                    } else {
                        completion(.failure(error ?? SaveError.failed))
                    }
                }
            })
        }
    }
}
