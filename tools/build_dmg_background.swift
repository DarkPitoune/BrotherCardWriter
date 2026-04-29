#!/usr/bin/env swift
// Renders the DMG installer background as a single PNG sized to the DMG
// window (660 × 400 points), but rendered at 2x device-pixel resolution
// (1320 × 800 px) with PNG DPI metadata declaring 144 DPI. That gives
// Finder enough pixels for retina sharpness while keeping the natural
// point size at 660 × 400 — a multi-rep TIFF (tiffutil -cathidpicheck)
// confused Finder into doubling the window size.
//
// Usage:
//     swift tools/build_dmg_background.swift <output.png>
//
// Layout (window content is 660 × 400 points, drawing in points):
//     · App icon center  → (170, 200)   (AppleScript top-down coords)
//     · Applications     → (490, 200)
//     · Arrow            → image-x 250..410, y centered at 200
//     · Title at top, French caption below the arrow.
//
// AppKit drawing uses bottom-origin y, so AppleScript y = 200 corresponds
// to image y = 400 - 200 = 200 (icons sit on the vertical centerline).

import AppKit
import CoreGraphics
import Foundation

let WIDTH:  CGFloat = 660
let HEIGHT: CGFloat = 400
let SCALE:  CGFloat = 2   // render at @2x for retina-sharp PNG

// Palette
let navyAccent   = NSColor(red: 0.075, green: 0.135, blue: 0.330, alpha: 1.0)  // primary highlight
let navyDeep     = NSColor(red: 0.045, green: 0.085, blue: 0.220, alpha: 1.0)  // shadow
let stitchTint   = NSColor(red: 0.075, green: 0.135, blue: 0.330, alpha: 0.22)
let canvasTop    = NSColor(red: 0.985, green: 0.978, blue: 0.965, alpha: 1.0)
let canvasBottom = NSColor(red: 0.955, green: 0.945, blue: 0.928, alpha: 1.0)
let titleColor   = NSColor(red: 0.18,  green: 0.16,  blue: 0.18,  alpha: 1.0)
let captionColor = NSColor(red: 0.40,  green: 0.36,  blue: 0.38,  alpha: 1.0)

func render() -> NSBitmapImageRep {
    let pxW = Int(WIDTH * SCALE)
    let pxH = Int(HEIGHT * SCALE)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 32
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // Bitmap context coords are in pixels; scale so the rest of this function
    // can think in points.
    ctx.scaleBy(x: SCALE, y: SCALE)

    // Canvas: warm cream vertical gradient
    let canvas = NSGradient(colors: [canvasTop, canvasBottom])!
    canvas.draw(in: NSRect(x: 0, y: 0, width: WIDTH, height: HEIGHT), angle: -90)

    // Embroidered stitch lines, top and bottom — echoes the icon motif.
    func drawStitch(y: CGFloat) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 70, y: y))
        path.line(to: NSPoint(x: WIDTH - 70, y: y))
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        path.setLineDash([6, 5], count: 2, phase: 0)
        stitchTint.setStroke()
        path.stroke()
    }
    drawStitch(y: HEIGHT - 70)
    drawStitch(y: 60)

    // Title — keep product name as-is
    let title = "Brother Card Writer"
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 26, weight: .semibold),
        .foregroundColor: titleColor,
        .kern: 0.4
    ]
    let titleSize = (title as NSString).size(withAttributes: titleAttrs)
    (title as NSString).draw(
        at: NSPoint(x: (WIDTH - titleSize.width) / 2, y: HEIGHT - 56),
        withAttributes: titleAttrs
    )

    // Caption — drag instruction (French)
    let caption = "Glissez l’application dans Applications pour l’installer"
    let captionAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .regular),
        .foregroundColor: captionColor,
        .kern: 0.2
    ]
    let captionSize = (caption as NSString).size(withAttributes: captionAttrs)
    (caption as NSString).draw(
        at: NSPoint(x: (WIDTH - captionSize.width) / 2, y: 28),
        withAttributes: captionAttrs
    )

    // Arrow — chunky filled shape from x=250 to x=410, centered on y=200.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 250, y: 207))
    arrow.line(to: NSPoint(x: 380, y: 207))
    arrow.line(to: NSPoint(x: 380, y: 216))
    arrow.line(to: NSPoint(x: 412, y: 200))
    arrow.line(to: NSPoint(x: 380, y: 184))
    arrow.line(to: NSPoint(x: 380, y: 193))
    arrow.line(to: NSPoint(x: 250, y: 193))
    arrow.close()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6,
                  color: navyDeep.withAlphaComponent(0.30).cgColor)
    navyAccent.setFill()
    arrow.fill()
    ctx.restoreGState()

    // Tiny highlight along the arrow's top edge
    let highlight = NSBezierPath()
    highlight.move(to: NSPoint(x: 254, y: 205))
    highlight.line(to: NSPoint(x: 376, y: 205))
    highlight.lineWidth = 1.0
    highlight.lineCapStyle = .round
    NSColor.white.withAlphaComponent(0.25).setStroke()
    highlight.stroke()

    NSGraphicsContext.restoreGraphicsState()

    // Declare the bitmap's logical size in points so the PNG output carries
    // 144 DPI metadata (pHYs chunk) — this is what tells Finder to display
    // the 1320×800 px image at 660×400 points instead of doubling the window.
    rep.size = NSSize(width: WIDTH, height: HEIGHT)
    return rep
}

// MARK: - Driver

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: swift tools/build_dmg_background.swift <output.png>")
    exit(2)
}

let outURL = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(
    at: outURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let rep = render()
guard let png = rep.representation(using: .png, properties: [:]) else {
    print("PNG encode failed")
    exit(1)
}
try png.write(to: outURL)
print("Wrote \(outURL.path) (\(rep.pixelsWide)×\(rep.pixelsHigh) px)")
