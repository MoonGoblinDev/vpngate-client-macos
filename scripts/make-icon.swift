// Renders the app icon: a flat vermilion torii (Japanese for "gate") on a warm paper tile.
// Usage: swift scripts/make-icon.swift <output.png>   (1024×1024)
import AppKit

let size: CGFloat = 1024
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Work in top-left coordinates.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let paper = color(0xF4ECDF)
let vermilion = color(0xE5432F)
let ink = color(0x24242C)

// Tile on the macOS icon grid (824pt, inset 100pt), with the standard soft drop shadow.
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                  cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.3))
ctx.addPath(tile)
ctx.setFillColor(paper)
ctx.fillPath()
ctx.restoreGState()

func fill(_ path: CGPath, _ fillColor: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(fillColor)
    ctx.fillPath()
}

// Pillars, slightly splayed toward the ground.
let pillars = CGMutablePath()
pillars.addLines(between: [CGPoint(x: 334, y: 372), CGPoint(x: 396, y: 372),
                           CGPoint(x: 386, y: 790), CGPoint(x: 314, y: 790)])
pillars.closeSubpath()
pillars.addLines(between: [CGPoint(x: 628, y: 372), CGPoint(x: 690, y: 372),
                           CGPoint(x: 710, y: 790), CGPoint(x: 638, y: 790)])
pillars.closeSubpath()
fill(pillars, vermilion)

// Shimaki (band under the top lintel), gakuzuka (center strut) and nuki (tie beam).
let beams = CGMutablePath()
beams.addRect(CGRect(x: 236, y: 336, width: 552, height: 44))
beams.addRect(CGRect(x: 488, y: 378, width: 48, height: 72))
beams.addRect(CGRect(x: 214, y: 446, width: 596, height: 50))
fill(beams, vermilion)

// Kasagi: the black top lintel with upswept ends.
let kasagi = CGMutablePath()
kasagi.move(to: CGPoint(x: 176, y: 246))
kasagi.addQuadCurve(to: CGPoint(x: 512, y: 282), control: CGPoint(x: 340, y: 282))
kasagi.addQuadCurve(to: CGPoint(x: 848, y: 246), control: CGPoint(x: 684, y: 282))
kasagi.addLine(to: CGPoint(x: 826, y: 306))
kasagi.addQuadCurve(to: CGPoint(x: 512, y: 340), control: CGPoint(x: 676, y: 340))
kasagi.addQuadCurve(to: CGPoint(x: 198, y: 306), control: CGPoint(x: 348, y: 340))
kasagi.closeSubpath()
fill(kasagi, ink)

// Black bases at the foot of each pillar.
let bases = CGMutablePath()
bases.addRect(CGRect(x: 302, y: 752, width: 96, height: 52))
bases.addRect(CGRect(x: 626, y: 752, width: 96, height: 52))
fill(bases, ink)

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
print("Wrote \(output)")
