// 앱 아이콘 생성기. 빌드 때 `swift Tools/MakeIcon.swift <출력.iconset>` 으로 돌려
// iconutil 이 .icns 로 묶을 PNG 들을 만든다. 그림은 코드로만 그리므로 바이너리 자료가 없다.
//
// 어두운 둥근 사각형 위에 원근으로 멀어지는 도로, 가운데 황색 차선, 아래쪽에 시각 표시 막대.

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ side: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = side / 1024                                     // 1024 기준으로 그린 뒤 비례 축소

    // macOS 아이콘 여백: 전체의 약 10 % 를 비워 둔다
    let inset = 100 * s
    let box = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let shape = NSBezierPath(roundedRect: box, xRadius: 185 * s, yRadius: 185 * s)

    ctx.saveGState()
    shape.addClip()
    let bg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                        colors: [NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 1).cgColor,
                                 NSColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1).cgColor] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])

    // 지평선 쪽 옅은 빛
    let horizon = box.minY + box.height * 0.60
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 0.42).cgColor,
                                   NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 0).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: box.midX, y: horizon), startRadius: 0,
                           endCenter: CGPoint(x: box.midX, y: horizon), endRadius: box.width * 0.52, options: [])

    // 도로: 아래가 넓고 위가 좁은 사다리꼴
    let road = NSBezierPath()
    road.move(to: CGPoint(x: box.minX + box.width * 0.02, y: box.minY))
    road.line(to: CGPoint(x: box.minX + box.width * 0.44, y: horizon))
    road.line(to: CGPoint(x: box.minX + box.width * 0.56, y: horizon))
    road.line(to: CGPoint(x: box.minX + box.width * 0.98, y: box.minY))
    road.close()
    NSColor(srgbRed: 0.23, green: 0.23, blue: 0.25, alpha: 1).setFill()
    road.fill()

    // 가운데 황색 차선 (멀어질수록 짧고 가늘게)
    NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1).setFill()
    // 멀어질수록 짧고 가늘고 촘촘하게. 칸 수를 정해 두고 지평선까지 고르게 나눈다.
    let dashes = 7
    let run = horizon - box.minY
    for i in 0..<dashes {
        let k = pow(1 - Double(i) / Double(dashes), 1.6)    // 1 = 가까움, 0 = 지평선
        let y = box.minY + run * (1 - k)
        let w = 34 * s * max(0.25, k)
        let h = run * 0.085 * max(0.22, k)
        NSBezierPath(roundedRect: CGRect(x: box.midX - w / 2, y: y, width: w, height: h),
                     xRadius: w / 2, yRadius: w / 2).fill()
    }

    // 아래쪽 시각 표시 막대 — 이 앱이 하는 일(영상에 시각을 입히는 것)의 표식
    let barW = box.width * 0.52, barH = 92 * s
    let bar = CGRect(x: box.midX - barW / 2, y: box.minY + 86 * s, width: barW, height: barH)
    NSColor(white: 0, alpha: 0.72).setFill()
    NSBezierPath(roundedRect: bar, xRadius: 26 * s, yRadius: 26 * s).fill()
    NSColor.white.setFill()
    for i in 0..<3 {                                        // 숫자를 흉내낸 세 칸
        let w = [0.30, 0.22, 0.26][i] * bar.width
        let x = bar.minX + 0.08 * bar.width + [0.0, 0.34, 0.60][i] * bar.width
        NSBezierPath(roundedRect: CGRect(x: x, y: bar.midY - 16 * s, width: w, height: 32 * s),
                     xRadius: 16 * s, yRadius: 16 * s).fill()
    }
    ctx.restoreGState()

    // 안쪽 테두리 한 줄
    NSColor(white: 1, alpha: 0.10).setStroke()
    shape.lineWidth = 4 * s
    shape.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for (name, side) in [("16x16", 16.0), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                     ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512),
                     ("512x512", 512), ("512x512@2x", 1024)] {
    let rep = draw(CGFloat(side))
    guard let data = rep.representation(using: .png, properties: [:]) else { continue }
    try? data.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
print("아이콘 \(out) 생성 완료")
