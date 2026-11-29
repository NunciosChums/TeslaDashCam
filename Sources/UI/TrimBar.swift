// 시간 막대. 아이폰 사진첩의 동영상 자르기처럼 필름 띠 위에 노란 테두리를 두르고,
// 양쪽 손잡이를 끌어 자를 구간을 정한다. 손잡이가 아닌 곳을 끌면 재생 위치를 옮긴다.

import AppKit
import SwiftUI

struct TrimBar: View {
    @ObservedObject var model: PlayerModel
    let comp: Composition

    private enum Grip { case start, end, playhead }

    /// 지금 끄는 것. 끄는 동안만 값이 있다.
    @Local private var grip: Grip?
    /// 손잡이를 잡은 자리와 구간 끝의 거리. 잡는 순간 손잡이가 튀지 않게 한다.
    @Local private var grabOffset: CGFloat = 0

    private static let height: CGFloat = 50
    /// 손잡이 너비
    private static let handle: CGFloat = 14
    /// 위아래 노란 테두리 두께
    private static let border: CGFloat = 3
    private static let yellow = Color(red: 1, green: 0.8, blue: 0.04)

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let H = Self.handle, B = Self.border
            let span = max(1, w - 2 * H)
            let duration = comp.timeline.duration
            let x = { (t: Double) -> CGFloat in H + (duration > 0 ? CGFloat(t / duration) * span : 0) }
            let time = { (px: CGFloat) -> Double in
                duration * Double(min(max(0, (px - H) / span), 1))
            }
            let xa = x(model.rangeA), xb = x(model.rangeB)
            let stripH = h - 2 * B

            ZStack(alignment: .topLeading) {
                filmstrip(width: span, height: stripH)
                    .offset(x: H, y: B)

                // 구간 밖은 어둡게
                Rectangle().fill(.black.opacity(0.55))
                    .frame(width: max(0, xa - H), height: stripH)
                    .offset(x: H, y: B)
                Rectangle().fill(.black.opacity(0.55))
                    .frame(width: max(0, w - H - xb), height: stripH)
                    .offset(x: xb, y: B)

                // 영상이 끊겨 빈 시간을 건너뛴 자리. 이어 붙인 클립에서 폴더 사이가 비어 있을 때 생긴다.
                ForEach(comp.timeline.breaks(), id: \.self) { t in
                    // 저장 시각(빨간 줄)과 겹치기 쉬워서 그보다 넓게 그린다
                    Rectangle().fill(.black)
                        .frame(width: 8, height: stripH)
                        .overlay(Rectangle().fill(.white.opacity(0.85)).frame(width: 1).offset(x: -2.5))
                        .overlay(Rectangle().fill(.white.opacity(0.85)).frame(width: 1).offset(x: 2.5))
                        .offset(x: x(t) - 4, y: B)
                }

                ForEach(model.eventMarks.indices, id: \.self) { i in
                    Rectangle().fill(.red)
                        .frame(width: 2, height: stripH)
                        .offset(x: x(model.eventMarks[i].time) - 1, y: B)
                }

                TrimFrame(left: xa, right: xb, handle: H, border: B)
                    .fill(Self.yellow, style: FillStyle(eoFill: true))
                    // 재생 머리가 위아래로 삐져나와 ZStack 이 커지므로 테두리 높이는 못박는다
                    .frame(width: w, height: h)
                    .shadow(color: .black.opacity(0.3), radius: 1.5)
                chevron("chevron.compact.left").position(x: xa - H / 2, y: h / 2)
                chevron("chevron.compact.right").position(x: xb + H / 2, y: h / 2)

                // 손잡이를 끄는 동안은 재생 머리가 손잡이와 겹치므로 감춘다
                if grip != .start && grip != .end {
                    RoundedRectangle(cornerRadius: 1.5).fill(.white)
                        .frame(width: 3, height: h + 8)
                        .shadow(color: .black.opacity(0.6), radius: 1.5)
                        .offset(x: x(model.position) - 1.5, y: -4)
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if grip == nil {
                        let g = hit(v.startLocation.x, xa: xa, xb: xb)
                        grip = g
                        grabOffset = g == .start ? v.startLocation.x - xa
                                   : g == .end ? v.startLocation.x - xb : 0
                        if g != .playhead { model.pause() }
                        model.isScrubbing = true
                    }
                    let t = time(v.location.x - grabOffset)
                    switch grip {
                    case .start: model.trimStart(to: t)
                    case .end: model.trimEnd(to: t)
                    default: Task { await model.seek(to: t) }
                    }
                }
                .onEnded { _ in
                    grip = nil
                    grabOffset = 0
                    model.isScrubbing = false
                })
            .onContinuousHover { phase in
                if case .active(let p) = phase, hit(p.x, xa: xa, xb: xb) != .playhead {
                    NSCursor.resizeLeftRight.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
        }
        .frame(height: Self.height)
        .padding(.vertical, 4)
    }

    /// 누른 자리가 어느 손잡이인가. 구간이 아주 짧아 두 손잡이가 붙어 있으면 가까운 쪽.
    private func hit(_ px: CGFloat, xa: CGFloat, xb: CGFloat) -> Grip {
        let H = Self.handle, slop: CGFloat = 5
        let onStart = px >= xa - H - slop && px <= xa + slop
        let onEnd = px >= xb - slop && px <= xb + H + slop
        switch (onStart, onEnd) {
        case (true, true): return abs(px - (xa - H / 2)) <= abs(px - (xb + H / 2)) ? .start : .end
        case (true, false): return .start
        case (false, true): return .end
        default: return .playhead
        }
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .heavy))
            .foregroundStyle(.black.opacity(0.65))
            .allowsHitTesting(false)
    }

    /// 칸 너비는 영상 비율을 따르고, 칸마다 그 칸 가운데 시각에 가장 가까운 프레임을 깐다.
    private func filmstrip(width: CGFloat, height: CGFloat) -> some View {
        let aspect = comp.size.height > 0 ? comp.size.width / comp.size.height : 1.5
        let tileW = max(8, height * aspect)
        let tiles = max(1, Int((width / tileW).rounded(.up)))
        let frames = model.filmstrip
        return HStack(spacing: 0) {
            ForEach(0..<tiles, id: \.self) { j in
                let center = (CGFloat(j) + 0.5) * tileW / width
                let i = min(frames.count - 1, max(0, Int(center * CGFloat(frames.count))))
                ZStack {
                    Rectangle().fill(Color(white: 0.18))
                    if frames.indices.contains(i), let image = frames[i] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .frame(width: tileW, height: height)
                .clipped()
            }
        }
        .frame(width: width, height: height, alignment: .leading)
        .clipped()
    }
}

/// 노란 테두리: 손잡이까지 덮는 바깥 둥근 사각형에서 구간 안쪽을 도려낸 모양.
private struct TrimFrame: Shape {
    var left: CGFloat
    var right: CGFloat
    var handle: CGFloat
    var border: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let outer = CGRect(x: left - handle, y: 0, width: right - left + 2 * handle, height: rect.height)
        p.addRoundedRect(in: outer, cornerSize: CGSize(width: 6, height: 6))
        let inner = CGRect(x: left, y: border, width: max(0, right - left), height: rect.height - 2 * border)
        p.addRoundedRect(in: inner, cornerSize: CGSize(width: 2, height: 2))
        return p
    }
}
