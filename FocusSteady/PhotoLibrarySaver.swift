import Foundation
import Photos

enum PhotoLibrarySaver {
    enum SaveError: LocalizedError {
        case notAuthorized
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notAuthorized:
                return "没有相册写入权限：去 设置 → 隐私与安全性 → 照片 → 焦点稳定，把「添加照片」打开"
            case .failed(let detail):
                return "保存到相册失败：\(detail)"
            }
        }
    }

    static func save(videoAt url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        let finish: (Result<Void, Error>) -> Void = { result in
            DispatchQueue.main.async { completion(result) }
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            finish(.failure(SaveError.failed("处理结果文件已经不在了，请重新处理一次")))
            return
        }

        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            write(url: url, completion: finish)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                if status == .authorized || status == .limited {
                    write(url: url, completion: finish)
                } else {
                    finish(.failure(SaveError.notAuthorized))
                }
            }
        default:
            finish(.failure(SaveError.notAuthorized))
        }
    }

    private static func write(url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        // 首选：资源方式写入
        PHPhotoLibrary.shared().performChanges({
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            options.originalFilename = "FocusSteady.mp4"
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: options)
        }) { success, error in
            if success {
                completion(.success(()))
                return
            }
            let firstError = error
            // 兜底：换成 creationRequest 方式再写一次
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { secondSuccess, secondError in
                if secondSuccess {
                    completion(.success(()))
                } else {
                    let detail = (secondError ?? firstError)?.localizedDescription ?? "未知错误"
                    completion(.failure(SaveError.failed(detail)))
                }
            }
        }
    }
}
