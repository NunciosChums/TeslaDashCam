// 앱 아이콘 생성기. 빌드 때 `swift Tools/MakeIcon.swift <출력.iconset>` 으로 돌려
// iconutil 이 .icns 로 묶을 PNG 들을 만든다. 그림은 코드로만 그리므로 바이너리 자료가 없다.
//
// 어두운 둥근 사각형 위에 그릴 없는 전기 세단을 정면에서 본 모습. 차체는 테슬라 레드,
// 지붕은 통유리, 앞유리 위쪽(테슬라 대시캠이 실제로 달린 자리)에 녹화 중인 카메라.
// 상표인 로고나 글자는 넣지 않고 색과 실루엣으로만 테슬라임을 알린다.

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a).cgColor
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations)!
}

func draw(_ side: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = side / 1024                                     // 1024 기준으로 그린 뒤 비례 축소

    // 좌표는 1024 캔버스의 왼쪽 위 기준으로 적는다 (디자인 도구와 같은 방향)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (1024 - y) * s) }
    func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: x0 * s, y: (1024 - y1) * s, width: (x1 - x0) * s, height: (y1 - y0) * s)
    }
    func fill(_ path: CGPath, _ color: CGColor) {
        ctx.addPath(path); ctx.setFillColor(color); ctx.fillPath()
    }
    // 경로 안을 위→아래 선형 그라디언트로 채운다
    func fill(_ path: CGPath, _ g: CGGradient, from y0: CGFloat, to y1: CGFloat) {
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        ctx.drawLinearGradient(g, start: p(512, y0), end: p(512, y1), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
    // 좌우 대칭 경로: 왼쪽 절반만 만들고 거울에 비춰 하나 더
    func mirrored(_ path: CGPath) -> CGPath {
        var t = CGAffineTransform(translationX: side, y: 0).scaledBy(x: -1, y: 1)
        return path.copy(using: &t)!
    }

    // macOS 아이콘 여백: 전체의 약 10 % 를 비워 둔다
    let inset = 100 * s
    let box = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let shape = NSBezierPath(roundedRect: box, xRadius: 185 * s, yRadius: 185 * s)

    ctx.saveGState()
    shape.addClip()

    // ---------- 배경 ----------
    ctx.drawLinearGradient(gradient([rgb(0.15, 0.15, 0.17), rgb(0.035, 0.035, 0.04)], [0, 1]),
                           start: p(512, 100), end: p(512, 924), options: [])
    // 차 뒤의 붉은 후광
    let halo = gradient([rgb(0.91, 0.10, 0.17, 0.55), rgb(0.91, 0.10, 0.17, 0)], [0, 1])
    ctx.drawRadialGradient(halo, startCenter: p(512, 470), startRadius: 0,
                           endCenter: p(512, 470), endRadius: 430 * s, options: [])
    // 바닥: 차가 선 노면이 살짝 밝게
    let floor = CGPath(rect: rect(100, 640, 924, 924), transform: nil)
    fill(floor, gradient([rgb(1, 1, 1, 0), rgb(1, 1, 1, 0.06), rgb(1, 1, 1, 0)], [0, 0.35, 1]), from: 640, to: 924)
    // 바퀴 아래 그림자
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40 * s, color: rgb(0, 0, 0, 0.9))
    fill(CGPath(ellipseIn: rect(170, 762, 854, 816), transform: nil), rgb(0, 0, 0, 0.75))
    ctx.restoreGState()

    // ---------- 바퀴 (차체 뒤로 아래만 보인다) ----------
    let tire = CGPath(roundedRect: rect(212, 680, 300, 792), cornerWidth: 22 * s, cornerHeight: 22 * s, transform: nil)
    for t in [tire, mirrored(tire)] { fill(t, rgb(0.05, 0.05, 0.06)) }

    // ---------- 사이드미러 ----------
    let mirror = CGMutablePath()
    mirror.move(to: p(268, 462))
    mirror.addCurve(to: p(178, 452), control1: p(240, 444), control2: p(200, 438))
    mirror.addCurve(to: p(196, 490), control1: p(160, 464), control2: p(168, 488))
    mirror.addLine(to: p(262, 494))
    mirror.closeSubpath()
    for m in [mirror as CGPath, mirrored(mirror)] {
        fill(m, gradient([rgb(0.93, 0.16, 0.22), rgb(0.62, 0.04, 0.09)], [0, 1]), from: 440, to: 494)
    }

    // ---------- 캐빈: 차체색 기둥 + 통유리 ----------
    let cabin = CGMutablePath()
    cabin.move(to: p(262, 520))
    cabin.addCurve(to: p(372, 318), control1: p(300, 420), control2: p(330, 336))
    cabin.addCurve(to: p(652, 318), control1: p(450, 296), control2: p(574, 296))
    cabin.addCurve(to: p(762, 520), control1: p(694, 336), control2: p(724, 420))
    cabin.closeSubpath()
    fill(cabin, gradient([rgb(0.80, 0.08, 0.13), rgb(0.55, 0.03, 0.07)], [0, 1]), from: 300, to: 520)

    let glass = CGMutablePath()
    glass.move(to: p(300, 520))
    glass.addCurve(to: p(388, 342), control1: p(330, 434), control2: p(352, 358))
    glass.addCurve(to: p(636, 342), control1: p(458, 322), control2: p(566, 322))
    glass.addCurve(to: p(724, 520), control1: p(672, 358), control2: p(694, 434))
    glass.closeSubpath()
    fill(glass, gradient([rgb(0.20, 0.23, 0.29), rgb(0.06, 0.07, 0.09)], [0, 1]), from: 330, to: 520)
    // 유리에 비친 하늘: 비스듬한 빛 한 줄
    ctx.saveGState(); ctx.addPath(glass); ctx.clip()
    let sheen = CGMutablePath()
    sheen.move(to: p(560, 320)); sheen.addLine(to: p(640, 320))
    sheen.addLine(to: p(470, 520)); sheen.addLine(to: p(410, 520)); sheen.closeSubpath()
    fill(sheen, rgb(1, 1, 1, 0.07))
    ctx.restoreGState()

    // ---------- 대시캠: 앞유리 위 가운데 ----------
    let pod = CGPath(roundedRect: rect(466, 344, 558, 388), cornerWidth: 20 * s, cornerHeight: 20 * s, transform: nil)
    fill(pod, rgb(0.02, 0.02, 0.025))
    fill(CGPath(ellipseIn: rect(492, 350, 524, 382), transform: nil), rgb(0.30, 0.34, 0.42))
    fill(CGPath(ellipseIn: rect(498, 356, 518, 376), transform: nil), rgb(0.03, 0.04, 0.06))
    fill(CGPath(ellipseIn: rect(502, 359, 509, 366), transform: nil), rgb(0.75, 0.85, 1, 0.9))
    // 녹화 중 표시등
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 14 * s, color: rgb(1, 0.15, 0.15, 1))
    fill(CGPath(ellipseIn: rect(532, 359, 546, 373), transform: nil), rgb(1, 0.22, 0.22))
    ctx.restoreGState()

    // ---------- 차체 ----------
    // 그릴 없는 매끈한 코, 펜더가 보닛보다 살짝 솟은 모양
    let body = CGMutablePath()
    body.move(to: p(512, 778))
    body.addCurve(to: p(206, 742), control1: p(360, 780), control2: p(250, 768))
    body.addCurve(to: p(190, 600), control1: p(190, 712), control2: p(186, 650))
    body.addCurve(to: p(250, 486), control1: p(194, 540), control2: p(212, 500))
    body.addCurve(to: p(512, 512), control1: p(330, 470), control2: p(430, 508))
    body.addCurve(to: p(774, 486), control1: p(594, 508), control2: p(694, 470))
    body.addCurve(to: p(834, 600), control1: p(812, 500), control2: p(830, 540))
    body.addCurve(to: p(818, 742), control1: p(838, 650), control2: p(834, 712))
    body.addCurve(to: p(512, 778), control1: p(774, 768), control2: p(664, 780))
    body.closeSubpath()
    fill(body, gradient([rgb(0.97, 0.22, 0.27), rgb(0.89, 0.10, 0.17), rgb(0.60, 0.03, 0.08), rgb(0.36, 0.01, 0.04)],
                        [0, 0.28, 0.72, 1]), from: 480, to: 780)
    // 보닛 위 반사광
    let hoodHi = CGMutablePath()
    hoodHi.move(to: p(262, 500))
    hoodHi.addCurve(to: p(512, 528), control1: p(340, 488), control2: p(430, 524))
    hoodHi.addCurve(to: p(762, 500), control1: p(594, 524), control2: p(684, 488))
    hoodHi.addCurve(to: p(512, 560), control1: p(690, 530), control2: p(600, 560))
    hoodHi.addCurve(to: p(262, 500), control1: p(424, 560), control2: p(334, 530))
    fill(hoodHi, rgb(1, 1, 1, 0.16))

    // ---------- 헤드램프: 바깥이 높고 안쪽으로 가늘게 쓸려 내려간 눈매 ----------
    let lamp = CGMutablePath()
    lamp.move(to: p(222, 566))
    lamp.addCurve(to: p(408, 604), control1: p(290, 560), control2: p(370, 582))
    lamp.addCurve(to: p(396, 622), control1: p(414, 610), control2: p(408, 620))
    lamp.addCurve(to: p(232, 608), control1: p(330, 624), control2: p(270, 622))
    lamp.addCurve(to: p(222, 566), control1: p(214, 600), control2: p(210, 576))
    lamp.closeSubpath()
    // 주간주행등: 램프 윗선을 따라 흐르는 밝은 띠
    let drl = CGMutablePath()
    drl.move(to: p(236, 578))
    drl.addCurve(to: p(394, 608), control1: p(292, 574), control2: p(350, 590))
    for (l, d) in [(lamp as CGPath, drl as CGPath), (mirrored(lamp), mirrored(drl))] {
        fill(l, rgb(0.05, 0.05, 0.07))
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 22 * s, color: rgb(0.75, 0.88, 1, 0.9))
        ctx.addPath(d)
        ctx.setStrokeColor(rgb(0.93, 0.97, 1))
        ctx.setLineWidth(max(1, 12 * s)); ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // ---------- 범퍼 아래쪽 공기 흡입구 ----------
    // 웃는 입처럼 보이지 않게 넓고 납작한 일자 틈으로
    let intake = CGMutablePath()
    intake.move(to: p(352, 718))
    intake.addCurve(to: p(672, 718), control1: p(450, 712), control2: p(574, 712))
    intake.addCurve(to: p(658, 738), control1: p(682, 724), control2: p(676, 736))
    intake.addCurve(to: p(366, 738), control1: p(560, 744), control2: p(464, 744))
    intake.addCurve(to: p(352, 718), control1: p(348, 736), control2: p(342, 724))
    fill(intake, rgb(0.04, 0.04, 0.05, 0.9))
    // 범퍼 가운데를 가로지르는 은은한 접힘선
    let crease = CGMutablePath()
    crease.move(to: p(250, 660))
    crease.addCurve(to: p(774, 660), control1: p(400, 680), control2: p(624, 680))
    ctx.addPath(crease); ctx.setStrokeColor(rgb(0, 0, 0, 0.18))
    ctx.setLineWidth(5 * s); ctx.strokePath()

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
