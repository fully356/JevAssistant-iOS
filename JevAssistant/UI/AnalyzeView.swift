import SwiftUI
import PhotosUI

/// The main screen: bring a conversation in, see Jev's read of it.
///
/// Input is deliberately explicit. On Android the app watched the screen and
/// analysed on its own; iOS gives no such hook, so instead the user shares,
/// copies, or screenshots — and this screen is where that lands.
struct AnalyzeView: View {

    @EnvironmentObject private var prefs: Prefs
    @EnvironmentObject private var engine: AnalysisEngine
    @ObservedObject private var watcher = PendingShareWatcher.shared

    @State private var showInputSheet = false
    @State private var showPasteSheet = false
    @State private var showSettingsHint = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showSpeakerConfirm = false
    @State private var pendingParsed: ParsedChat?
    @State private var importError: String?
    /// The raw text that was read, kept so the source card can show exactly
    /// what arrived — the difference between "parsed N messages" and "the
    /// clipboard had M lines" is only diagnosable from the original.
    @State private var rawText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !prefs.hasKey { setupBanner }
                    sourceCard
                    if engine.isRunning { runningCard }
                    if let err = engine.errorText { errorCard(err) }
                    if let analysis = engine.current, !engine.isRunning {
                        ResultView(analysis: analysis, snapshot: engine.snapshot)
                    }
                    if engine.current == nil && !engine.isRunning && prefs.hasKey {
                        howItWorksCard
                    }
                }
                .padding(16)
            }
            .background(Theme.pageBackground)
            .navigationTitle("分析")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if engine.hasContent {
                        Button {
                            clearContent()
                        } label: {
                            Label("清空", systemImage: "trash")
                        }
                        .disabled(engine.isRunning)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showInputSheet = true
                    } label: {
                        Label("导入", systemImage: "square.and.arrow.down")
                    }
                    .disabled(engine.isRunning)
                }
            }
            .sheet(isPresented: $showInputSheet) { inputSheet }
            .sheet(isPresented: $showPasteSheet) {
                PasteSheet { text in
                    showPasteSheet = false
                    handleText(text, source: .screenshot)
                }
            }
            .sheet(isPresented: $showSpeakerConfirm) {
                if let parsed = pendingParsed {
                    SpeakerConfirmView(parsed: parsed) { confirmed in
                        showSpeakerConfirm = false
                        engine.analyze(confirmed, force: true)
                    }
                }
            }
            .onChange(of: watcher.incomingText) { _, new in
                guard let new, !new.isEmpty else { return }
                watcher.clear()
                handleText(new, source: watcher.source)
            }
            .onChange(of: watcher.incomingImage) { _, new in
                guard let new else { return }
                watcher.clear()
                handleImageData(new)
            }
            // A Shortcut (Back Tap → 截屏 → 分析截图) can launch the app and hand
            // the image over before this view exists. `onChange` never fires for
            // a value that was already set, so drain whatever is waiting here.
            .onAppear(perform: drainPending)
            .onChange(of: engine.isRunning) { _, running in
                if !running { drainPending() }
            }
            .onChange(of: photoItem) { _, new in
                guard let new else { return }
                Task { await loadPhoto(new) }
            }
            .alert("导入失败", isPresented: .constant(importError != nil)) {
                Button("好") { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .onChange(of: watcher.handoffProblem) { _, problem in
                guard let problem else { return }
                watcher.clearHandoffProblem()
                importError = problem
            }
        }
    }

    // MARK: - Cards

    private var setupBanner: some View {
        Card(title: "还差一步", systemImage: "key", accent: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                Text("填一把 API Key 就能开始。")
                    .font(.subheadline.weight(.medium))
                Text("判断和回复默认都走 OpenRouter，在「设置 → 判断接口」填一把 Key，回复接口留空会自动沿用。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("密钥只存在这台手机的钥匙串里，不经过任何中间服务器。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sourceCard: some View {
        Card(title: "当前对话", systemImage: "bubble.left.and.bubble.right") {
            if let snap = engine.snapshot, !snap.messages.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(snap.title ?? "未命名会话")
                            .font(.headline)
                        Spacer()
                        Pill(text: "\(snap.messages.count) 条")
                    }
                    if let note = snap.note {
                        Label(note, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    // Every recognised message, so the list matches the count in
                    // the corner and the user can see exactly what was read.
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(snap.messages.enumerated()), id: \.offset) { _, m in
                            HStack(alignment: .top, spacing: 6) {
                                Text(m.isMe ? "我" : "对方")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(m.isMe ? Color.accentColor : .secondary)
                                    .frame(width: 28, alignment: .leading)
                                Text(m.text)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 2)

                    if let raw = rawText {
                        rawPreview(raw)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("还没有内容。从聊天软件里分享一段对话过来。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        showInputSheet = true
                    } label: {
                        Label("导入对话", systemImage: "plus.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        }
    }

    /// The original clipboard text, behind a disclosure so it is one tap away
    /// when something parsed wrong but stays out of the way the rest of the time.
    private func rawPreview(_ raw: String) -> some View {
        let lineCount = raw.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .count
        return DisclosureGroup {
            Text(raw)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("原文（\(lineCount) 行）")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var runningCard: some View {
        Card {
            HStack(spacing: 12) {
                ProgressView()
                Text(engine.progress.isEmpty ? "正在分析…" : engine.progress)
                    .font(.subheadline)
                Spacer()
                Button("取消") { engine.cancel() }
                    .font(.subheadline)
            }
        }
    }

    private func errorCard(_ text: String) -> some View {
        Card(title: "出错了", systemImage: "exclamationmark.triangle", accent: .red) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var howItWorksCard: some View {
        Card(title: "怎么用", systemImage: "questionmark.circle") {
            VStack(alignment: .leading, spacing: 12) {
                step(1, "在微信 / QQ / 短信里选中要分析的对话",
                     "长按消息 → 多选 → 分享 → 选「Jev 分析」。")
                step(2, "或者直接复制那段对话",
                     "切回这个 App 就会自动认出来。")
                step(3, "也可以截图",
                     "点右上角导入 → 相册选图，本机离线识别，图片不上传。")
                Divider()
                Label("Jev 只把回复填进输入框或复制到剪贴板，永远不替你发送。",
                      systemImage: "hand.raised")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func step(_ n: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.15))
                .foregroundStyle(Color.accentColor)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Input sheet

    private var inputSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showInputSheet = false
                        showPasteSheet = true
                    } label: {
                        Label("粘贴对话文本", systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("文本")
                } footer: {
                    Text("从聊天软件复制一段对话粘进来。能认出「昵称: 内容」和微信导出的时间戳格式。")
                }

                Section {
                    PhotosPicker(selection: $photoItem, matching: .screenshots) {
                        Label("从相册选截图", systemImage: "photo.on.rectangle")
                    }
                } header: {
                    Text("截图")
                } footer: {
                    Text("用本机离线识别，图片不会上传到任何地方。")
                }

                Section {
                    Button {
                        showInputSheet = false
                        if let s = PasteboardText.joined(), !s.isEmpty {
                            handleText(s, source: .clipboard)
                        } else {
                            importError = "剪贴板里没有文字。"
                        }
                    } label: {
                        Label("读取剪贴板", systemImage: "doc.text.magnifyingglass")
                    }
                } footer: {
                    Text("系统会弹一次「允许粘贴」的提示，那是 iOS 的机制，不是这个 App 在偷偷读。")
                }
            }
            .navigationTitle("导入对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showInputSheet = false }
                }
            }
        }
    }

    // MARK: - Handling

    /// Wipe the panel back to the empty state.
    ///
    /// The watcher is cleared too, so a payload that arrived but was never
    /// handled does not reappear the moment the view rebuilds.
    private func clearContent() {
        engine.clear()
        watcher.clear()
        watcher.clearHandoffProblem()
        pendingParsed = nil
        importError = nil
        rawText = nil
    }

    /// Take whatever the watcher is holding, if anything, and start on it.
    private func drainPending() {
        guard !engine.isRunning else { return }
        let source = watcher.source
        if let text = watcher.incomingText, !text.isEmpty {
            watcher.clear()
            handleText(text, source: source)
        } else if let image = watcher.incomingImage {
            watcher.clear()
            handleImageData(image)
        }
    }

    private func handleText(_ text: String, source: PendingShareWatcher.Source) {
        rawText = text
        // Contacts make "对方" known: in a two-speaker transcript the other
        // name can then be recognized as ours without asking. Names and
        // aliases are both tried by the parser.
        let contactNames = KbStore.shared.contacts()
            .flatMap { [$0.name] + $0.aliases }
        let parsed = ChatTextParser.parse(text, myNames: prefs.myNames, otherNames: contactNames)
        guard !parsed.messages.isEmpty else {
            // Show what actually arrived. "Couldn't read it" on its own is not
            // actionable — the difference between an empty payload and a
            // format the parser does not know is only visible in the text.
            importError = """
            收到了 \(text.count) 个字，但没解析出对话。

            开头是这样：
            ──────────
            \(text.prefix(300))
            ──────────
            """
            return
        }
        var enriched = parsed
        if enriched.title == nil { enriched.title = ChatTextParser.guessTitle(from: text) }

        // Bare lines carry no speaker information at all — always ask. Labeled
        // text only asks when the mapping is actually ambiguous (no line was
        // recognized as ours), because otherwise the guess is well-founded.
        let hasMe = enriched.messages.contains { $0.side == "me" }
        if parsed.shape == .bareLines || (!hasMe && parsed.speakers.count > 1) {
            pendingParsed = enriched
            showSpeakerConfirm = true
        } else {
            engine.analyze(Self.snapshot(from: enriched), force: true)
        }
    }

    /// Convert a parser result into the snapshot the engine consumes. The
    /// parser's own shape is not carried over — by this point the sides have
    /// been settled, so there is no caveat left to show.
    private static func snapshot(from parsed: ParsedChat) -> ChatSnapshot {
        ChatSnapshot(title: parsed.title, messages: parsed.messages, note: nil)
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                importError = "读不出这张图。"
                return
            }
            let snap = try await ScreenshotOCR.snapshot(from: image, hintTitle: nil)
            guard !snap.messages.isEmpty else {
                importError = "这张截图里没识别到文字。"
                return
            }
            let hasMe = snap.messages.contains { $0.side == "me" }
            if hasMe {
                engine.analyze(snap, force: true)
            } else {
                // OCR could not tell sides apart — confirm before analyzing.
                pendingParsed = Self.bareParsed(from: snap)
                showSpeakerConfirm = true
            }
        } catch {
            importError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Wrap a snapshot whose sides are unknown as a "confirm me" payload.
    private static func bareParsed(from snap: ChatSnapshot) -> ParsedChat {
        ParsedChat(
            title: snap.title,
            items: snap.messages.map { ParsedItem(speaker: nil, side: $0.side, text: $0.text) },
            speakers: [],
            shape: .bareLines
        )
    }

    private func handleImageData(_ data: Data) {
        guard let image = UIImage(data: data) else {
            importError = "分享过来的图片读不出来。"
            return
        }
        Task {
            do {
                let snap = try await ScreenshotOCR.snapshot(from: image, hintTitle: nil)
                guard !snap.messages.isEmpty else {
                    importError = "这张截图里没识别到文字。"
                    return
                }
                if snap.messages.contains(where: { $0.side == "me" }) {
                    engine.analyze(snap, force: true)
                } else {
                    pendingParsed = Self.bareParsed(from: snap)
                    showSpeakerConfirm = true
                }
            } catch {
                importError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// A plain text-entry sheet for pasting a transcript.
private struct PasteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var onCommit: (String) -> Void

    var body: some View {
        NavigationStack {
            VStack {
                TextEditor(text: $text)
                    .font(.body)
                    .padding(8)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("把对话粘在这里…")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 16)
                                .padding(.leading, 12)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(.separator), lineWidth: 0.5)
                    }
                    .padding(16)
            }
            .background(Theme.pageBackground)
            .navigationTitle("粘贴对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("分析") { onCommit(text) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
