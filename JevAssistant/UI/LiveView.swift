import SwiftUI
import ReplayKit

/// 桥接：屏幕快照 → 现有分析管线消费的 ChatSnapshot（只在主 App 编译，
/// 广播扩展和键盘不依赖 ChatModels）。
extension LiveSnapshot {
    func toChatSnapshot() -> ChatSnapshot {
        let messages = lines.suffix(14).map { Msg(side: $0.side, text: $0.text) }
        return ChatSnapshot(title: nil, messages: messages,
                            note: "来自屏幕直播 OCR：左右分边是猜的，可能把你说的话认成对方说的")
    }
}

/// 直播模式：系统广播 → 本地 OCR → App Group 快照 → 键盘或本页消费。
///
/// 广播必须在真机上由真人点系统面板启动（模拟器不支持广播扩展，iOS 26 起
/// 合成事件也不弹面板）。本页负责启动按钮、实时状态、对话预览与 OCR 自检。
struct LiveView: View {

    @EnvironmentObject private var engine: AnalysisEngine
    @State private var snapshot: LiveSnapshot?
    @State private var debugLines: [LiveLine] = []
    @State private var showingDebug = false

    /// 分析后切回「分析」tab，同时让广播扩展恢复读屏（本页在前台时它整帧跳过，
    /// 避免把本页的识别结果 UI 再 OCR 回去形成自反馈）。
    let onAnalyze: () -> Void

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            listenSection
            if let snap = snapshot, LiveStore.isFresh(snap) {
                conversationSection(snap)
            }
            selfTestSection
            privacySection
        }
        .navigationTitle("直播")
        .onAppear { LiveStore.setAppLiveVisible(true); tick() }
        .onDisappear { LiveStore.setAppLiveVisible(false) }
        .onReceive(timer) { _ in tick() }
    }

    private func tick() {
        LiveStore.setAppLiveVisible(true)
        snapshot = LiveStore.load()
    }

    private var isListening: Bool {
        guard let snap = snapshot else { return false }
        return LiveStore.isFresh(snap)
    }

    // MARK: 监听状态

    private var listenSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: isListening ? "dot.radiowaves.left.and.right" : "circle.dashed")
                    .foregroundStyle(isListening ? .green : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isListening ? "监听中" : "未在监听")
                        .font(.callout.weight(.semibold))
                    if let snap = snapshot, isListening {
                        Text(snap.frameCount == 0
                             ? "广播已启动 · 等待第一帧识别…"
                             : "已识别 \(snap.frameCount) 帧 · 内容更新于 \(snap.changedAt.formatted(date: .omitted, time: .standard))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("点下面按钮 → 选「Jev 直播」→ 开始广播")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            BroadcastPickerView()
                .frame(width: 64, height: 44)
                .frame(maxWidth: .infinity)

            Text("开始后切到微信等聊天 App，每 2 秒本地识别一次屏幕上的对话；只有你点「分析」或点键盘按钮时，识别出的文本才会发给你配置的模型。状态栏会出现系统的紫色录屏指示，停止可到控制中心。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("屏幕监听")
        }
    }

    // MARK: 实时对话

    private func conversationSection(_ snap: LiveSnapshot) -> some View {
        Section {
            if snap.lines.isEmpty {
                Text("当前画面不像聊天界面，不产生识别内容；切回聊天自动恢复。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(snap.lines.suffix(8).enumerated()), id: \.offset) { _, line in
                    HStack {
                        if line.side == "me" { Spacer(minLength: 36) }
                        Text(line.text)
                            .font(.callout)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(line.side == "me"
                                        ? Color.accentColor.opacity(0.15)
                                        : Color.secondary.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        if line.side != "me" { Spacer(minLength: 36) }
                    }
                }
            }

            if let latest = snap.latestIncoming {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text("待回：\(latest)")
                        .font(.callout.weight(.medium))
                        .lineLimit(3)
                }
                Button {
                    engine.analyze(snap.toChatSnapshot(), force: true)
                    onAnalyze()
                } label: {
                    Label("用这段对话分析", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(engine.isRunning)
            }
        } header: {
            Text("识别结果")
        }
    }

    // MARK: OCR 自检（不开广播也能验证识别与左右归属）

    private var selfTestSection: some View {
        Section {
            Button {
                guard let cg = Self.fakeChat().cgImage else { return }
                debugLines = LiveOCREngine.recognize(cgImage: cg)
                showingDebug = true
            } label: {
                Label("用示例聊天图自检 OCR", systemImage: "text.viewfinder")
            }
            if showingDebug {
                ForEach(Array(debugLines.enumerated()), id: \.offset) { _, line in
                    HStack {
                        Text(line.side == "me" ? "我" : "对方")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(line.text)
                            .font(.caption)
                    }
                }
            }
        } header: {
            Text("自检")
        } footer: {
            Text("不启动广播也能验证本地识别与左右分边是否准确。")
        }
    }

    private var privacySection: some View {
        Section {
            Text("""
            屏幕内容只在本机做 OCR，识别结果写进 App Group 供键盘读取。广播扩展不联网、不碰密钥、不读知识库；只有你主动点分析时，对话文本才会发往你自配的模型接口。

            iOS 不提供「当前前台是哪个 App」的查询接口，因此无法按 App 白名单限制读屏。改用会话门控：只有看起来像双人聊天的画面才产生识别内容，其余画面只留心跳。广播期间状态栏的紫色胶囊常驻，可随时在控制中心停止。
            """)
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("隐私")
        }
    }

    // MARK: 合成微信风聊天图

    private static func fakeChat() -> UIImage {
        let size = CGSize(width: 390, height: 640)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.949, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            drawCenter("20:31", y: 24, in: ctx.cgContext)
            bubble("在吗，周末的那个方案你看了一眼没", side: .them, y: 64, in: ctx.cgContext)
            bubble("看了看了，这两天有点忙", side: .me, y: 138, in: ctx.cgContext)
            bubble("周五之前给你一版完整的，带预算表", side: .me, y: 200, in: ctx.cgContext)
            bubble("行，记得把报价也放进去，老板要看价格", side: .them, y: 262, in: ctx.cgContext)
            bubble("好嘞", side: .me, y: 336, in: ctx.cgContext)
            bubble("对了上次说的那家餐厅，周末要不要去试试", side: .them, y: 396, in: ctx.cgContext)
            drawCenter("发送", y: 600, in: ctx.cgContext)
        }
    }

    private static func drawCenter(_ text: String, y: CGFloat, in ctx: CGContext) {
        let attr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12),
            .foregroundColor: UIColor.gray,
        ]
        let str = NSAttributedString(string: text, attributes: attr)
        let w = str.size().width
        str.draw(at: CGPoint(x: (390 - w) / 2, y: y))
    }

    private static func bubble(_ text: String, side: LiveSide, y: CGFloat, in ctx: CGContext) {
        let attr: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 15),
            .foregroundColor: UIColor.label,
        ]
        let str = NSAttributedString(string: text, attributes: attr)
        let maxW: CGFloat = 250
        let box = str.boundingRect(with: CGSize(width: maxW, height: 200),
                                   options: [.usesLineFragmentOrigin, .usesFontLeading],
                                   context: nil)
        let w = min(maxW, box.width) + 20
        let h = box.height + 16
        let x = side == .me ? 390 - w - 16 : 16
        let rect = CGRect(x: x, y: y, width: w, height: h)
        (side == .me ? UIColor.systemBlue.withAlphaComponent(0.18) : UIColor.white).setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: 10).fill()
        str.draw(with: rect.insetBy(dx: 10, dy: 8),
                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }

    private enum LiveSide { case me, them }
}

/// RPSystemBroadcastPickerView 是系统控件，必须用带非零 frame 的构造器：
/// 默认 init 是零尺寸，内部按钮会被布局成 frame=(inf,inf,0,0)，永久不可点。
/// preferredExtension 必须与广播扩展 bundle ID 完全一致；系统面板只在真机上响应真人点按。
private struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        picker.showsMicrophoneButton = false
        picker.preferredExtension = (Bundle.main.bundleIdentifier ?? "") + ".live"
        picker.isAccessibilityElement = true
        picker.accessibilityIdentifier = "broadcastPicker"
        picker.accessibilityLabel = "开始屏幕广播"
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
