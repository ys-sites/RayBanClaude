import CoreImage
import Foundation
import UIKit
import Vision

// MARK: - On-device face detection & privacy blurring (Upgrade 7, Part C)

enum PrivacyImageProcessor {
    private static let blurKey = "RayBanClaudeBlurFaces"
    private static let ciContext = CIContext()

    /// Settings toggle "Blur faces in saved photos" – ON by default.
    static var blurFacesEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: blurKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: blurKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: blurKey) }
    }

    /// Detects faces on-device and blurs them before saving thumbnails to Finds, Shortlist, Closet, or Liked items.
    /// Returns the image unchanged when blurring is off or no face is found. Callers that must never
    /// persist an unblurred image on failure should use `sanitizeForStorageOrNil` instead.
    static func sanitizeForStorage(_ image: UIImage, requireBlur: Bool = false) -> UIImage {
        guard requireBlur || blurFacesEnabled else { return image }
        guard let cg = ImageTools.cgImage(of: image) else { return image }
        guard let faces = detectFaceRects(in: cg) else { return image }
        guard !faces.isEmpty else { return image }
        return blur(cgImage: cg, normalizedFaceRects: faces) ?? image
    }

    /// Strict variant: returns nil when face detection or blurring fails, so callers never persist
    /// an unsafe unblurred image as a fallback. Returns the image when no face is found.
    static func sanitizeForStorageOrNil(_ image: UIImage) -> UIImage? {
        guard let cg = ImageTools.cgImage(of: image) else { return nil }
        guard let faces = detectFaceRects(in: cg) else { return nil }
        guard !faces.isEmpty else { return image }
        return blur(cgImage: cg, normalizedFaceRects: faces)
    }

    /// Never sends frames with a clearly visible face to external image APIs (eBay image search, Google Vision).
    /// Attempts to crop cleanly below the face to the garment region; returns nil if no clean garment crop exists.
    /// Also returns nil when face detection itself fails, instead of sending an unchecked image out.
    static func sanitizeForExternalAPI(_ image: UIImage) -> UIImage? {
        guard let cg = ImageTools.cgImage(of: image) else { return nil }
        guard let faces = detectFaceRects(in: cg) else { return nil }
        guard !faces.isEmpty else { return image }

        // Check if any clearly visible face is present (>= 2.5% of image area)
        let clearFaces = faces.filter { $0.width * $0.height >= 0.025 }
        guard !clearFaces.isEmpty else {
            return blur(cgImage: cg, normalizedFaceRects: faces)
        }

        // Vision coordinates have origin at bottom-left: find the lowest face bottom edge (smallest minY)
        // If at least 42% of the frame lies below the face (torso/garment), crop strictly below the face.
        let lowestFaceY = clearFaces.map(\.minY).min() ?? 0
        let safeBottomFraction = lowestFaceY - 0.04
        guard safeBottomFraction >= 0.42 else {
            // Face dominates the frame – skip external image search entirely
            return nil
        }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        // CoreGraphics cropping rect has origin at top-left
        let cropTop = (1.0 - safeBottomFraction) * h
        let cropHeight = h - cropTop
        let rect = CGRect(x: 0, y: cropTop, width: w, height: cropHeight).integral
        guard rect.height > 64, let cropped = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped)
    }

    /// Returns nil when Vision face detection fails, so callers can fail safely instead of assuming no faces.
    private static func detectFaceRects(in cgImage: CGImage) -> [CGRect]? {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        return (request.results ?? []).map(\.boundingBox)
    }

    private static func blur(cgImage: CGImage, normalizedFaceRects: [CGRect]) -> UIImage? {
        let base = CIImage(cgImage: cgImage)
        let extent = base.extent
        let radius = max(12.0, min(extent.width, extent.height) * 0.045)
        let blurredFull = base
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)

        var output = base
        for box in normalizedFaceRects {
            // Expand by 25% around face to cover forehead/chin cleanly
            let raw = CGRect(
                x: box.origin.x * extent.width,
                y: box.origin.y * extent.height,
                width: box.size.width * extent.width,
                height: box.size.height * extent.height
            )
            let expanded = raw.insetBy(dx: -raw.width * 0.25, dy: -raw.height * 0.25).intersection(extent)
            guard !expanded.isEmpty else { continue }
            let facePatch = blurredFull.cropped(to: expanded)
            output = facePatch.composited(over: output)
        }
        guard let rendered = ciContext.createCGImage(output, from: extent) else { return nil }
        return UIImage(cgImage: rendered)
    }
}
