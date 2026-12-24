import SwiftUI

/// "Who is who?" — shown before analyzing whenever the sides could not be
/// established from the text alone.
///
/// This is the honest answer to the hardest problem iOS poses for this app.
/// Android read the chat app's own view tree and knew which bubbles were
/// right-aligned; a pasted transcript or a screenshot does not carry that. So
/// rather than guessing and quietly analyzing the wrong "对方", the app asks
/// once — and can remember the answer as a contact, so the next conversation
/// with the same person does not ask again.
struct SpeakerConfirmView: View {

    let parsed: ParsedChat
    var onConfirm: (ChatSnapshot) -> Void

    @Environment(\.dismiss) private var dismiss
    /// Remembering which nickname is "me" saves the picker on the next paste.
    @EnvironmentObject private var prefs: Prefs

    @State private var title: String
    @State private var mapping: [String: Role] = [:]
    @State private var rememberAsContact = true

    /// Key for the per-message rows used when the text carries no names.
    private static func rowKey(_ index: Int) -> String { "row-\(index)" }

    enum Role: String, CaseIterable, Identifiable {
        case me, other, ignore
        var id: String { rawValue }
        var label: String {
            switch self {
            case .me: return "我"
            case .other: return "对方"
            case .ignore: return "忽略"
            }
        }
    }

    init(parsed: ParsedChat, onConfirm: @escaping (ChatSnapshot) -> Void) {
        self.parsed = parsed
        self.onConfirm = onConfirm
        _title = State(initialValue: parsed.title ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("会话名称（可选）", text: $title)
                } header: {
                    Text("这是跟谁的对话")
                } footer: {
                    Text("填了名字才能匹配到知识库里的联系人和笔记。")
                }

                Section {
                    if parsed.speakers.isEmpty {
                        // No names in the text: let the user set each message's
                        // side individually. "Whole blob" was useless for a
                        // pasted screenshot transcript, which mixes both sides.
                        ForEach(Array(parsed.items.enumerated()), id: \.offset) { index, item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.text.replacingOccurrences(of: "\n", with: " "))
                                    .font(.subheadline)
                                    .lineLimit(2)
                                Picker("", selection: rowBinding(index)) {
                                    ForEach(Role.allCases) { r in Text(r.label).tag(r) }
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        ForEach(parsed.speakers, id: \.self) { speaker in
                            HStack {
                                Text(speaker)
                                    .font(.body)
                                    .lineLimit(1)
                                Spacer()
                                Picker("", selection: binding(for: speaker)) {
                                    ForEach(Role.allCases) { r in Text(r.label).tag(r) }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 168)
                            }
                        }
                    }
                } header: {
                    Text("谁说的话")
                } footer: {
                    if parsed.speakers.isEmpty {
                        Text("这段文字里没有发言人名字，请逐条选择是谁说的。\n如果是从截图里复制的文字，更推荐「导入 → 从相册选截图」——只有原图才带左右位置，能自动分边。")
                    } else {
                        Text("分错了判断会完全跑偏——Jev 是站在「我」的角度读「对方」的话。")
                    }
                }

                if !parsed.speakers.isEmpty {
                    Section {
                        Toggle("存为知识库联系人", isOn: $rememberAsContact)
                    } footer: {
                        Text("把会话名字记下来，下次同一个人可以直接匹配到关系和笔记。")
                    }
                }

                if let note = shapeNote {
                    Section {
                        Label(note, systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    preview
                } header: {
                    Text("确认后的对话")
                }
            }
            .navigationTitle("确认对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("分析") { confirm() }
                        .disabled(buildMessages().isEmpty)
                }
            }
            .onAppear(perform: seedDefaults)
        }
    }

    private var shapeNote: String? {
        switch parsed.shape {
        case .bareLines:
            return "没找到发言人名字，已按整段处理。"
        case .labeled, .wechatExport, .nameTimeContent:
            if parsed.droppedLines > 0 {
                return "有 \(parsed.droppedLines) 行没能归到任何人名下，已跳过。"
            }
            return nil
        case .empty:
            return nil
        }
    }

    private var preview: some View {
        let msgs = buildMessages()
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(msgs.suffix(8).enumerated()), id: \.offset) { _, m in
                HStack(alignment: .top, spacing: 8) {
                    Text(m.isMe ? "我" : "对方")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(m.isMe ? Color.accentColor : .secondary)
                        .frame(width: 30, alignment: .leading)
                    Text(m.text)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
            if msgs.isEmpty {
                Text("没有内容会被分析。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - State

    private func binding(for speaker: String) -> Binding<Role> {
        Binding(get: { mapping[speaker] ?? .other },
                set: { mapping[speaker] = $0 })
    }

    private func rowBinding(_ index: Int) -> Binding<Role> {
        let key = Self.rowKey(index)
        return Binding(get: { mapping[key] ?? .other },
                       set: { mapping[key] = $0 })
    }

    /// Pre-fill from what the parser already worked out, so the common case is
    /// a glance and one tap on 分析.
    private func seedDefaults() {
        guard mapping.isEmpty else { return }
        var m: [String: Role] = [:]
        if parsed.speakers.isEmpty {
            for (index, item) in parsed.items.enumerated() {
                m[Self.rowKey(index)] = item.side == "me" ? .me : .other
            }
        } else {
            for speaker in parsed.speakers {
                let side = parsed.items.first { $0.speaker == speaker }?.side ?? "other"
                m[speaker] = side == "me" ? .me : .other
            }
        }
        mapping = m
    }

    // MARK: - Output

    /// Apply the user's role choices to the parsed items.
    private func buildMessages() -> [Msg] {
        if parsed.speakers.isEmpty {
            return parsed.items.enumerated().compactMap { index, item in
                guard let role = mapping[Self.rowKey(index)], role != .ignore else { return nil }
                return Msg(side: role == .me ? "me" : "other", text: item.text)
            }
        }
        return parsed.items.compactMap { item in
            guard let speaker = item.speaker, let role = mapping[speaker], role != .ignore else {
                return nil
            }
            return Msg(side: role == .me ? "me" : "other", text: item.text)
        }
    }

    private func confirm() {
        let messages = buildMessages()
        guard !messages.isEmpty else { return }
        let cleanTitle = KbStore.displayName(title)
        var note: String?
        if parsed.shape == .bareLines {
            note = "这段文字没有发言人名字，我/对方是按你刚才的选择分的"
        }
        onConfirm(ChatSnapshot(
            title: cleanTitle.isEmpty ? nil : cleanTitle,
            messages: messages,
            note: note
        ))

        // Save the nicknames the user just marked as "me". Without this the
        // same person has to be re-picked after every copy-and-paste.
        let meNames = mapping.filter { $0.value == .me && !$0.key.hasPrefix("row-") }.map(\.key)
        if !meNames.isEmpty {
            var names = prefs.myNames
            for name in meNames where !names.contains(name) { names.append(name) }
            if names != prefs.myNames { prefs.myNames = names }
        }

        if rememberAsContact, !cleanTitle.isEmpty {
            _ = KbStore.shared.saveOrMergeContact(title: cleanTitle)
        }
    }
}
