import Foundation
import Vision
import CoreVideo
import Accelerate

// MARK: - 直播模式（广播扩展 → 本地 OCR → App Group 快照 → 键盘/主 App 消费）
//
// 这个文件不依赖 UIKit、SwiftUI、钥匙串或知识库，因此可以同时编译进三个 target：
// 主 App、自定义键盘、广播扩展。广播扩展的硬约束决定了整条链路：
//   · ~50MB 内存 jetsam 上限：扩展里只做 OCR 与落盘，绝不发 LLM 请求；
//     帧先缩成 720 宽单通道灰度图再识别，全程 autoreleasepool。
//   · 2 秒节流靠阻塞回调队列实现（ReplayKit 会自动丢帧），不自己攒缓冲。
//   · 扩展没有 UI：结果只能写 App Group 快照，由键盘与主 App 呈现。
//   · 「没消息 ≠ 没活着」：broadcastStarted 立刻写空快照当心跳，否则 OCR 冷启动
//     窗口里界面永远显示「未在监听」。updatedAt 是心跳，changedAt 才是内容变化。

struct LiveLine: Codable, Equatable {
    var side: String   // "me" / "other" / "system"
    var text: String
}

struct LiveSnapshot: Codable, Equatable {
    var updatedAt: Date
    var changedAt: Date
    var lines: [LiveLine]
    var frameCount: Int
    /// 跨帧累积的对方消息（新→旧、模糊去重），支撑「回复更早的消息」。
    /// 键盘弹出时聊天会自动滚到底，当前帧常只剩最新几条，靠这份留存补上历史。
    var recent: [String] = []

    /// 帧尾连续的对方气泡（多行合并），跳过系统行。没有待回消息时返回 nil。
    var latestIncoming: String? {
        var i = lines.count - 1
        while i >= 0, lines[i].side == "system" { i -= 1 }
        guard i >= 0, lines[i].side == "other" else { return nil }
        var buf: [String] = []
        while i >= 0, lines[i].side == "other" {
            buf.insert(lines[i].text, at: 0)
            i -= 1
        }
        let joined = buf.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    /// 前文（给界面预览用），只取最近 14 行 / 600 字。
    /// 跳过尾部连续的对方气泡——那些已经合并进 `latestIncoming`，不该重复。
    var contextText: String? {
        var i = lines.count - 1
        while i >= 0, lines[i].side == "system" { i -= 1 }
        guard i >= 0, lines[i].side == "other" else { return nil }
        while i >= 0, lines[i].side == "other" { i -= 1 }
        var buf: [String] = []
        var j = i
        while j >= 0, buf.count < 14 {
            let line = lines[j]
            if line.side == "other" { buf.insert("对方：" + line.text, at: 0) }
            else if line.side == "me" { buf.insert("我：" + line.text, at: 0) }
            j -= 1
        }
        let joined = buf.joined(separator: "\n").suffix(600)
        return joined.isEmpty ? nil : String(joined)
    }
}

// MARK: - 解析与会话门控（纯函数，可单测）

enum LiveParser {

    /// 聊天 App 底部/状态词 + 我们自家 App/键盘的界面词。
    /// 广播打开时屏幕上常有自家 UI（回「直播」页看结果、键盘盖住下半屏），
    /// 不洗掉它们就会混进快照，甚至被当成「对方消息」触发自反馈。
    static let uiTokens: Set<String> = [
        "发送", "输入", "按住说话", "按住 说话", "语音", "相册", "红包", "转账",
        "返回", "微信", "正在输入", "对方正在输入...", "已读", "已送达", "拍一拍",
        "分析", "知识库", "设置", "直播", "屏幕监听", "监听中", "未在监听",
        "识别结果", "待回", "自检", "换一批", "重试", "取消", "清空", "复制",
        "Jev 助手", "Jev 回复", "Jev 候选回复", "候选已就绪", "读屏幕分析",
        "还没有候选回复", "允许完全访问", "开始广播", "停止广播", "风险",
        "读屏", "读屏 开", "读屏 关", "读屏分析已关", "系统广播未开",
    ]

    private static let timePattern = try? NSRegularExpression(pattern:
        #"^([0-9]{1,2}[:：][0-9]{2}|(昨天|今天)\s*[0-9]{1,2}[:：][0-9]{2}|[0-9]{1,2}月[0-9]{1,2}日(\s*[0-9]{1,2}[:：][0-9]{2})?|星期[一二三四五六日天]|昨天|今天)$"#)

    /// Vision 观测 → 对话行。复用 ScreenshotOCR 的几何分组，再做直播特有的清洗。
    static func parse(_ lines: [OcrLine], bottomCut: CGFloat = 0.14) -> [LiveLine] {
        let cleaned = lines.filter { line in
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !uiTokens.contains(t) else { return false }
            guard let re = timePattern else { return true }
            return re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) == nil
        }
        return ChatBubbleLayout.groupIntoBubbles(cleaned, bottomCut: bottomCut)
            .map { LiveLine(side: $0.side == "me" ? "me" : "other", text: $0.text) }
    }

    /// 一帧里的全部对方消息簇（新→旧），逐帧并进 recent。
    static func incomingClusters(in lines: [LiveLine]) -> [String] {
        var clusters: [String] = []
        var i = lines.count - 1
        while i >= 0 {
            guard lines[i].side == "other" else { i -= 1; continue }
            var buf: [String] = []
            while i >= 0, lines[i].side == "other" {
                buf.insert(lines[i].text, at: 0)
                i -= 1
            }
            let joined = buf.joined(separator: "\n")
            if !joined.isEmpty { clusters.append(joined) }
        }
        return Array(clusters.prefix(4))
    }

    /// iOS 不提供「当前前台是哪个 App」的 API，按 App 白名单过滤做不到。
    /// 退而求其次：只把「长得像双人聊天」（两侧气泡同框）的画面当会话；
    /// 设置/相册/网页等单列画面只发心跳、不产生识别内容。
    static func looksLikeConversation(_ lines: [LiveLine]) -> Bool {
        var them = 0, me = 0
        for line in lines {
            if line.side == "other" { them += 1 }
            else if line.side == "me" { me += 1 }
        }
        return them >= 1 && me >= 1
    }

    /// 会话延续：本帧与上一帧有共同文本行。用户滚动浏览历史（可能只剩单侧气泡）
    /// 时相邻帧必有交集；切到别的 App 则内容完全不同。
    static func extendsConversation(_ current: [LiveLine], previous: [LiveLine]) -> Bool {
        guard !previous.isEmpty else { return false }
        let cur = Set(current.map(\.text))
        let prev = Set(previous.map(\.text))
        return !cur.isDisjoint(with: prev)
    }

    /// OCR 抖动归一化：去空白、小写。
    static func normalizedForDedup(_ s: String) -> String {
        s.lowercased().components(separatedBy: .whitespacesAndNewlines).joined()
    }

    /// 同一句话的识别变体判定：归一化相等、包含（短方 ≥6 字），或短文本编辑距离小。
    static func areSameMessage(_ a: String, _ b: String) -> Bool {
        let na = normalizedForDedup(a)
        let nb = normalizedForDedup(b)
        if na == nb { return true }
        let (short, long) = na.count < nb.count ? (na, nb) : (nb, na)
        if short.count >= 6 && long.contains(short) { return true }
        guard short.count >= 8, na.count <= 400, nb.count <= 400 else { return false }
        return levenshtein(na, nb) <= max(2, Int(0.15 * Double(max(na.count, nb.count))))
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty else { return y.count }
        guard !y.isEmpty else { return x.count }
        var prev = Array(0...y.count)
        var curr = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            curr[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                curr[j] = Swift.min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[y.count]
    }
}

// MARK: - App Group 存储（广播扩展写，主 App / 键盘读）

enum LiveStore {
    static let snapshotKey = "jev.live.snapshot.v1"
    /// 扩展每 2 秒心跳落盘；超过这个窗口视为广播已停，不需要显式停止信号。
    static let freshWindow: TimeInterval = 150

    static var groupID: String {
        Bundle.main.object(forInfoDictionaryKey: "JevAppGroup") as? String ?? ""
    }

    private static var defaults: UserDefaults? {
        let id = groupID
        return id.isEmpty ? nil : UserDefaults(suiteName: id)
    }

    static func save(_ snapshot: LiveSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
    }

    static func load() -> LiveSnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey),
              let snap = try? JSONDecoder().decode(LiveSnapshot.self, from: data) else { return nil }
        return snap
    }

    static func clear() {
        defaults?.removeObject(forKey: snapshotKey)
    }

    static func isFresh(_ snapshot: LiveSnapshot) -> Bool {
        Date().timeIntervalSince(snapshot.updatedAt) < freshWindow
    }

    static var isListening: Bool {
        guard let snap = load() else { return false }
        return isFresh(snap)
    }

    static var isActionable: Bool {
        guard let snap = load(), isFresh(snap), snap.latestIncoming != nil else { return false }
        return true
    }

    /// 跨帧合并对方消息：新的在前、模糊去重、更全的版本顶掉残缺版、封顶 6 条。
    static func mergingRecent(existing: [String], found: [String], cap: Int = 6) -> [String] {
        var out: [String] = []
        for msg in found + existing {
            if let i = out.firstIndex(where: { LiveParser.areSameMessage($0, msg) }) {
                if msg.count > out[i].count { out[i] = msg }
            } else {
                out.append(msg)
            }
        }
        return Array(out.prefix(cap))
    }

    // MARK: 自报状态（键盘 / 主 App 写，广播扩展读）

    private struct PanelState: Codable {
        var fraction: Double
        var at: Date
    }

    private static let keyboardPanelKey = "jev.live.keyboardPanel.v1"
    private static let appLiveVisibleKey = "jev.live.appVisible.v1"
    private static let diagKey = "jev.live.diag.v1"
    private static let keyboardEnabledKey = "jev.live.keyboardEnabled.v1"

    /// 键盘上的广播读屏总开关（默认开，保持老用户行为）。
    /// 关掉后键盘不显示读屏按钮、不轮询快照、也不上报面板高度；
    /// 系统广播本身由 iOS 控制中心管理，这里控制的是键盘侧的读屏接入。
    static func setKeyboardLiveEnabled(_ enabled: Bool) {
        defaults?.set(enabled, forKey: keyboardEnabledKey)
    }

    static var keyboardLiveEnabled: Bool {
        defaults?.object(forKey: keyboardEnabledKey) as? Bool ?? true
    }

    /// 键盘面板高度占整屏比例，扩展据此抬高底部裁剪，避免把键盘按钮识别成消息。
    static func setKeyboardPanel(fraction: Double) {
        guard let data = try? JSONEncoder().encode(PanelState(fraction: fraction, at: Date())) else { return }
        defaults?.set(data, forKey: keyboardPanelKey)
    }

    static func keyboardPanelFraction(maxAge: TimeInterval = 20) -> Double {
        guard let data = defaults?.data(forKey: keyboardPanelKey),
              let state = try? JSONDecoder().decode(PanelState.self, from: data),
              Date().timeIntervalSince(state.at) < maxAge else { return 0 }
        return state.fraction
    }

    /// 主 App「直播」页在前台时自报：页面上是自家识别结果 UI，OCR 它会形成自反馈。
    /// 用时间戳而非裸布尔，退后台时 onDisappear 不可靠也不会卡死。
    static func setAppLiveVisible(_ visible: Bool) {
        guard let data = try? JSONEncoder().encode(PanelState(fraction: visible ? 1 : 0, at: Date())) else { return }
        defaults?.set(data, forKey: appLiveVisibleKey)
    }

    static func appLiveVisible(maxAge: TimeInterval = 5) -> Bool {
        guard let data = defaults?.data(forKey: appLiveVisibleKey),
              let state = try? JSONDecoder().decode(PanelState.self, from: data),
              state.fraction > 0,
              Date().timeIntervalSince(state.at) < maxAge else { return false }
        return true
    }

    /// 扩展侧诊断日志：广播扩展没有 Xcode 控制台，出问题全靠这一条通道。
    static func diag(_ line: String) {
        let stamp = String(format: "%.3f", Date().timeIntervalSince1970)
        let prev = defaults?.string(forKey: diagKey) ?? ""
        defaults?.set(String((prev + "[\(stamp)] [直播] \(line)\n").suffix(6000)),
                      forKey: diagKey)
    }

    static func readDiag() -> String {
        defaults?.string(forKey: diagKey) ?? ""
    }
}

// MARK: - 低内存 OCR 引擎（广播帧与自检共用同一条解析路径）

enum LiveOCREngine {

    /// 裁掉顶部状态栏+导航栏（12%）与底部输入条（默认 14%）。
    /// 设了 regionOfInterest 后 boundingBox 相对该区域归一化，左右/上下比较结论不变。
    static func regionOfInterest(bottomCut: CGFloat = 0.14) -> CGRect {
        CGRect(x: 0, y: bottomCut, width: 1, height: max(0.2, 0.88 - bottomCut))
    }

    static func recognize(pixelBuffer: CVPixelBuffer, bottomCut: CGFloat = 0.14) -> [LiveLine] {
        var lines: [LiveLine] = []
        autoreleasepool {
            // 全屏 NV12 帧（1170×2532 ≈ 12MB）直接喂 accurate 档有顶爆 50MB 的风险，
            // 先缩到 720 宽灰度图（≈1.1MB）再用 Vision 识别。
            let buffer = downscaledGray(pixelBuffer) ?? pixelBuffer
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up)
            let request = makeRequest(bottomCut: bottomCut)
            try? handler.perform([request])
            lines = finish(request, bottomCut: bottomCut)
        }
        return lines
    }

    static func recognize(cgImage: CGImage, bottomCut: CGFloat = 0.14) -> [LiveLine] {
        var lines: [LiveLine] = []
        autoreleasepool {
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up)
            let request = makeRequest(bottomCut: bottomCut)
            try? handler.perform([request])
            lines = finish(request, bottomCut: bottomCut)
        }
        return lines
    }

    private static func makeRequest(bottomCut: CGFloat) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        // fast 档对中文几乎全瞎；accurate 档全对，靠 2 秒节流摊平开销。
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.minimumTextHeight = 0.015
        request.regionOfInterest = regionOfInterest(bottomCut: bottomCut)
        return request
    }

    private static func finish(_ request: VNRecognizeTextRequest, bottomCut: CGFloat) -> [LiveLine] {
        // Vision reports boxes relative to the ROI, but ChatBubbleLayout expects
        // full-screen normalized coordinates. Map back so bands are applied once,
        // not twice.
        let roi = regionOfInterest(bottomCut: bottomCut)
        let obs = (request.results ?? []).compactMap { o -> OcrLine? in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            let full = CGRect(x: b.minX * roi.width + roi.minX,
                              y: b.minY * roi.height + roi.minY,
                              width: b.width * roi.width,
                              height: b.height * roi.height)
            return OcrLine(text: text, box: full)
        }
        return LiveParser.parse(obs, bottomCut: bottomCut)
    }

    /// 缩到 ≤720 宽的单通道灰度 buffer。NV12 的 plane0 本身就是亮度图，
    /// 直接用 vImage 缩放，不经 CIContext / RGB 转换（后者会吃掉几十 MB）。
    private static func downscaledGray(_ src: CVPixelBuffer) -> CVPixelBuffer? {
        let format = CVPixelBufferGetPixelFormatType(src)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              CVPixelBufferGetPlaneCount(src) > 0 else { return nil }

        let srcW = CVPixelBufferGetWidth(src)
        let srcH = CVPixelBufferGetHeight(src)
        let targetW = 720
        guard srcW > targetW else { return nil }
        var dst: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, targetW, Int(Double(srcH) / Double(srcW) * Double(targetW)),
            kCVPixelFormatType_OneComponent8, nil, &dst)
        guard status == kCVReturnSuccess, let gray = dst else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly) }
        var srcBuf = vImage_Buffer(
            data: CVPixelBufferGetBaseAddressOfPlane(src, 0),
            height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(src, 0)),
            width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(src, 0)),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(src, 0))
        CVPixelBufferLockBaseAddress(gray, [])
        defer { CVPixelBufferUnlockBaseAddress(gray, []) }
        var dstBuf = vImage_Buffer(
            data: CVPixelBufferGetBaseAddress(gray),
            height: vImagePixelCount(CVPixelBufferGetHeight(gray)),
            width: vImagePixelCount(CVPixelBufferGetWidth(gray)),
            rowBytes: CVPixelBufferGetBytesPerRow(gray))
        let err = vImageScale_Planar8(&srcBuf, &dstBuf, nil,
                                      vImage_Flags(kvImageHighQualityResampling))
        return err == kvImageNoError ? gray : nil
    }
}
