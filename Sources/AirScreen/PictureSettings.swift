import CoreImage
struct PictureSettings: Equatable {
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var sharpness = 0.0
    var hue = 0.0
    var flipped = false

    func filters() -> [CIFilter] {
        guard self != PictureSettings() else { return [] }
        return [CIFilter(name: "CIColorControls", parameters: [kCIInputBrightnessKey: brightness,
                    kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation]),
                CIFilter(name: "CIHueAdjust", parameters: [kCIInputAngleKey: hue]),
                CIFilter(name: "CISharpenLuminance", parameters: [kCIInputSharpnessKey: sharpness])].compactMap { $0 }
    }
    func apply(_ input: CIImage) -> CIImage {
        var image = input
        for filter in filters() {
            filter.setValue(image, forKey: kCIInputImageKey)
            image = filter.outputImage ?? image
        }
        if flipped {
            image = image.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: input.extent.midX * 2, ty: 0))
        }
        return image.cropped(to: input.extent)
    }
}

