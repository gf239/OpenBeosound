// Composes the pictures the README shows from what `scripts/ui-check.sh --pictures` saved.
// Pure CoreGraphics and AppKit text, like make-icon.swift: no design tool, reproducible from source.
//   mkdir -p .build/tools && swiftc -O scripts/readme-pictures.swift -o .build/tools/readme-pictures
//   .build/tools/readme-pictures <pictures folder of a check> <docs/images> <repository root>
//
//   hero-light.png, hero-dark.png                       the full panel with the menu bar popover in front, on a transparent ground
//   popover-*.png, panel-pair-*.png, panel-scan-*.png   the check's own pictures, copied
//   social-preview.png                                  1280×640, to upload under the repository's Settings › General › Social preview
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    FileHandle.standardError.write(Data("usage: readme-pictures <pictures folder> <docs/images> <repository root>\n".utf8))
    exit(2)
}
let source = URL(fileURLWithPath: arguments[1], isDirectory: true)
let target = URL(fileURLWithPath: arguments[2], isDirectory: true)
let root = URL(fileURLWithPath: arguments[3], isDirectory: true)
try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

// A failure is reported on stderr and counted: the tool still does what it can, then exits with status 1.
var failures = 0
func fail(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    failures += 1
}

func colour(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func load(_ url: URL) -> CGImage? {
    guard let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(file, 0, nil)
}

func save(_ image: CGImage, _ name: String) {
    let url = target.appendingPathComponent(name)
    guard let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { fail("could not write \(name)"); return }
    CGImageDestinationAddImage(file, image, nil)
    if CGImageDestinationFinalize(file) { print("wrote \(name) \(image.width)×\(image.height)") } else { fail("could not write \(name)") }
}

/// A picture `size` points large at `scale` pixels per point. `draw` works in points, y down from the top.
func picture(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
    guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.translateBy(x: 0, y: size.height * scale)
    context.scaleBy(x: scale, y: -scale)
    draw(context)
    return context.makeImage()
}

/// `image` upright in `frame`, in a context whose y runs down.
func upright(_ context: CGContext, _ image: CGImage, _ frame: CGRect) {
    context.saveGState()
    context.translateBy(x: frame.minX, y: frame.maxY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(origin: .zero, size: frame.size))
    context.restoreGState()
}

/// A window lifted off the page: its shadow, the picture cut to rounded corners, a hairline. With `cut` false the
/// picture is drawn as it is and casts the shadow itself, its own transparent corners give the shape, there is no
/// hairline, and `radius` and `line` have no effect.
func window(_ context: CGContext, _ image: CGImage, _ frame: CGRect, radius: CGFloat, shadow: CGColor, line: CGColor, cut: Bool = true) {
    let shape = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
    let pixels = abs(context.ctm.d)   // a shadow is measured in pixels, whatever the scale; negative is down
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8 * pixels), blur: 22 * pixels, color: shadow)
    if cut {
        context.addPath(shape)
        context.setFillColor(line)
        context.fillPath()
    } else {
        upright(context, image, frame)
    }
    context.restoreGState()
    guard cut else { return }
    context.saveGState()
    context.addPath(shape)
    context.clip()
    upright(context, image, frame)
    context.restoreGState()
    context.addPath(CGPath(roundedRect: frame.insetBy(dx: 0.25, dy: 0.25), cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.setStrokeColor(line)
    context.setLineWidth(0.5)
    context.strokePath()
}

// — the check's own pictures ——————————————————————————————————————————————

let shown = ["popover", "panel-pair", "panel-scan"]
let files: [URL] = {
    do {
        return try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
    } catch {
        fail("could not read \(source.path): \(error.localizedDescription)")
        return []
    }
}()
for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "png" {
    let name = file.lastPathComponent
    // The whole page and its top are not README pictures: the top is raw material for the hero.
    guard shown.contains(where: { name.hasPrefix($0 + "-") }) else { continue }
    let copy = target.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: copy)
    do { try FileManager.default.copyItem(at: file, to: copy); print("copied \(name)") } catch { fail("could not copy \(name): \(error.localizedDescription)") }
}

// — the hero ———————————————————————————————————————————————————————

/// 830 points wide, the width of a README on github.com, at two pixels per point.
func hero(_ suffix: String, shadow: CGColor, line: CGColor) {
    guard let panel = load(source.appendingPathComponent("panel-top-\(suffix).png")),
          let popover = load(source.appendingPathComponent("popover-\(suffix).png")) else { fail("no pictures for hero-\(suffix)"); return }
    let width: CGFloat = 830, margin: CGFloat = 30
    let panelFrame = CGRect(x: margin, y: margin, width: 676, height: (676 * CGFloat(panel.height) / CGFloat(panel.width)).rounded())
    let popoverWidth: CGFloat = 258
    let popoverFrame = CGRect(x: width - margin - popoverWidth, y: margin + 26, width: popoverWidth,
                              height: (popoverWidth * CGFloat(popover.height) / CGFloat(popover.width)).rounded())
    let size = CGSize(width: width, height: max(panelFrame.maxY, popoverFrame.maxY) + margin + 10)
    guard let image = picture(size, scale: 2, { context in
        window(context, panel, panelFrame, radius: 11, shadow: shadow, line: line)
        window(context, popover, popoverFrame, radius: 11, shadow: shadow, line: line, cut: false)
    }) else { fail("could not draw hero-\(suffix).png"); return }
    save(image, "hero-\(suffix).png")
}
hero("light", shadow: colour(0x2b2320, 0.30), line: colour(0xe3d5bd))
hero("dark", shadow: colour(0x000000, 0.55), line: colour(0x4a3e35))

// — the social preview —————————————————————————————————————————————————

for font in ["Caprasimo-Regular.ttf", "Figtree-Variable.ttf"] {
    CTFontManagerRegisterFontsForURL(root.appendingPathComponent("web/fonts/\(font)") as CFURL, .process, nil)
}

func text(_ string: String, _ font: NSFont, _ colour: CGColor, at point: CGPoint) {
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor(cgColor: colour) ?? .black]).draw(at: point)
}

func figtree(_ size: CGFloat, weight: CGFloat) -> NSFont {
    let wght = 0x77676874   // the variable font's weight axis
    let descriptor = NSFontDescriptor(fontAttributes: [.family: "Figtree", .variation: [wght: weight]])
    return NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size)
}

if let light = load(source.appendingPathComponent("popover-light.png")), let dark = load(source.appendingPathComponent("popover-dark.png")),
   let logo = load(root.appendingPathComponent("Resources/Logo256.png")),
   let image = picture(CGSize(width: 1280, height: 640), scale: 1, { context in
       context.setFillColor(colour(0xf5ead8))
       context.fill(CGRect(x: 0, y: 0, width: 1280, height: 640))
       let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [colour(0xfff8ec), colour(0xf5ead8, 0)] as CFArray, locations: [0, 1])!
       context.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 250), startRadius: 0, endCenter: CGPoint(x: 330, y: 250), endRadius: 620, options: [])

       // Each popover at its own height: in dark its segmented pickers are macOS's own, 2 pt taller (View.segmentedTint).
       let tall = { (image: CGImage, width: CGFloat) in width * CGFloat(image.height) / CGFloat(image.width) }
       window(context, dark, CGRect(x: 752, y: 150, width: 300, height: tall(dark, 300)), radius: 13, shadow: colour(0x2b2320, 0.28), line: colour(0x4a3e35), cut: false)
       window(context, light, CGRect(x: 908, y: 64, width: 318, height: tall(light, 318)), radius: 13, shadow: colour(0x2b2320, 0.34), line: colour(0xe3d5bd), cut: false)

       upright(context, logo, CGRect(x: 74, y: 150, width: 104, height: 104))
       NSGraphicsContext.saveGraphicsState()
       NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
       text("OpenBeosound", NSFont(name: "Caprasimo-Regular", size: 78) ?? .boldSystemFont(ofSize: 78), colour(0xbd5637), at: CGPoint(x: 80, y: 272))
       text("Bang & Olufsen Beolab 8 speakers,", figtree(31, weight: 600), colour(0x2b2320), at: CGPoint(x: 84, y: 382))
       text("from the Mac menu bar.", figtree(31, weight: 600), colour(0x2b2320), at: CGPoint(x: 84, y: 424))
       text("No account  ·  no cloud  ·  no tracking", figtree(22, weight: 500), colour(0x716156), at: CGPoint(x: 84, y: 486))
       text("Independent project  ·  not affiliated with Bang & Olufsen", figtree(18, weight: 500), colour(0x716156), at: CGPoint(x: 84, y: 532))
       NSGraphicsContext.restoreGraphicsState()
   }) {
    save(image, "social-preview.png")
} else {
    fail("no pictures for social-preview.png")
}

if failures > 0 { exit(1) }
