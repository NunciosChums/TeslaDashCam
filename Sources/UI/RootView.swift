// 창 전체 짜임: 왼쪽에 클립 목록, 오른쪽에 플레이어.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var model: AppModel
    @Local private var dropping = false

    var body: some View {
        NavigationSplitView {
            ClipList(model: model)
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 360)
        } detail: {
            if let player = model.player {
                PlayerView(model: player)
                    .id(player.clip.id)
            } else {
                EmptyState(model: model)
            }
        }
        .navigationTitle(model.player.map { stamp($0.clip.start) } ?? "테슬라 대시캠")
        .navigationSubtitle(model.player?.clip.subtitle ?? "")
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { await model.open(await urls(from: providers)) }
            return true
        }
        .sheet(isPresented: $model.showsShortcuts) { ShortcutsView() }
    }

    private func urls(from providers: [NSItemProvider]) async -> [URL] {
        var out: [URL] = []
        for p in providers {
            guard let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) else { continue }
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                out.append(url)
            } else if let url = item as? URL {
                out.append(url)
            }
        }
        return out
    }
}

// MARK: - 클립 목록

struct ClipList: View {
    @ObservedObject var model: AppModel
    @Local private var hovered: Clip.ID?

    private var selection: Binding<Set<Clip.ID>> {
        Binding(get: { model.picked },
                set: { ids in Task { await model.pick(ids) } })
    }

    var body: some View {
        List(selection: selection) {
            if !model.notes.isEmpty {
                Section {
                    ForEach(model.notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            let clips = model.sortedClips
            ForEach(clips.indices, id: \.self) { i in
                let clip = clips[i]
                // 바로 다시 저장해 앞 폴더와 영상이 이어지면 두 줄 사이에 잇기 단추를 둔다.
                // 같은 차인지는 사람이 알기 때문에 저절로 잇지는 않는다.
                if i > 0, let pair = linkPair(clips[i - 1], clip) {
                    LinkRow { Task { await model.merge([pair.0.id, pair.1.id]) } }
                }
                ClipRow(clip: clip,
                        showsRemove: hovered == clip.id || model.selection == clip.id,
                        remove: { Task { await model.remove(clip.id) } })
                    .tag(clip.id)
                    .onHover { inside in
                        if inside { hovered = clip.id }
                        else if hovered == clip.id { hovered = nil }
                    }
            }
            if model.removedCount > 0 {
                Text("목록에서 뺀 클립 \(model.removedCount)개 — 폴더를 다시 열면 돌아옵니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: Clip.ID.self) { ids in
            if ids.count >= 2 {
                Button("\(ids.count)개 이어 보기") { Task { await model.merge(ids) } }
            }
            if ids.count == 1, let id = ids.first, model.clip(id)?.isMerged == true {
                Button("나누기") { Task { await model.split(id) } }
            }
            if !ids.isEmpty {
                Divider()
                Button(ids.count > 1 ? "목록에서 \(ids.count)개 제거" : "목록에서 제거") {
                    Task { for id in ids { await model.remove(id) } }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.picked.count >= 2 {
                HStack {
                    Text("\(model.picked.count)개 고름").foregroundStyle(.secondary)
                    Spacer()
                    Button("이어 보기") { Task { await model.merge(model.picked) } }
                        .help("고른 클립을 하나로 이어 봅니다 (⌘J). 원본 파일은 그대로 둡니다.")
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
        .overlay {
            if model.isScanning {
                ProgressView("읽는 중…").controlSize(.small)
            } else if model.library.clips.isEmpty && model.notes.isEmpty {
                ContentUnavailableView("클립 없음", systemImage: "film.stack",
                                       description: Text(model.removedCount > 0
                                                         ? "폴더를 다시 열면 돌아옵니다."
                                                         : "TeslaCam 폴더를 여세요."))
            }
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("순서", selection: $model.oldestFirst) {
                        Text("오래된 것부터").tag(true)
                        Text("최신 것부터").tag(false)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("순서", systemImage: "arrow.up.arrow.down")
                }
                .help("목록 순서")
            }
            ToolbarItem {
                Button { model.pickFolder() } label: {
                    Label("폴더 열기", systemImage: "folder")
                }
                .help("TeslaCam 폴더 열기 (⌘O)")
            }
        }
    }

    /// 목록에서 이웃한 두 클립이 영상상 이어지면 (앞, 뒤) 순으로 돌려준다.
    private func linkPair(_ a: Clip, _ b: Clip) -> (Clip, Clip)? {
        let (older, newer) = a.start < b.start ? (a, b) : (b, a)
        return continues(older, newer) ? (older, newer) : nil
    }
}

/// 이어지는 두 클립 사이의 잇기 단추
struct LinkRow: View {
    var link: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Spacer()
            Button(action: link) {
                Label("이어짐 · 잇기", systemImage: "link")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("바로 다시 저장해 앞 영상과 끊김 없이 이어집니다. 누르면 하나로 이어 봅니다.")
            Spacer()
        }
        .padding(.vertical, -2)
        .selectionDisabled()
    }
}

struct ClipRow: View {
    let clip: Clip
    var showsRemove = false
    var remove: () -> Void = {}

    private var icon: String {
        switch clip.kind {
        case .saved: return "bookmark.fill"
        case .sentry: return "eye.fill"
        case .recent: return "clock"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: clip.isMerged ? "link" : icon)
                .foregroundStyle(clip.kind == .recent ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 16)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(stamp(clip.start).prefix(16))
                    .font(.system(.body, design: .default).monospacedDigit())
                Text(clip.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                let saves = clip.events.compactMap(\.timestamp)
                if saves.count > 1 {
                    // 이어 붙인 클립: 저장한 시각을 모두
                    Text(saves.map { String(stamp($0).suffix(8)) }.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                } else if let ev = clip.event?.timestamp {
                    Text(([String(stamp(ev).suffix(8)), clip.event?.reasonLabel].compactMap { $0 }).joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 4)
            // 목록에서만 뺀다. 영상 파일은 그대로 둔다.
            Button(action: remove) {
                Image(systemName: "trash")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(showsRemove ? 1 : 0)
            .help("목록에서 제거 (영상 파일은 지우지 않습니다)")
            .padding(.top, 1)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 빈 화면

struct EmptyState: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "car.side.rear.and.exclamationmark.and.car.side.front")
                .font(.system(size: 46))
                .foregroundStyle(.tertiary)
            VStack(spacing: 6) {
                Text("TeslaCam 폴더나 영상을 여세요")
                    .font(.title3.weight(.semibold))
                Text("창 안으로 끌어다 놓아도 됩니다. 영상은 이 Mac 밖으로 나가지 않습니다.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("폴더 열기…") { model.pickFolder() }
                    .keyboardShortcut("o")
                Button("파일 열기…") { model.pickFiles() }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

// MARK: - 단축키 도움말

struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private let rows: [(String, String)] = [
        ("Space", "재생 · 정지"),
        ("← / →", "한 프레임 뒤 · 앞"),
        ("⇧← / ⇧→", "5초 뒤 · 앞"),
        ("I / O", "구간 시작 · 끝 지점"),
        ("E", "이벤트로 이동 (여럿이면 다음 것)"),
        ("⌘1 … ⌘6", "카메라 바꾸기"),
        ("⌘S", "영상 저장"),
        ("⇧⌘S", "정지 화면 저장"),
        ("⌘R", "원본을 Finder 에서 보기"),
        ("⌘J", "고른 클립 이어 보기"),
        ("⇧⌘J", "이어 본 클립 나누기"),
        ("⌘O", "폴더 열기"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("단축키").font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                ForEach(rows, id: \.0) { key, what in
                    GridRow {
                        Text(key)
                            .font(.system(.body, design: .monospaced))
                            .gridColumnAlignment(.trailing)
                        Text(what).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}
