// Draws Groove's app icon (three beamed eighth notes, a triplet, white on orange) and writes the
// tvOS asset catalog: layered app icons and Top Shelf images. The notes are drawn here from plain
// shapes (SF Symbols may not be used in app icons). Run: swift scripts/icon.swift
import AppKit
import CoreImage

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Sources/Groove/Assets.xcassets")
let top = CGColor(srgbRed: 1.0, green: 0.60, blue: 0.24, alpha: 1)
let bottom = CGColor(srgbRed: 0.91, green: 0.33, blue: 0.11, alpha: 1)

/// The three notes, centered on (cx, cy), `height` tall.
func notes(cx: Double, cy: Double, height: Double) -> CGPath {
    // Design units: oval heads leaning up to the right; each stem's right edge drops straight into
    // its head's right side and stops at the head's middle. Thick stems, a heavy beam.
    let d = 215.0, k = 0.215, rx = 80.0, ry = 64.0, tilt = -22 * Double.pi / 180
    let head = CGPath(ellipseIn: CGRect(x: -rx, y: -ry, width: 2 * rx, height: 2 * ry), transform: nil)
    let reach = (rx * rx * cos(tilt) * cos(tilt) + ry * ry * sin(tilt) * sin(tilt)).squareRoot()  // head's right edge
    let stemR = reach - 5, stemL = stemR - 44, stemTop = 340.0, beam = 132.0, r = 26.0
    let beamTop = { (x: Double) in -stemTop - k * (x - stemL) }
    let path = CGMutablePath()
    for i in 0..<3 {
        let hx = Double(i) * d, hy = -Double(i) * d * k
        path.addPath(head, transform: CGAffineTransform(translationX: hx, y: hy).rotated(by: tilt))
        let x = hx + stemL
        path.addRect(CGRect(x: x, y: beamTop(x) + beam / 2, width: stemR - stemL, height: hy + 14 - beamTop(x) - beam / 2))  // into the head, just past its middle
    }
    // One beam, first stem's left edge to last stem's right edge; top corners round, bottom ones run into the stems.
    let x0 = stemL, x1 = 2 * d + stemR
    let tl = CGPoint(x: x0, y: beamTop(x0)), tr = CGPoint(x: x1, y: beamTop(x1))
    let br = CGPoint(x: x1, y: beamTop(x1) + beam), bl = CGPoint(x: x0, y: beamTop(x0) + beam)
    path.move(to: CGPoint(x: (tl.x + tr.x) / 2, y: (tl.y + tr.y) / 2))
    path.addArc(tangent1End: tr, tangent2End: br, radius: r)
    path.addLine(to: br); path.addLine(to: bl)
    path.addArc(tangent1End: tl, tangent2End: tr, radius: r)
    path.closeSubpath()
    // Scale and center by the drawn outline.
    let box = path.boundingBoxOfPath, scale = height / box.height
    var fit = CGAffineTransform(translationX: cx, y: cy).scaledBy(x: scale, y: scale).translatedBy(x: -box.midX, y: -box.midY)
    return path.copy(using: &fit)!
}

func context(_ w: Int, _ h: Int) -> CGContext {
    let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    cg.translateBy(x: 0, y: CGFloat(h)); cg.scaleBy(x: 1, y: -1)  // top-down, like the design numbers
    return cg
}

func back(_ w: Int, _ h: Int) -> CGImage {
    let cg = context(w, h)
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [])
    return cg.makeImage()!
}

/// The notes in white on clear. Blurring the hard shapes and sharpening them again rounds every
/// corner and fills the joins (head to stem, stem to beam) with soft fillets.
func front(_ w: Int, _ h: Int, groupHeight: Double) -> CGImage {
    let cg = context(w, h)
    cg.setFillColor(gray: 0, alpha: 1); cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
    cg.addPath(notes(cx: Double(w) / 2, cy: Double(h) / 2, height: groupHeight))
    cg.setFillColor(gray: 1, alpha: 1); cg.fillPath()
    let soft = CIImage(cgImage: cg.makeImage()!).clampedToExtent()
        .applyingGaussianBlur(sigma: groupHeight * 0.012)
        .applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 6, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 6, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 6, w: 0), "inputBiasVector": CIVector(x: -2.5, y: -2.5, z: -2.5, w: 0)])
        .applyingFilter("CIColorClamp")
        .applyingFilter("CIMaskToAlpha")
        .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    let white = CIImage(color: .white).cropped(to: soft.extent)
    let out = white.applyingFilter("CIBlendWithAlphaMask", parameters: ["inputBackgroundImage": CIImage.empty(), "inputMaskImage": soft])
    return CIContext().createCGImage(out, from: soft.extent)!
}

func flat(_ w: Int, _ h: Int, groupHeight: Double) -> CGImage {
    let cg = context(w, h)
    cg.scaleBy(x: 1, y: -1); cg.translateBy(x: 0, y: -CGFloat(h))  // CGImage draws bottom-up
    cg.draw(back(w, h), in: CGRect(x: 0, y: 0, width: w, height: h))
    cg.draw(front(w, h, groupHeight: groupHeight), in: CGRect(x: 0, y: 0, width: w, height: h))
    return cg.makeImage()!
}

func write(_ image: CGImage, _ path: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}

func json(_ object: Any, _ path: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}

let info = ["author": "xcode", "version": 1] as [String: Any]
let brand = "App Icon & Top Shelf Image.brandassets"
json(["info": info], "Contents.json")
json(["info": info, "assets": [
    ["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
    ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
    ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"],
    ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"],
]], "\(brand)/Contents.json")

// Layered icons: Front (the notes) over Back (the orange). The notes keep to the middle 56%,
// inside the area tvOS's focus tilt never crops.
for (stack, sizes) in [("App Icon", [(400, 240, "1x"), (800, 480, "2x")]), ("App Icon - App Store", [(1280, 768, "1x")])] {
    json(["info": info, "layers": [["filename": "Front.imagestacklayer"], ["filename": "Back.imagestacklayer"]]], "\(brand)/\(stack).imagestack/Contents.json")
    for layer in ["Front", "Back"] {
        let dir = "\(brand)/\(stack).imagestack/\(layer).imagestacklayer"
        json(["info": info], "\(dir)/Contents.json")
        var images: [[String: String]] = []
        for (w, h, scale) in sizes {
            let file = "\(layer.lowercased())-\(w)x\(h).png"
            write(layer == "Front" ? front(w, h, groupHeight: 0.56 * Double(h)) : back(w, h), "\(dir)/Content.imageset/\(file)")
            images.append(["filename": file, "idiom": "tv", "scale": scale])
        }
        json(["info": info, "images": images], "\(dir)/Content.imageset/Contents.json")
    }
}

// Top Shelf: the same notes, smaller, on the orange.
for (set, w, h) in [("Top Shelf Image", 1920, 720), ("Top Shelf Image Wide", 2320, 720)] {
    var images: [[String: String]] = []
    for scale in [1, 2] {
        let file = "\(set.lowercased().replacingOccurrences(of: " ", with: "-"))@\(scale)x.png"
        write(flat(w * scale, h * scale, groupHeight: 0.5 * Double(h * scale)), "\(brand)/\(set).imageset/\(file)")
        images.append(["filename": file, "idiom": "tv", "scale": "\(scale)x"])
    }
    json(["info": info, "images": images], "\(brand)/\(set).imageset/Contents.json")
}

if let preview = ProcessInfo.processInfo.environment["ICON_PREVIEW"] {  // a flat 1600x960 look, for checking
    try! NSBitmapImageRep(cgImage: flat(1600, 960, groupHeight: 0.56 * 960)).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: preview))
}
