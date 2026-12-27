import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draw at each target size. The rounded outer edge is part of the artwork on macOS.
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ rgb: Int, alpha: CGFloat = 1) -> CGColor {
  let components = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
  return CGColor(colorSpace: space, components: components + [alpha])!
}

func image(pixels: Int) -> CGImage {
  let scale = CGFloat(pixels) / 1024
  let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                          bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.translateBy(x: 0, y: CGFloat(pixels))
  context.scaleBy(x: scale, y: -scale)

  func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
  }
  func fill(_ path: CGPath, _ alpha: CGFloat) {
    context.setFillColor(color(0xffffff, alpha: alpha))
    context.addPath(path)
    context.fillPath()
  }
  func shade(_ path: CGPath, _ top: CGColor, _ bottom: CGColor) {
    let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: nil)!
    let bounds = path.boundingBox
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(gradient, start: CGPoint(x: bounds.midX, y: bounds.minY),
                               end: CGPoint(x: bounds.midX, y: bounds.maxY), options: [])
    context.restoreGState()
  }

  let tile = box(100, 100, 824, 824, 185)
  shade(tile, color(0x33333d), color(0x17171b))
  context.setStrokeColor(color(0xffffff, alpha: 0.10))
  context.setLineWidth(3)
  context.addPath(tile)
  context.strokePath()

  // One shadow for the sidebar and the two panes together.
  context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 36 * scale,
                    color: color(0, alpha: 0.35))
  context.beginTransparencyLayer(auxiliaryInfo: nil)
  fill(box(188, 220, 132, 584, 46), 0.07)
  let dots = [color(0x4c8dff), color(0x3ecf8e), color(0xf2b53d), color(0xffffff, alpha: 0.22)]
  for (index, dot) in dots.enumerated() {
    context.setFillColor(dot)
    context.fillEllipse(in: CGRect(x: 220, y: 282 + index * 112, width: 68, height: 68))
  }
  shade(box(368, 220, 238, 584, 48), color(0xffffff, alpha: 0.30), color(0xffffff, alpha: 0.16))
  fill(box(404, 272, 120, 26, 13), 0.30)
  fill(box(404, 330, 166, 18, 9), 0.15)
  fill(box(404, 376, 140, 18, 9), 0.15)
  shade(box(646, 220, 190, 584, 48), color(0xffffff, alpha: 0.15), color(0xffffff, alpha: 0.07))
  fill(box(682, 272, 96, 26, 13), 0.18)
  context.endTransparencyLayer()
  return context.makeImage()!
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
    let file = directory.appendingPathComponent(name)
    guard let output = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(output, image(pixels: points * scale), nil)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
  }
}
