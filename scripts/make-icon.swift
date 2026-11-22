// Draws the OpenBeosound app icon at every size macOS needs and writes an .icns.
// Pure CoreGraphics — no design tool, no third-party converter; the icon is reproducible from source.
//   swiftc -O scripts/make-icon.swift -o .build/tools/make-icon && .build/tools/make-icon Resources
import AppKit

let terra   = CGColor(red: 0.760, green: 0.349, blue: 0.227, alpha: 1)   // #c2593a
let cream   = CGColor(red: 0.961, green: 0.918, blue: 0.847, alpha: 1)   // #f5ead8
let olive   = CGColor(red: 0.420, green: 0.490, blue: 0.227, alpha: 1)   // #6b7d3a
let terraD  = CGColor(red: 0.647, green: 0.286, blue: 0.180, alpha: 1)

/// The mark: a rounded terracotta tile, a cream speaker cone, and sound arcs — same shapes as the web favicon.
func draw(into ctx: CGContext, size S: CGFloat, rounded: Bool) {
    let u = S / 64.0                                     // the artwork is authored on a 64-unit grid
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    if rounded {
        // macOS icon geometry: the art sits in a squircle inset from the canvas edge, and nothing may bleed past it
        let inset = S * 0.0977, r = S * 0.2246
        let tile = CGRect(x: inset, y: inset, width: S - inset * 2, height: S - inset * 2)
        let path = CGPath(roundedRect: tile, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [terra, terraD] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: S), end: CGPoint(x: 0, y: 0), options: [])
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.10))
        ctx.setLineWidth(max(1, u * 0.6)); ctx.strokePath()
        // the clip stays in force for the artwork below, then is popped by the caller
    } else {
        ctx.saveGState()
        ctx.setFillColor(terra)
        ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
    }

    // Speaker cone: a filled disc with a terracotta dust cap, left of centre
    let cx = 23 * u, cy = 32 * u
    ctx.setFillColor(cream)
    ctx.fillEllipse(in: CGRect(x: cx - 11.5 * u, y: cy - 11.5 * u, width: 23 * u, height: 23 * u))
    ctx.setFillColor(terra)
    ctx.fillEllipse(in: CGRect(x: cx - 4.5 * u, y: cy - 4.5 * u, width: 9 * u, height: 9 * u))

    // Sound arcs opening to the right, all centred on the cone: one olive (the panel's accent) then two cream.
    // Radii are chosen so the outermost arc stays inside the tile at every size.
    ctx.setLineCap(.round)
    func arc(radius: CGFloat, width: CGFloat, color: CGColor, spread: CGFloat) {
        ctx.setStrokeColor(color); ctx.setLineWidth(width * u)
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: radius * u,
                   startAngle: -spread, endAngle: spread, clockwise: false)
        ctx.strokePath()
    }
    arc(radius: 17, width: 3.6, color: olive, spread: .pi / 5.2)
    arc(radius: 24, width: 3.6, color: cream, spread: .pi / 4.6)
    arc(radius: 31, width: 3.6, color: cream, spread: .pi / 4.2)
    ctx.restoreGState()
}

func png(size: Int, rounded: Bool) -> Data {
    let S = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(into: ctx, size: S, rounded: rounded)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = NSSize(width: size, height: size)
    return rep.representation(using: .png, properties: [:])!
}

/// Menu-bar template image: a monochrome black-on-transparent mark; macOS recolours it for light/dark.
func templatePNG(size: Int) -> Data {
    let S = CGFloat(size), u = S / 22.0
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setShouldAntialias(true)
    let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
    let cx = 8.5 * u, cy = 11 * u
    ctx.setFillColor(black)
    ctx.fillEllipse(in: CGRect(x: cx - 5.5 * u, y: cy - 5.5 * u, width: 11 * u, height: 11 * u))
    ctx.setBlendMode(.clear)
    ctx.fillEllipse(in: CGRect(x: cx - 2 * u, y: cy - 2 * u, width: 4 * u, height: 4 * u))
    ctx.setBlendMode(.normal)
    ctx.setLineCap(.round); ctx.setStrokeColor(black)
    for (r, w) in [(8.5, 1.7), (11.5, 1.7)] {
        ctx.setLineWidth(CGFloat(w) * u)
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: CGFloat(r) * u,
                   startAngle: -.pi / 4.2, endAngle: .pi / 4.2, clockwise: false)
        ctx.strokePath()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = NSSize(width: size, height: size)
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let fm = FileManager.default
try? fm.createDirectory(at: out, withIntermediateDirectories: true)

// .iconset → .icns via iconutil (ships with the Command Line Tools)
let iconset = out.appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for (px, name) in [(16, "icon_16x16"), (32, "icon_16x16@2x"), (32, "icon_32x32"), (64, "icon_32x32@2x"),
                   (128, "icon_128x128"), (256, "icon_128x128@2x"), (256, "icon_256x256"), (512, "icon_256x256@2x"),
                   (512, "icon_512x512"), (1024, "icon_512x512@2x")] {
    try png(size: px, rounded: true).write(to: iconset.appendingPathComponent("\(name).png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("AppIcon.icns").path]
try p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else { FileHandle.standardError.write("iconutil failed\n".data(using: .utf8)!); exit(1) }
try? fm.removeItem(at: iconset)

// menu bar template (1x/2x) and the mark for the About pane and the README
for (px, name) in [(22, "MenuBarIcon.png"), (44, "MenuBarIcon@2x.png")] {
    try templatePNG(size: px).write(to: out.appendingPathComponent(name))
}
try png(size: 256, rounded: true).write(to: out.appendingPathComponent("Logo256.png"))
print("wrote AppIcon.icns, MenuBarIcon.png, MenuBarIcon@2x.png, Logo256.png into \(out.path)")
