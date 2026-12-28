import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import Vision

struct PhotoPrint: Sendable { let file: FileRecord, vector: [Float], width: Int, height: Int, taken: Date? }

enum SimilarPhotos {
    static let types: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "webp", "avif", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]
    static let nearlySame: Float = 0.12
    static let sameMoment: Float = 0.30

    static func isPhoto(_ u: URL) -> Bool { types.contains(u.pathExtension.lowercased()) }

    /// Reads a small version of the image and asks Vision for its feature print. Nil when the image cannot be read.
    static func read(_ f: FileRecord) -> PhotoPrint? {
        autoreleasepool {
            guard let now = FS.info(f.url.path), FS.isFile(now), !FS.isDataless(now),
                  let source = CGImageSourceCreateWithURL(f.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(source) > 0,
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int, min(w, h) >= 200 else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 448, kCGImageSourceShouldCacheImmediately: true]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let request = VNGenerateImageFeaturePrintRequest()
            request.revision = VNGenerateImageFeaturePrintRequestRevision2
            request.imageCropAndScaleOption = .scaleFill
            guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil, let print = request.results?.first, print.elementType == .float else { return nil }
            let vector = print.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard vector.count == print.elementCount else { return nil }
            let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any], stamp = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            // Orientations 5 to 8 are rotated a quarter turn.
            let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            return PhotoPrint(file: f, vector: vector, width: turned ? h : w, height: turned ? w : h, taken: stamp.flatMap(date))
        }
    }
    static func date(_ s: String) -> Date? {
        let n = s.split(whereSeparator: { ": ".contains($0) }).compactMap { Int($0) }
        guard n.count == 6 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: n[5]))
    }
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        return vDSP.distanceSquared(a, b).squareRoot()
    }
    static func isSimilar(_ a: PhotoPrint, _ b: PhotoPrint) -> Bool {
        let ra = Double(a.width) / Double(a.height), rb = Double(b.width) / Double(b.height)
        guard abs(ra - rb) / max(ra, rb) < 0.03 else { return false }
        // A raw file and its developed picture belong together.
        if a.file.url.deletingPathExtension() == b.file.url.deletingPathExtension() { return false }
        let near = a.taken.flatMap { x in b.taken.map { abs(x.timeIntervalSince($0)) < 600 } } ?? false
        return distance(a.vector, b.vector) < (near ? sameMoment : nearlySame)
    }
    /// Every photo in a set is similar to the first one, the sharpest by pixel count. This avoids long chains of slowly changing pictures.
    static func group(_ prints: [PhotoPrint]) throws -> [[PhotoPrint]] {
        let sorted = prints.sorted { ($0.width * $0.height, $0.file.size, $1.file.url.path) > ($1.width * $1.height, $1.file.size, $0.file.url.path) }
        var used = [Bool](repeating: false, count: sorted.count), sets: [[PhotoPrint]] = []
        for i in sorted.indices where !used[i] {
            try Task.checkCancellation()
            var set = [sorted[i]]
            for j in sorted.indices[(i + 1)...] where !used[j] && isSimilar(sorted[i], sorted[j]) { set.append(sorted[j]); used[j] = true }
            if set.count > 1 { used[i] = true; sets.append(set) }
        }
        return sets
    }
}
