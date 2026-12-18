import AppKit

// Renders the SecurityRobotMac app icon: a dark monitoring device with a
// watching camera-eye — green iris (the app's "armed/recording" color),
// specular highlight, and a red REC dot on the bezel.
//
// Draws every Apple icns pixel size into build/AppIcon.iconset/ so
// `iconutil -c icns build/AppIcon.iconset -o AppIcon.icns` can build the bundle icon:
//   cd SecurityRobotMac
//   swiftc make_icon.swift -o build/make_icon && ./build/make_icon
//   iconutil -c icns build/AppIcon.iconset -o AppIcon.icns
//
// All drawing happens in a 1024×1024 design space and is scaled per size,
// so every size is rendered (not downscaled) and stays crisp.

let outDir = "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func render(px: Int) -> NSImage {
    let img = NSImage(size: NSSize(width: px, height: px))
    img.lockFocus()
    defer { img.unlockFocus() }
    guard let ctx = NSGraphicsContext.current?.cgContext else { return img }

    ctx.saveGState()
    ctx.scaleBy(x: CGFloat(px) / 1024.0, y: CGFloat(px) / 1024.0)
    defer { ctx.restoreGState() }

    // Design space: 1024×1024, y-up (AppKit). Apple grid: 824pt artwork in
    // the 1024 canvas, corner radius ≈ 185.
    let cx: CGFloat = 512, cy: CGFloat = 512

    // Background squircle: dark navy, night-device feel.
    let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                          xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.09, green: 0.12, blue: 0.19, alpha: 1),
               ending: NSColor(red: 0.03, green: 0.05, blue: 0.10, alpha: 1))?
        .draw(in: bg, angle: -90)
    if px > 64 {
        // Hairline border reads as a device edge at large sizes only.
        let border = NSBezierPath(roundedRect: NSRect(x: 105, y: 105, width: 814, height: 814),
                                  xRadius: 180, yRadius: 180)
        border.lineWidth = 5
        NSColor.white.withAlphaComponent(0.07).setStroke()
        border.stroke()
    }

    // Lens bezel + metal ring.
    let bezel = NSBezierPath(ovalIn: NSRect(x: cx - 305, y: cy - 305, width: 610, height: 610))
    NSColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1).setFill()
    bezel.fill()
    let ring = NSBezierPath(ovalIn: NSRect(x: cx - 282, y: cy - 282, width: 564, height: 564))
    ring.lineWidth = 16
    NSColor(red: 0.20, green: 0.26, blue: 0.36, alpha: 1).setStroke()
    ring.stroke()

    // Ambient glow: iris light spilling onto the bezel. Clipped to the
    // squircle so it never leaks past the icon edge.
    ctx.saveGState()
    bg.addClip()
    NSGradient(starting: NSColor(red: 0.24, green: 0.86, blue: 0.66, alpha: 0.22),
               ending: NSColor(red: 0.24, green: 0.86, blue: 0.66, alpha: 0.0))?
        .draw(in: NSBezierPath(ovalIn: NSRect(x: cx - 370, y: cy - 370, width: 740, height: 740)),
              relativeCenterPosition: NSPoint(x: 0, y: 0))
    ctx.restoreGState()

    // Iris — green gradient (armed/recording color of the app UI).
    let iris = NSBezierPath(ovalIn: NSRect(x: cx - 205, y: cy - 205, width: 410, height: 410))
    NSGradient(starting: NSColor(red: 0.24, green: 0.86, blue: 0.66, alpha: 1),
               ending: NSColor(red: 0.03, green: 0.55, blue: 0.42, alpha: 1))?
        .draw(in: iris, angle: -60)

    // Aperture pupil with a faint inner ring.
    let pupil = NSBezierPath(ovalIn: NSRect(x: cx - 95, y: cy - 95, width: 190, height: 190))
    NSColor(red: 0.01, green: 0.13, blue: 0.10, alpha: 1).setFill()
    pupil.fill()
    let pupilRing = NSBezierPath(ovalIn: NSRect(x: cx - 95, y: cy - 95, width: 190, height: 190))
    pupilRing.lineWidth = 8
    NSColor(red: 0.16, green: 0.62, blue: 0.48, alpha: 0.8).setStroke()
    pupilRing.stroke()

    // Specular highlights (glass).
    if px > 64 {
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: cx - 140, y: cy + 40, width: 72, height: 72)).fill()
        NSColor.white.withAlphaComponent(0.35).setFill()
        NSBezierPath(ovalIn: NSRect(x: cx + 52, y: cy - 124, width: 38, height: 38)).fill()
    } else {
        NSColor.white.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(x: cx - 150, y: cy + 35, width: 90, height: 90)).fill()
    }

    // REC dot on the bezel, top-right (soft glow + solid core).
    let angle: CGFloat = .pi / 5
    let dx = cos(angle) * 268, dy = sin(angle) * 268
    NSColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 0.28).setFill()
    NSBezierPath(ovalIn: NSRect(x: cx + dx - 64, y: cy + dy - 64, width: 128, height: 128)).fill()
    NSColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: cx + dx - 40, y: cy + dy - 40, width: 80, height: 80)).fill()

    return img
}

func writePNG(_ img: NSImage, to path: String) {
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG encode failed")
    }
    try! png.write(to: URL(fileURLWithPath: path))
}

// Apple icns families — one pixel size can serve two slots (@2x pairs).
let slots: [(px: Int, file: String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"), (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"), (1024, "icon_512x512@2x.png"),
]
for (px, file) in slots {
    writePNG(render(px: px), to: "\(outDir)/\(file)")
}
print("iconset written to \(outDir) (\(slots.count) slots)")
