import AppKit

// One printer drawing: macOS uses its original transparent margins; iPadOS
// supplies the full-bleed opaque master and lets the system apply its mask.
func drawPrinter(fullBleed: Bool) {
  func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ r: CGFloat, _ color: NSColor) {
    color.setFill()
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
      .fill()
  }
  let shape = fullBleed ? NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1024, height: 1024)) : NSBezierPath(
    roundedRect: NSRect(x: 66, y: 66, width: 892, height: 892), xRadius: 202, yRadius: 202)
  let navy = NSColor(srgbRed: 0.04, green: 0.17, blue: 0.39, alpha: 1)
  NSGradient(
    starting: NSColor(srgbRed: 0.22, green: 0.79, blue: 1, alpha: 1),
    ending: NSColor(srgbRed: 0.01, green: 0.23, blue: 0.84, alpha: 1))!.draw(
      in: shape, angle: 280)
  box(288, 578, 448, 235, 38, .white)
  box(170, 311, 684, 342, 76, navy)
  box(242, 385, 540, 66, 30, .black)
  box(288, 192, 448, 225, 30, .white)
  for i in 0...2 { box(342, 342 - 48 * i, i == 2 ? 208 : 341, 21, 10, navy) }
  for (i, c) in [NSColor.cyan, .magenta, .yellow].enumerated() {
    box(594 + i * 67, 536, 42, 42, 21, c)
  }
}

if CommandLine.arguments.count > 1 {
  guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--ipad" else {
    fputs("Usage: swift Tools/Icon.swift [--ipad OUTPUT.png]\n", stderr)
    exit(2)
  }
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let bitmap = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
  drawPrinter(fullBleed: true)
  NSGraphicsContext.current = nil
  let png = NSBitmapImageRep(cgImage: bitmap.makeImage()!).representation(using: .png, properties: [:])!
  try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
  exit(0)
}

let root = "build/TankPrint.iconset"
for n in [16, 32, 128, 256, 512] {
  for mult in [1, 2] {
    let pixels = n * mult
    let px = CGFloat(pixels) / 1024
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.current = graphics
    graphics.cgContext.scaleBy(x: px, y: px)
    drawPrinter(fullBleed: false)
    NSGraphicsContext.current = nil
    let name = "icon_\(n)x\(n)" + (mult == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: root + "/" + name))
  }
}

func section(_ type: String, _ data: Data) -> Data {
  var size = UInt32(8 + data.count).bigEndian
  return Data(type.utf8) + withUnsafeBytes(of: &size) { Data($0) } + data
}
var payload = Data()
for (size,key) in [(16,"icp4"),(32,"icp5"),(128,"ic07"),(256,"ic08"),(512,"ic09")] {
  let url = URL(fileURLWithPath: "\(root)/icon_\(size)x\(size).png")
  payload += section(key, try Data(contentsOf:url))
}
payload += section("ic10", try Data(contentsOf:URL(fileURLWithPath:root+"/icon_512x512@2x.png")))
try section("icns",payload).write(to:URL(fileURLWithPath:"build/TankPrint.app/Contents/Resources/TankPrint.icns"))
