// 오른쪽 패널: 오버레이 설정, 자를 구간, 저장, 신고 정보.

import AppKit
import SwiftUI

struct SidePanel: View {
    @ObservedObject var model: PlayerModel
    @Local private var showsSizes = false

    private let violations = ["신호위반", "중앙선 침범", "방향지시등 미점등", "진로변경 위반", "끼어들기",
                              "꼬리물기", "지정차로 위반", "보행자 보호 위반", "난폭·보복운전"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                overlaySection
                trimSection
                addressSection
                violationSection
                plateSection
                exportSection
                reportSection
            }
            .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: 오버레이

    private var overlaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("영상에 입힐 것")
            FlowChips {
                ForEach(OverlayOptions.Toggle.allCases) { toggle in
                    Toggle(toggle.label, isOn: Binding(get: { model.options[toggle] },
                                                       set: { model.options[toggle] = $0 }))
                        .toggleStyle(.button)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        // 주행 정보 패널이 속도를 같이 보여 주므로 그동안은 따로 켤 일이 없다
                        .disabled(toggle == .speed && model.options.drive)
                        .help(toggle.help)
                }
            }
            DisclosureGroup("크기", isExpanded: $showsSizes) {
                VStack(spacing: 4) {
                    ForEach(OverlayOptions.Scale.allCases) { scale in
                        HStack {
                            Text(scale.label).frame(width: 46, alignment: .leading)
                            Slider(value: Binding(get: { model.options[scale] },
                                                  set: { model.options[scale] = $0 }),
                                   in: 0.6...2, step: 0.1)
                            Text("\(Int(model.options[scale] * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    HStack {
                        Spacer()
                        Button("기본값") {
                            model.options.textScale = 1
                            model.options.driveScale = 1
                            model.options.mapScale = 1
                            model.options.plateScale = 1
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.top, 4)
            }
            .font(.callout)
        }
    }

    // MARK: 자르기

    private var trimSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("자를 구간")
            HStack(spacing: 6) {
                Button("시작 지점") { model.markStart() }.help("I")
                Button("끝 지점") { model.markEnd() }.help("O")
                Spacer()
            }
            HStack(spacing: 6) {
                Button("앞뒤 10초") { model.rangeAround(10) }
                Button("앞뒤 30초") { model.rangeAround(30) }
                if model.eventTime != nil {
                    Button("이벤트 구간") { model.eventRange() }
                }
                Spacer()
            }
        }
        .controlSize(.small)
    }

    // MARK: 주소

    private var addressSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel("주소")
                Spacer()
                if model.typedAddress != nil {
                    Button("자동으로") { model.addressOverride = "" }
                        .buttonStyle(.link)
                        .font(.caption)
                } else if let found = model.detectedAddress {
                    Button("찾은 주소 넣고 고치기") { model.addressOverride = found }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            TextField(model.detectedAddress ?? "주소를 찾지 못했습니다", text: $model.addressOverride)
                .textFieldStyle(.roundedBorder)
            Text(model.typedAddress == nil
                 ? "애플 지도에서 찾은 주소입니다. 고치려면 적어 넣으세요."
                 : "직접 적은 주소를 영상과 신고 정보에 씁니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 위반 내용

    private var violationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("위반 내용")
            HStack(spacing: 6) {
                TextField("영상에 표시됩니다", text: $model.note)
                    .textFieldStyle(.roundedBorder)
                Menu {
                    ForEach(violations, id: \.self) { v in
                        Button(v) { model.note = v }
                    }
                    Divider()
                    Button("지우기") { model.note = "" }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    // MARK: 앞차 번호판

    private var plateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("앞차 번호판")
            HStack(spacing: 6) {
                Button(model.plateProgress != nil ? "취소"
                       : model.selectingPlate ? "선택 그만두기"
                       : model.plate != nil ? "다른 번호판 선택" : "차량 번호 읽기") {
                    model.togglePlateSelection()
                }
                if model.plate != nil {
                    Button("지우기") { model.clearPlate() }
                }
                Spacer()
            }
            .controlSize(.small)

            if model.plate != nil {
                HStack(spacing: 6) {
                    TextField("차량 번호", text: $model.plateText)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospacedDigit())
                    CopyButton(value: model.plateText.trimmingCharacters(in: .whitespaces))
                        .controlSize(.small)
                        .disabled(model.plateText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let progress = model.plateProgress {
                ProgressView(value: progress)
            }
            if !model.plateNote.isEmpty {
                Text(model.plateNote)
                    .font(.caption)
                    .foregroundStyle(model.selectingPlate ? AnyShapeStyle(Color.accentColor)
                                                          : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let crop = model.plate?.crop {
                Image(nsImage: crop)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            }
        }
    }

    // MARK: 저장

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("저장")
            Picker("", selection: $model.mode) {
                ForEach(ExportMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(alignment: .top) {
                Stat("구간", "\(Int(model.rangeLength.rounded()))초")
                Stat("예상 크기", model.plan.estimatedText)
                if model.plan.reencodes {
                    Stat("화질", "자동")
                }
            }

            if let warning = model.plan.warningText {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if model.mode == .original {
                Text("압축된 프레임을 그대로 옮깁니다 — 화질이 전혀 떨어지지 않고 거의 즉시 끝납니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("장면에 맞춰 압축합니다 — 움직임과 잔무늬가 적을수록 작아집니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let progress = model.exportProgress {
                HStack(spacing: 8) {
                    ProgressView(value: progress)
                    Button("취소") { model.cancelExport() }.controlSize(.small)
                }
            }
            if let status = model.status {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(status.text)
                        .font(.caption)
                        .foregroundStyle(color(for: status.kind))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if status.kind != .error {
                        Button("보기") { model.revealSaved() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }

            HStack {
                Button("영상 저장") { model.saveVideo() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isExporting || model.comp == nil)
                Button("정지 화면") { model.saveStill() }
                    .disabled(model.isExporting || model.comp == nil)
            }
        }
    }

    private func color(for kind: PlayerModel.Status.Kind) -> Color {
        switch kind {
        case .normal: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }

    // MARK: 신고 정보

    private var reportSection: some View {
        let report = model.report
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("신고 정보")
            VStack(spacing: 6) {
                ReportRow(key: "발생 일시", value: report.time, mono: true)
                ReportRow(key: "위치", value: report.place)
                ReportRow(key: "좌표", value: report.coordinate, mono: true,
                          openIn: model.openableMaps) { model.open(in: $0) }
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - 조각들

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

private struct Stat: View {
    let key: String
    let value: String
    init(_ key: String, _ value: String) { (self.key, self.value) = (key, value) }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(key).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReportRow: View {
    let key: String
    let value: String
    var mono = false
    /// "열기…" 메뉴에 들어갈 지도들
    var openIn: [PlayerModel.MapTarget] = []
    var open: (PlayerModel.MapTarget) -> Void = { _ in }

    private var copyable: Bool {
        !value.isEmpty && value != "—" && !value.hasSuffix("중…") && value != "가져오지 못함"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            Text(value)
                .font(mono ? .callout.monospacedDigit() : .callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !openIn.isEmpty {
                Menu("열기…") {
                    ForEach(openIn) { target in
                        Button(target.rawValue) { open(target) }
                    }
                }
                .menuStyle(.borderlessButton)
                .controlSize(.mini)
                .fixedSize()
            }
            CopyButton(value: value)
                .controlSize(.mini)
                .disabled(!copyable)
        }
    }
}

/// 누르면 글을 클립보드에 넣고 잠깐 "복사됨" 으로 바뀌는 단추.
private struct CopyButton: View {
    let value: String
    @Local private var copied = false

    var body: some View {
        Button(copied ? "복사됨" : "복사") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        }
    }
}

/// 단추들을 늘어놓다가 줄이 모자라면 다음 줄로 넘긴다.
private struct FlowChips<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { FlowLayout(spacing: 5) { content } }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = lay(out: subviews, in: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map { $0.width }.max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in lay(out: subviews, in: bounds.width) {
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                                           proposal: ProposedViewSize(item.size))
            }
        }
    }

    private struct Row {
        var y: CGFloat = 0
        var height: CGFloat = 0
        var width: CGFloat = 0
        var items: [(index: Int, x: CGFloat, size: CGSize)] = []
    }

    private func lay(out subviews: Subviews, in width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        var x: CGFloat = 0
        for (i, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                row.width = x - spacing
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
                x = 0
            }
            row.items.append((i, x, size))
            row.height = max(row.height, size.height)
            x += size.width + spacing
        }
        if !row.items.isEmpty {
            row.width = x - spacing
            rows.append(row)
        }
        return rows
    }
}
