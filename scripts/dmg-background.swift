// Render Finder's installation window at both native scales using macOS fonts.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let version = CommandLine.arguments[2]
let width = 720, height = 480

func ink(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
    NSPoint(x: x, y: CGFloat(height) - y)
}

func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
           _ weight: NSFont.Weight, _ color: NSColor, alignment: CGFloat = 0.5) {
    let line = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
    ])
    line.draw(at: point(round(x - line.size().width * alignment), round(y + line.size().height / 2)))
}

func stroke(_ path: NSBezierPath, _ color: NSColor, _ thickness: CGFloat) {
    color.setStroke()
    path.lineWidth = thickness
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.stroke()
}

func draw() {
    let canvas = NSRect(x: 0, y: 0, width: width, height: height)
    let teal = ink(0x007f78)
    NSGradient(colors: [ink(0xffffff), ink(0xe4faf4), ink(0xa6e6dd)])!
        .draw(in: canvas, angle: -90)

    // Fine engraved arcs frame the title like the dial on the app icon.
    for center: CGFloat in [-52, 772] {
        for i in 0...24 {
            let r = CGFloat(96 + 5 * i)
            let circle = NSBezierPath(ovalIn: NSRect(origin: point(center-r, r-58),
                                                      size: NSSize(width: 2*r, height: 2*r)))
            stroke(circle, ink(0x00867e, 0.14), 0.65)
        }
    }
    label("RW Pass", 360, 59, 38, .bold, ink(0x073637))
    label("Drag RW Pass to Applications to install.", 360, 101, 16, .medium, ink(0x396561))

    for x: CGFloat in [188, 532] {
        let well = NSBezierPath(roundedRect: NSRect(origin: point(x-94, 321),
                                  size: NSSize(width: 188, height: 174)), xRadius: 35, yRadius: 35)
        ink(0xffffff, 0.55).setFill()
        well.fill()
        stroke(well, ink(0xffffff, 0.95), 1.5)
    }
    let arrow = NSBezierPath()
    arrow.move(to: point(331, 215))
    arrow.line(to: point(390, 215))
    arrow.move(to: point(376, 201))
    arrow.line(to: point(390, 215))
    arrow.line(to: point(376, 229))
    stroke(arrow, teal, 4)
    for x in [309, 320] {
        teal.setFill()
        NSBezierPath(ovalIn: NSRect(x: x-2, y: height-217, width: 4, height: 4)).fill()
    }

    // Two interwoven sets of curves echo security printing.
    for layer in 0...1 {
        for i in 0...36 {
            let t = CGFloat(i) / 36
            let path = NSBezierPath()
            path.move(to: point(0, layer == 0 ? 306 + t*98 : 371 - t*34))
            path.curve(to: point(720, layer == 0 ? 370 - t*44 : 302 + t*126),
                       controlPoint1: point(235, layer == 0 ? 460 - t*130 : 424 + t*80),
                       controlPoint2: point(485, layer == 0 ? 274 + t*175 : 327 + t*24))
            if i == 0 {
                path.line(to: point(720, 481))
                path.line(to: point(0, 481))
                path.close()
                let colors = layer == 0 ? [ink(0x4bcab4), ink(0x007f78)] :
                                          [ink(0x00847d), ink(0x043537)]
                NSGradient(colors: colors)!.draw(in: path, angle: -110)
            } else {
                stroke(path, ink(layer == 0 ? 0xf1ffec : 0x66e7ce, 0.36 - t*0.26), 0.7)
            }
        }
    }
    label("Parendum", 32, 417, 15, .semibold, .white, alignment: 0)
    label("macOS   ·   \(version)", 688, 417, 13, .medium, ink(0xdafff7), alignment: 1)
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
        pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    let filename = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(filename))
}
