#!/usr/bin/env swift
// Center-crops an already-tightly-cropped squircle source to square, scales
// to 1024×1024, and applies a rounded-rect mask (corner radius 22.5% of canvas)
// so the area outside the squircle becomes transparent.
//
// Usage:  swift tools/mask_squircle.swift <input.png> <output.png>

import AppKit
import CoreGraphics
import Foundation

func loadCG(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    return img
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw NSError(domain: "save", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "save", code: 2)
    }
}

func makeContext(width: Int, height: Int, alpha: Bool = true) -> CGContext {
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = alpha
        ? CGImageAlphaInfo.premultipliedLast.rawValue
        : CGImageAlphaInfo.noneSkipLast.rawValue
    return CGContext(data: nil, width: width, height: height,
                     bitsPerComponent: 8, bytesPerRow: width * 4,
                     space: cs, bitmapInfo: info)!
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: swift tools/mask_squircle.swift <input.png> <output.png>")
    exit(2)
}
guard let src = loadCG(URL(fileURLWithPath: args[1])) else {
    print("failed to load \(args[1])"); exit(1)
}

// 1. Center-crop to square.
let side = min(src.width, src.height)
let xOff = (src.width  - side) / 2
let yOff = (src.height - side) / 2
let squareCrop = CGRect(x: xOff, y: yOff, width: side, height: side)
guard let cropped = src.cropping(to: squareCrop) else {
    print("crop failed"); exit(1)
}
print("cropped to \(side)×\(side) (xOff=\(xOff), yOff=\(yOff))")

// 2. Scale to 1024×1024.
let canvas = 1024
let scaleCtx = makeContext(width: canvas, height: canvas, alpha: false)
scaleCtx.interpolationQuality = .high
scaleCtx.draw(cropped, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))
guard let scaled = scaleCtx.makeImage() else {
    print("scale failed"); exit(1)
}

// 3. Apply rounded-rect mask: corner radius 22.5% of canvas (macOS Big Sur+).
let outCtx = makeContext(width: canvas, height: canvas, alpha: true)
let r = CGFloat(canvas) * 0.225
let path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: canvas, height: canvas),
                  cornerWidth: r, cornerHeight: r, transform: nil)
outCtx.addPath(path)
outCtx.clip()
outCtx.draw(scaled, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))
guard let masked = outCtx.makeImage() else {
    print("mask failed"); exit(1)
}

try savePNG(masked, to: URL(fileURLWithPath: args[2]))
print("wrote \(args[2])")
