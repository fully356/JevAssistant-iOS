import SwiftUI

/// The analysis panel: danger first, then Jev's read, then the candidates.
///
/// Ordering is intentional and matches the Android overlay — the danger level
/// and the true intent are what change what you do; the candidate replies are
/// only useful once you have understood those two. Replies are ranked, so the
/// best one is at the top and the percentage tells you how much Jev preferred it.
struct ResultView: View {

    let analysis: Analysis
    let snapshot: ChatSnapshot?

    @EnvironmentObject private var prefs: Prefs
    @EnvironmentObject private var engine: AnalysisEngine
    @State private var copiedIndex: Int?
    @State private var editingIndex: Int?
    @State private var editText = ""

    var body: some View {
        VStack(spacing: 16) {
            if analysis.skippedFiller {
                fillerCard
            } else {
                if let danger = analysis.dangerLevel { dangerCard(danger) }
                readCard
                if !analysis.rankedReplies.isEmpty {
                    repliesCard
                } else {
                    noRepliesCard
                }
            }
            statusStrip
            footer
        }
        .alert("编辑候选", isPresented: Binding(
            get: { editingIndex != nil },
            set: { if !$0 { editingIndex = nil } }
        )) {
            TextField("回复内容", text: $editText)
            Button("复制改好的") { commitEdit() }
            Button("取消", role: .cancel) {}
        }
    }

    /// A screen of "哈哈 / 嗯" was dismissed locally: no request, no charge,
    /// and no invented analysis to mislead the user.
    private var fillerCard: some View {
        Card(title: "应付消息，已跳过", systemImage: "bolt.slash", accent: .orange) {
            VStack(alignment: .leading, spacing: 6) {
                Text("这一屏没有需要认真回应的内容，本地就判定完了——没有发请求，也没有花费 token。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("如果其中有正事，重新选一段带上下文的对话再分析；也可以在「设置 → 分析」关掉这个省流开关。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// Small honest labels for what actually happened behind the card.
    private var statusStrip: some View {
        let bits = [
            analysis.fromCache ? "复用结果" : nil,
            analysis.usedFallback ? "备用线路" : nil,
            analysis.dualChecked ? "高危已复核" : nil,
            analysis.isGroup ? "群聊" : nil,
        ].compactMap { $0 }
        return Group {
            if !bits.isEmpty {
                HStack(spacing: 6) {
                    ForEach(bits, id: \.self) { bit in Pill(text: bit) }
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private func commitEdit() {
        guard let i = editingIndex else { return }
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if engine.current?.rankedReplies.indices.contains(i) == true {
            engine.current?.rankedReplies[i].text = text
        }
        UIPasteboard.general.string = text
        withAnimation(.easeOut(duration: 0.15)) { copiedIndex = i }
        editingIndex = nil
    }

    // MARK: - Danger

    private func dangerCard(_ danger: Score) -> some View {
        let band = JevLabels.dangerBand(danger.score)
        let color = Theme.danger(band.color)
        return Card(title: "危险等级", systemImage: "flame", accent: color) {
            HStack(alignment: .center, spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.18), lineWidth: 8)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(danger.score / Double(danger.maxLevel), 1)))
                        .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int(danger.score))")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(color)
                }
                .frame(width: 78, height: 78)

                VStack(alignment: .leading, spacing: 6) {
                    Text(band.label)
                        .font(.title3.weight(.semibold))
                    Text(dangerGuidance(danger.score))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Pill(text: "满分 \(danger.maxLevel)")
                        if danger.confidence > 0 {
                            Pill(text: "把握 \(Int(danger.confidence * 100))%")
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// One actionable sentence per band, so the number means something.
    private func dangerGuidance(_ score: Double) -> String {
        switch score {
        case ..<2.5: return "气氛是轻松的，正常聊就行。"
        case ..<4.5: return "有一点小情绪，别敷衍，认真接一句就过去了。"
        case ..<6.5: return "对方明显不太高兴，随便打发会让事情变大。"
        case ..<8.5: return "已经很接近吵起来了，回复前想清楚再说。"
        default: return "关系正在破裂边缘，少说、说准，别火上浇油。"
        }
    }

    // MARK: - Read

    private var readCard: some View {
        Card(title: "Jev 的判断", systemImage: "brain") {
            VStack(alignment: .leading, spacing: 14) {
                if let intent = analysis.trueIntent, !intent.choice.isEmpty {
                    field("对方真实意图", intent.label, confidence: intent.confidence,
                          secondary: intent.runnerUp.map { "也可能是：\($0.0)（\(Int($0.1 * 100))%）" })
                }
                if let needs = analysis.sheNeeds, !needs.choice.isEmpty {
                    field("对方要什么", needs.label, confidence: needs.confidence, secondary: nil)
                }
                if let action = analysis.bestAction, !action.choice.isEmpty {
                    field("最佳动作", action.label, confidence: action.confidence, secondary: nil)
                }

                Divider()

                HStack(spacing: 16) {
                    if let should = analysis.shouldReplyNow {
                        verdict(should >= 0.5, yes: "该给实质内容", no: "先别给实质内容")
                    }
                    if let resolved = analysis.tensionResolved {
                        verdict(resolved >= 0.5, yes: "已经翻篇", no: "还没过去")
                    }
                    if let literal = analysis.literalQuestion {
                        verdict(literal >= 0.5, yes: "就是字面意思", no: "话里有话")
                    }
                }
                .font(.caption)

                if analysis.latencyMs > 0 {
                    Text("判断耗时 \(analysis.latencyMs) ms")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func field(_ label: String, _ value: String, confidence: Double, secondary: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(value)
                    .font(.body.weight(.medium))
                if confidence > 0 {
                    Pill(text: "\(Int(confidence * 100))%")
                }
            }
            if let secondary {
                Text(secondary)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func verdict(_ positive: Bool, yes: String, no: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: positive ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(positive ? Color.green : Color.orange)
            Text(positive ? yes : no)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Replies

    private var repliesCard: some View {
        Card(title: "候选回复（Jev 排序）", systemImage: "text.bubble") {
            VStack(spacing: 10) {
                ForEach(Array(analysis.rankedReplies.enumerated()), id: \.element.id) { index, reply in
                    replyRow(index: index, reply: reply)
                }

                Divider().padding(.vertical, 2)

                Button {
                    Task { await engine.regenerate() }
                } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("换一批候选")
                        Spacer()
                        if engine.isRunning { ProgressView().controlSize(.small) }
                    }
                    .font(.subheadline.weight(.medium))
                }
                .disabled(engine.isRunning)

                Label("点一下复制，铅笔可以改后再复制。换一批只重写候选，判断结果保留。Jev 不会替你发送。",
                      systemImage: "doc.on.clipboard")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func replyRow(index: Int, reply: RankedReply) -> some View {
        let isTop = index == 0
        let copied = copiedIndex == index
        // A tappable row AND an edit button need separate gestures — nesting a
        // Button inside a Button makes SwiftUI swallow the inner tap.
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(isTop ? "最合适" : "备选")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(isTop ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12))
                    .foregroundStyle(isTop ? Color.accentColor : Color.secondary)
                    .clipShape(Capsule())
                Spacer()
                if reply.prob > 0 {
                    Text("\(Int(reply.prob * 100))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button {
                    editingIndex = index
                    editText = reply.text
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(copied ? Color.green : Color.secondary)
            }
            Text(reply.text)
                .font(.body)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if reply.prob > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.12))
                        Capsule()
                            .fill(isTop ? Color.accentColor : Color.secondary.opacity(0.5))
                            .frame(width: geo.size.width * CGFloat(min(reply.prob, 1)))
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(12)
        .background(isTop ? Color.accentColor.opacity(0.06) : Color(.tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isTop ? Color.accentColor.opacity(0.3) : Color.clear, lineWidth: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            UIPasteboard.general.string = reply.text
            withAnimation(.easeOut(duration: 0.15)) { copiedIndex = index }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                if copiedIndex == index { withAnimation { copiedIndex = nil } }
            }
        }
    }

    private var noRepliesCard: some View {
        Card(title: "候选回复", systemImage: "text.bubble") {
            Text("这次没生成候选。判断结果仍然可用；如果反复失败，检查「设置 → 回复接口」的地址和模型。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.raised.fill")
            Text("Jev 不会替你发送任何消息，也不会碰转账和红包。")
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 4)
    }
}
