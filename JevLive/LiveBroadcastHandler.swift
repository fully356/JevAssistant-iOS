import ReplayKit
import CoreVideo

/// 直播模式广播扩展：收全屏帧 → 低内存本地 OCR → 会话门控 → 写 App Group 快照。
///
/// 四条约束决定了写法：
///   · ~50MB 内存 jetsam 上限：扩展里只做 OCR 和落盘，不碰 LLM；
///     帧先降采样成 720 宽灰度图，全程 autoreleasepool（见 LiveOCREngine）。
///   · 阻塞回调 2 秒 = ReplayKit 自动丢帧，正好节流，不自己攒缓冲。
///   · 没有 UI：结果只能写快照，由键盘和主 App 呈现。
///   · broadcastStarted 立刻写心跳快照，否则 OCR 冷启动窗口里界面显示「未在监听」。
final class LiveBroadcastHandler: RPBroadcastSampleHandler {

    private static let interval: TimeInterval = 2.0

    private var lastOCRAt = Date.distantPast
    /// nil = 还没识别过第一帧（与「识别出空白画面」区分）
    private var lastSignature: String?
    private var lastLines: [LiveLine] = []
    private var changedAt = Date()
    private var framesSeen = 0
    private var ocrRuns = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        changedAt = Date()
        LiveStore.save(LiveSnapshot(updatedAt: changedAt, changedAt: changedAt,
                                    lines: [], frameCount: 0, recent: []))
        LiveStore.diag("广播已启动")
    }

    override func broadcastFinished() {
        LiveStore.diag("广播结束：\(framesSeen) 帧 / OCR \(ocrRuns) 次")
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        framesSeen += 1
        let now = Date()
        guard now.timeIntervalSince(lastOCRAt) >= Self.interval else { return }
        lastOCRAt = now

        // 主 App「直播」页在前台时整帧跳过（只发心跳、冻结 recent）：
        // 页面上是我们自己的识别结果，OCR 它会把上一轮目标喂回快照形成自反馈。
        if LiveStore.appLiveVisible() {
            lastSignature = ""
            lastLines = []
            LiveStore.save(LiveSnapshot(updatedAt: now, changedAt: changedAt,
                                        lines: [], frameCount: framesSeen,
                                        recent: LiveStore.load()?.recent ?? []))
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // 键盘面板盖住下半屏时抬高底部裁剪，避免把键盘按钮上的文字喂回快照。
        let bottomCut = min(0.6, max(0.14, LiveStore.keyboardPanelFraction() + 0.02))
        let started = Date()
        let lines = LiveOCREngine.recognize(pixelBuffer: pixelBuffer, bottomCut: bottomCut)
        ocrRuns += 1
        if ocrRuns == 1 {
            LiveStore.diag("首次识别 \(Int(Date().timeIntervalSince(started) * 1000)) ms，"
                           + "\(lines.count) 行，帧 \(CVPixelBufferGetWidth(pixelBuffer))×\(CVPixelBufferGetHeight(pixelBuffer))")
        }

        // 会话门控：只有「双人聊天」画面（两侧气泡同框）或与上一会话帧有共同内容
        // 才产生识别内容；切到设置/相册/银行等 App 只发心跳、清空识别结果、冻结 recent。
        let inConversation = LiveParser.looksLikeConversation(lines)
            || LiveParser.extendsConversation(lines, previous: lastLines)
        if inConversation { lastLines = lines }
        let signature = inConversation ? lines.map(\.text).joined(separator: "|") : ""
        if signature != lastSignature { changedAt = now }
        lastSignature = signature

        let recent = inConversation
            ? LiveStore.mergingRecent(existing: LiveStore.load()?.recent ?? [],
                                      found: LiveParser.incomingClusters(in: lines))
            : (LiveStore.load()?.recent ?? [])
        LiveStore.save(LiveSnapshot(updatedAt: now, changedAt: changedAt,
                                    lines: inConversation ? Array(lines.suffix(40)) : [],
                                    frameCount: framesSeen, recent: recent))
    }
}
