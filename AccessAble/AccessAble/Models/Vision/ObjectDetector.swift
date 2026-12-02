import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

// What every object model has in common (1.1 / task T13). The bundled models are DETR-style
// (`DETRObjectDetector`); the YOLO class that used to live here, for models exported with
// non-maximum suppression built in, was removed once nothing created it.

/// Classes a walker can collide with or trip over. People are left out: they move, so they
/// are handled by tracking and their own in-path rule rather than as fixed hazards.
///
/// The COCO ones, plus the street furniture a fine-tuned outdoor model names
/// (`OutdoorClasses.all`, which COCO has no word for).
let hazardLabels: Set<String> = Set([
    "bench", "bicycle", "bus", "car", "chair", "couch", "dining table", "fire hydrant",
    "motorcycle", "parking meter", "potted plant", "suitcase", "truck",
    // Also on the floor in the way, and the only warning a phone without LiDAR can give.
    "bed", "toilet", "refrigerator", "oven", "backpack", "handbag", "umbrella", "skateboard",
    "dog", "cat", "horse",
]).union(OutdoorClasses.hazards)

/// What `ScenePerception` needs from an object-detection model, so another model drops in
/// behind it.
protocol ObjectDetecting: Sendable {
    func detect(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws -> [Detection]
}
