import Foundation
import UIKit
import AVFoundation
import CoreVideo

/// The neon card as a short video (Android 1.0.18 `share/CardVideo.kt`): one loop of the card, its frames painted by
/// `ChitgramNeonCardPainter`, H.264 MP4. Two tries: 1080 x 1920, then 720 x 1280; when neither works the caller sends
/// the still picture, so the person is never left with nothing. One video at a time.
final class ChitgramNeonCardVideo {
    static let fps: Int32 = 30

    private static let queue = DispatchQueue(label: "chitgramNeonCardVideo", qos: .userInitiated)

    private let lock = NSLock()
    private var cancelled = false

    init() {
    }

    func cancel() {
        self.lock.lock()
        self.cancelled = true
        self.lock.unlock()
    }

    private var isCancelled: Bool {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self.cancelled
    }

    /// Makes the video of `data` at `url` (replaced); `completion` comes on the main queue, true when it was made.
    func render(_ data: ChitgramNeonCard.Data, url: URL, completion: @escaping (Bool) -> Void) {
        ChitgramNeonCardVideo.queue.async {
            var done = false
            for size in [CGSize(width: 1080.0, height: 1920.0), CGSize(width: 720.0, height: 1280.0)] {
                if self.isCancelled {
                    break
                }
                if self.write(data, url: url, size: size) {
                    done = true
                    break
                }
            }
            DispatchQueue.main.async {
                completion(done && !self.isCancelled)
            }
        }
    }

    private func write(_ data: ChitgramNeonCard.Data, url: URL, size: CGSize) -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
            return false
        }
        let width = Int(size.width)
        let height = Int(size.height)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width >= 1080 ? 12_000_000 : 8_000_000,
                AVVideoMaxKeyFrameIntervalKey: Int(ChitgramNeonCardVideo.fps),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ] as [String: Any]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        if !writer.canAdd(input) {
            return false
        }
        writer.add(input)
        if !writer.startWriting() {
            return false
        }
        writer.startSession(atSourceTime: .zero)

        let painter = ChitgramNeonCardPainter()
        let frames = Int(ChitgramNeonCard.loop * Double(ChitgramNeonCardVideo.fps))
        var failed = false
        for frame in 0 ..< frames {
            if self.isCancelled {
                failed = true
                break
            }
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing || self.isCancelled {
                    break
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            if writer.status != .writing || self.isCancelled {
                failed = true
                break
            }
            guard let pool = adaptor.pixelBufferPool else {
                failed = true
                break
            }
            var pixelBuffer: CVPixelBuffer?
            if CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) != kCVReturnSuccess {
                failed = true
                break
            }
            guard let buffer = pixelBuffer else {
                failed = true
                break
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            var painted = false
            if let base = CVPixelBufferGetBaseAddress(buffer), let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                // the painter's origin is the top left
                context.translateBy(x: 0.0, y: size.height)
                context.scaleBy(x: 1.0, y: -1.0)
                autoreleasepool {
                    painter.draw(context, size: size, data: data, place: CGFloat(frame) / CGFloat(frames))
                }
                painted = true
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if !painted || !adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: ChitgramNeonCardVideo.fps)) {
                failed = true
                break
            }
        }
        if failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return false
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: ChitgramNeonCardVideo.fps))
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting {
            semaphore.signal()
        }
        semaphore.wait()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        return true
    }
}
