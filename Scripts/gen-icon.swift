#!/usr/bin/env swift
// Renders Jump's app icon:
//  - Legacy .iconset → iconutil -c icns fallback
//  - Icon Composer .icon bundle (icon.json + SVG/PNG layers) for actool → Assets.car
//
// Design: a "J" whose stem rises into an arrowhead — Jump + launch — in
// luminous white glass over a deep indigo→violet continuous-curvature
// squircle, with a frosted lens layer, specular rims, and a soft bloom.
// The .icon bundle omits the baked squircle (macOS 26/27 applies native
// Liquid Glass); legacy .icns retains the full raster for older APIs.
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: gen-icon.swift <output-iconset-dir> [output-icon-bundle-dir]\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: args[1], isDirectory: true)
let iconBundleURL: URL? = args.count >= 3
    ? URL(fileURLWithPath: args[2], isDirectory: true)
    : nil

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r, g, b, a])!
}

func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(
        colorsSpace: colorSpace,
        colors: stops.map(\.0) as CFArray,
        locations: stops.map(\.1)
    )!
}

/// Superellipse (n = 5) approximating Apple's continuous-corner icon shape.
func squirclePath(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let n: CGFloat = 5
    let a = rect.width / 2
    let b = rect.height / 2
    let cx = rect.midX
    let cy = rect.midY
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t)
        let s = sin(t)
        let x = cx + a * (c >= 0 ? 1 : -1) * pow(abs(c), 2 / n)
        let y = cy + b * (s >= 0 ? 1 : -1) * pow(abs(s), 2 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

/// Icon body rect for macOS 26 grid (100 pt margin at 1024).
func iconBodyRect(size: CGFloat) -> CGRect {
    let inset = (size * 100 / 1024).rounded()
    return CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
}

/// Core Graphics coords (origin bottom-left).
func glyphCenterline(in body: CGRect) -> CGPath {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: body.minX + body.width * x, y: body.minY + body.height * y)
    }
    let path = CGMutablePath()
    let stemX: CGFloat = 0.595
    let hookRadius: CGFloat = 0.155
    let hookCenterY: CGFloat = 0.405
    let tipY: CGFloat = 0.795

    let center = p(stemX - hookRadius, hookCenterY)
    let r = body.width * hookRadius
    let startAngle = CGFloat.pi * 1.06
    path.move(to: CGPoint(x: center.x + r * cos(startAngle), y: center.y + r * sin(startAngle)))
    path.addArc(center: center, radius: r, startAngle: startAngle, endAngle: 2 * .pi, clockwise: false)
    path.addLine(to: p(stemX, tipY))

    let wing: CGFloat = 0.135
    path.move(to: p(stemX - wing, tipY - wing))
    path.addLine(to: p(stemX, tipY))
    path.addLine(to: p(stemX + wing, tipY - wing))
    return path
}

func glyphStrokeWidth(in body: CGRect, small: Bool = false) -> CGFloat {
    body.width * (small ? 0.13 : 0.098)
}

func filledGlyphPath(in body: CGRect, small: Bool = false) -> CGPath {
    let strokeWidth = glyphStrokeWidth(in: body, small: small)
    let glyphBox = small ? body.insetBy(dx: -body.width * 0.06, dy: -body.height * 0.06) : body
    return glyphCenterline(in: glyphBox).copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

// MARK: - Legacy full-bleed raster (squircle + glyph)

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let small = size <= 32
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let body = iconBodyRect(size: s)
    let shape = squirclePath(in: body)

    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.010), blur: s * 0.030, color: rgba(0.05, 0.02, 0.20, 0.45))
        ctx.addPath(shape)
        ctx.setFillColor(rgba(0.20, 0.14, 0.55))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([
            (rgba(0.40, 0.55, 1.00), 0.0),
            (rgba(0.36, 0.33, 0.96), 0.42),
            (rgba(0.30, 0.16, 0.78), 0.78),
            (rgba(0.18, 0.08, 0.48), 1.0)
        ]),
        start: CGPoint(x: body.minX + body.width * 0.3, y: body.maxY),
        end: CGPoint(x: body.maxX - body.width * 0.2, y: body.minY),
        options: extend
    )

    drawAtmosphere(in: ctx, body: body, size: s, dark: false)

    if !small {
        let lensRadius = body.width * 0.372
        let lensCenter = CGPoint(x: body.minX + body.width * 0.505, y: body.minY + body.height * 0.522)
        let lens = CGPath(
            ellipseIn: CGRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2),
            transform: nil
        )
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.04, color: rgba(0.08, 0.02, 0.30, 0.35))
        ctx.addPath(lens)
        ctx.setFillColor(rgba(1, 1, 1, 0.10))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(lens)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([(rgba(1, 1, 1, 0.22), 0), (rgba(1, 1, 1, 0.02), 0.6), (rgba(1, 1, 1, 0.08), 1)]),
            start: CGPoint(x: lensCenter.x, y: lensCenter.y + lensRadius),
            end: CGPoint(x: lensCenter.x, y: lensCenter.y - lensRadius),
            options: extend
        )
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(lens)
        ctx.setLineWidth(s * 0.006)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([(rgba(1, 1, 1, 0.75), 0), (rgba(1, 1, 1, 0.10), 0.55), (rgba(1, 1, 1, 0.35), 1)]),
            start: CGPoint(x: lensCenter.x - lensRadius * 0.4, y: lensCenter.y + lensRadius),
            end: CGPoint(x: lensCenter.x + lensRadius * 0.4, y: lensCenter.y - lensRadius),
            options: extend
        )
        ctx.restoreGState()
    }

    let strokeWidth = glyphStrokeWidth(in: body, small: small)
    let glyphBox = small ? body.insetBy(dx: -body.width * 0.06, dy: -body.height * 0.06) : body
    let centerline = glyphCenterline(in: glyphBox)
    let glyph = centerline.copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)

    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.014), blur: s * 0.035, color: rgba(0.10, 0.02, 0.35, 0.55))
        ctx.addPath(glyph)
        ctx.setFillColor(rgba(1, 1, 1, 1))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(glyph)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([(rgba(1, 1, 1), 0), (rgba(0.93, 0.94, 1.0), 0.55), (rgba(0.80, 0.80, 1.0), 1)]),
        start: CGPoint(x: body.midX, y: body.maxY - body.height * 0.18),
        end: CGPoint(x: body.midX, y: body.minY + body.height * 0.22),
        options: extend
    )
    if !small {
        ctx.drawLinearGradient(
            gradient([(rgba(0.55, 0.50, 1.0, 0.0), 0), (rgba(0.55, 0.50, 1.0, 0.22), 1)]),
            start: CGPoint(x: body.midX, y: body.midY + body.height * 0.1),
            end: CGPoint(x: body.midX, y: body.minY + body.height * 0.22),
            options: extend
        )
    }
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.setLineWidth(max(1, s * (small ? 0.03 : 0.007)))
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([(rgba(1, 1, 1, small ? 0.30 : 0.55), 0), (rgba(1, 1, 1, 0.06), 0.5), (rgba(1, 1, 1, small ? 0.06 : 0.18), 1)]),
        start: CGPoint(x: body.midX, y: body.maxY),
        end: CGPoint(x: body.midX, y: body.minY),
        options: extend
    )
    ctx.restoreGState()

    ctx.restoreGState()

    let cgImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])!
}

func drawAtmosphere(in ctx: CGContext, body: CGRect, size: CGFloat, dark: Bool) {
    let cool = dark ? 0.38 : 0.55
    let warm = dark ? 0.22 : 0.38
    ctx.drawRadialGradient(
        gradient([(rgba(0.80, 0.90, 1.0, cool), 0), (rgba(0.70, 0.82, 1.0, 0.0), 1)]),
        startCenter: CGPoint(x: body.minX + body.width * 0.22, y: body.maxY - body.height * 0.12),
        startRadius: 0,
        endCenter: CGPoint(x: body.minX + body.width * 0.22, y: body.maxY - body.height * 0.12),
        endRadius: body.width * 0.62,
        options: extend
    )
    ctx.drawRadialGradient(
        gradient([(rgba(0.98, 0.40, 0.85, warm), 0), (rgba(0.98, 0.40, 0.85, 0.0), 1)]),
        startCenter: CGPoint(x: body.maxX - body.width * 0.08, y: body.minY + body.height * 0.06),
        startRadius: 0,
        endCenter: CGPoint(x: body.maxX - body.width * 0.08, y: body.minY + body.height * 0.06),
        endRadius: body.width * 0.55,
        options: extend
    )
}

/// Transparent 1024 layer: bloom + frosted lens (no squircle, no glyph).
func renderAtmosphereLayer(dark: Bool) -> Data {
    let size = 1024
    let s = CGFloat(size)
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    let body = iconBodyRect(size: s)
    ctx.saveGState()
    ctx.addPath(squirclePath(in: body))
    ctx.clip()
    drawAtmosphere(in: ctx, body: body, size: s, dark: dark)

    let lensRadius = body.width * 0.372
    let lensCenter = CGPoint(x: body.minX + body.width * 0.505, y: body.minY + body.height * 0.522)
    let lens = CGPath(
        ellipseIn: CGRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2),
        transform: nil
    )
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.04, color: rgba(0.08, 0.02, 0.30, dark ? 0.22 : 0.35))
    ctx.addPath(lens)
    ctx.setFillColor(rgba(1, 1, 1, dark ? 0.06 : 0.10))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(lens)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([(rgba(1, 1, 1, dark ? 0.14 : 0.22), 0), (rgba(1, 1, 1, 0.02), 0.6), (rgba(1, 1, 1, dark ? 0.04 : 0.08), 1)]),
        start: CGPoint(x: lensCenter.x, y: lensCenter.y + lensRadius),
        end: CGPoint(x: lensCenter.x, y: lensCenter.y - lensRadius),
        options: extend
    )
    ctx.restoreGState()
    ctx.restoreGState()

    let cgImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])!
}

// MARK: - SVG export (Icon Composer layers)

func svgY(_ y: CGFloat, canvas: CGFloat) -> CGFloat {
    canvas - y
}

func svgPoint(_ pt: CGPoint, canvas: CGFloat) -> CGPoint {
    CGPoint(x: pt.x, y: svgY(pt.y, canvas: canvas))
}

func svgGlyphMarkup(canvas: CGFloat = 1024) -> String {
    let body = iconBodyRect(size: canvas)
    let strokeWidth = glyphStrokeWidth(in: body)
    let centerline = glyphCenterline(in: body)

    var pathCommands = ""
    var subpathOpen = false
    centerline.applyWithBlock { element in
        let pointsPtr = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint:
            let p = svgPoint(pointsPtr[0], canvas: canvas)
            pathCommands += "\(subpathOpen ? " " : "")M \(fmt(p.x)) \(fmt(p.y))"
            subpathOpen = true
        case .addLineToPoint:
            let p = svgPoint(pointsPtr[0], canvas: canvas)
            pathCommands += " L \(fmt(p.x)) \(fmt(p.y))"
        case .addQuadCurveToPoint:
            let p1 = svgPoint(pointsPtr[0], canvas: canvas)
            let p2 = svgPoint(pointsPtr[1], canvas: canvas)
            pathCommands += " Q \(fmt(p1.x)) \(fmt(p1.y)) \(fmt(p2.x)) \(fmt(p2.y))"
        case .addCurveToPoint:
            let p1 = svgPoint(pointsPtr[0], canvas: canvas)
            let p2 = svgPoint(pointsPtr[1], canvas: canvas)
            let p3 = svgPoint(pointsPtr[2], canvas: canvas)
            pathCommands += " C \(fmt(p1.x)) \(fmt(p1.y)) \(fmt(p2.x)) \(fmt(p2.y)) \(fmt(p3.x)) \(fmt(p3.y))"
        case .closeSubpath:
            pathCommands += " Z"
        @unknown default:
            break
        }
    }

    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(canvas)) \(Int(canvas))">
      <path fill="none" stroke="#FFFFFF" stroke-width="\(fmt(strokeWidth))" stroke-linecap="round" stroke-linejoin="round" d="\(pathCommands.trimmingCharacters(in: .whitespaces))"/>
    </svg>
    """
}

func svgMonoGlyphMarkup(canvas: CGFloat = 1024) -> String {
    let body = iconBodyRect(size: canvas)
    let filled = filledGlyphPath(in: body)
    var d = ""
    filled.applyWithBlock { element in
        let pointsPtr = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint:
            let p = svgPoint(pointsPtr[0], canvas: canvas)
            d += " M \(fmt(p.x)) \(fmt(p.y))"
        case .addLineToPoint:
            let p = svgPoint(pointsPtr[0], canvas: canvas)
            d += " L \(fmt(p.x)) \(fmt(p.y))"
        case .addQuadCurveToPoint:
            let p1 = svgPoint(pointsPtr[0], canvas: canvas)
            let p2 = svgPoint(pointsPtr[1], canvas: canvas)
            d += " Q \(fmt(p1.x)) \(fmt(p1.y)) \(fmt(p2.x)) \(fmt(p2.y))"
        case .addCurveToPoint:
            let p1 = svgPoint(pointsPtr[0], canvas: canvas)
            let p2 = svgPoint(pointsPtr[1], canvas: canvas)
            let p3 = svgPoint(pointsPtr[2], canvas: canvas)
            d += " C \(fmt(p1.x)) \(fmt(p1.y)) \(fmt(p2.x)) \(fmt(p2.y)) \(fmt(p3.x)) \(fmt(p3.y))"
        case .closeSubpath:
            d += " Z"
        @unknown default:
            break
        }
    }
    d = d.trimmingCharacters(in: .whitespaces)
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(Int(canvas)) \(Int(canvas))">
      <path fill="#FFFFFF" fill-rule="evenodd" d="\(d)"/>
    </svg>
    """
}

func fmt(_ v: CGFloat) -> String {
    String(format: "%.2f", v)
}

let iconComposerJSON = """
{
  "fill-specializations" : [
    {
      "value" : {
        "automatic-gradient" : "extended-srgb:0.40000,0.55000,1.00000,1.00000"
      }
    },
    {
      "appearance" : "dark",
      "value" : {
        "automatic-gradient" : "extended-srgb:0.22000,0.10000,0.48000,1.00000"
      }
    }
  ],
  "groups" : [
    {
      "blur-material" : null,
      "layers" : [
        {
          "glass" : false,
          "hidden-specializations" : [
            { "value" : false },
            { "appearance" : "tinted", "value" : true }
          ],
          "image-name-specializations" : [
            { "value" : "atmosphere-light.png" },
            { "appearance" : "dark", "value" : "atmosphere-dark.png" }
          ],
          "name" : "atmosphere"
        },
        {
          "glass" : true,
          "hidden-specializations" : [
            { "value" : false },
            { "appearance" : "tinted", "value" : true }
          ],
          "image-name" : "glyph.svg",
          "name" : "glyph"
        },
        {
          "glass" : true,
          "hidden-specializations" : [
            { "value" : true },
            { "appearance" : "tinted", "value" : false }
          ],
          "image-name" : "glyph-mono.svg",
          "name" : "glyph-mono"
        }
      ],
      "lighting" : "individual",
      "shadow" : {
        "kind" : "neutral",
        "opacity" : 0.28
      },
      "specular" : true,
      "translucency" : {
        "enabled" : true,
        "value" : 0.38
      }
    }
  ],
  "supported-platforms" : {
    "squares" : [
      "macOS"
    ]
  }
}
"""

func writeIconComposerBundle(at bundleURL: URL) throws {
    let assets = bundleURL.appendingPathComponent("Assets", isDirectory: true)
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    try iconComposerJSON.write(to: bundleURL.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
    try svgGlyphMarkup().write(to: assets.appendingPathComponent("glyph.svg"), atomically: true, encoding: .utf8)
    try svgMonoGlyphMarkup().write(to: assets.appendingPathComponent("glyph-mono.svg"), atomically: true, encoding: .utf8)
    try renderAtmosphereLayer(dark: false).write(to: assets.appendingPathComponent("atmosphere-light.png"))
    try renderAtmosphereLayer(dark: true).write(to: assets.appendingPathComponent("atmosphere-dark.png"))
}

// MARK: - Main

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let data = renderIcon(size: px)
    try data.write(to: iconsetURL.appendingPathComponent(filename))
}

if let iconBundleURL {
    try writeIconComposerBundle(at: iconBundleURL)
}