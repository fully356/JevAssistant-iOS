import SwiftUI

/// Settings, organized around the three API routes plus the context switches.
///
/// The three-route split is the point: the judgment model, the model that
/// drafts replies, and the vision model are separately addressable, so a user
/// can run Jev through OpenRouter while drafting with DeepSeek's own endpoint
/// and OCR through Qwen. Leaving the reply or vision key blank inherits — one
/// key is enough to get started.
struct SettingsView: View {

    @EnvironmentObject private var prefs: Prefs

    @State private var testState: [String: TestState] = [:]
    @State private var showClearConfirm = false
    @State private var clearResult: String?
    @State private var includeKeysInExport = false
    @State private var exportURL: URL?
    @State private var showShare = false
    @State private var showImport = false
    @State private var backupResult: String?
    @State private var signingInfo = SigningInfo.current()

    enum TestState: Equatable {
        case running
        case ok(String)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                judgeSection
                replySection
                visionSection
                analysisSection
                styleSection
                fallbackSection
                contextSection
                backupSection
                keyboardSection
                privacySection
                signingSection
                aboutSection
            }
            .sheet(isPresented: $showShare) {
                if let url = exportURL { ShareSheet(items: [url]) }
            }
            .sheet(isPresented: $showImport) {
                JsonImporter(isPresented: $showImport) { result in
                    switch result {
                    case .success(let data):
                        do {
                            let doc = try BackupService.decode(data)
                            backupResult = BackupService.apply(doc, to: prefs)
                        } catch {
                            backupResult = "读不出这个文件：\(error.localizedDescription)"
                        }
                    case .failure(let error):
                        backupResult = error.localizedDescription
                    }
                }
            }
            .alert("备份", isPresented: .constant(backupResult != nil)) {
                Button("好") { backupResult = nil }
            } message: {
                Text(backupResult ?? "")
            }
            .navigationTitle("设置")
            .confirmationDialog("清空知识库与历史？",
                                isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    KbStore.shared.clearAll()
                    clearResult = "已清空。密钥和设置都还在。"
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会删掉所有笔记、联系人和聊天历史。API 密钥不受影响。")
            }
            .alert("完成", isPresented: .constant(clearResult != nil)) {
                Button("好") { clearResult = nil }
            } message: {
                Text(clearResult ?? "")
            }
        }
    }

    // MARK: - Judge route

    private var judgeSection: some View {
        Section {
            Picker("预设", selection: providerBinding) {
                ForEach(Presets.judgePresets) { p in
                    Text(p.name).tag(p.provider)
                }
                Text("自定义").tag(Presets.providerCustom)
            }
            .onChange(of: prefs.judgeProvider) { _, new in
                // A preset must set base URL, model AND mode together —
                // changing only some of them leaves a mismatched triple that
                // fails at request time (a Jev path pointed at DeepSeek, or a
                // chat path pointed at Jev's decisions endpoint).
                if let p = Presets.judgePresets.first(where: { $0.provider == new }) {
                    prefs.judgeBaseUrl = p.baseUrl
                    prefs.judgeModel = p.model
                    prefs.judgeMode = p.mode.rawValue
                }
            }

            Picker("判断方式", selection: judgeModeBinding) {
                ForEach(JudgeConfig.Mode.allCases) { m in
                    Text(m.label).tag(m.rawValue)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent("地址") {
                TextField("https://…", text: $prefs.judgeBaseUrl)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.footnote)
            }
            LabeledContent("模型") {
                TextField("typesafe/jev-1.13", text: $prefs.judgeModel)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote)
            }
            SecureField("API Key（必填）", text: $prefs.judgeKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            testRow(route: .judge)
        } header: {
            Text("判断接口")
        } footer: {
            Text(judgeFooter)
        }
    }

    // MARK: - Reply route

    private var replySection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Presets.replyPresets) { p in
                        Button(p.name) {
                            prefs.replyBaseUrl = p.baseUrl
                            prefs.replyModel = p.model
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

            LabeledContent("地址") {
                TextField("https://…/v1", text: $prefs.replyBaseUrl)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.footnote)
            }
            LabeledContent("模型") {
                TextField("deepseek/deepseek-chat-v3.1", text: $prefs.replyModel)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote)
            }
            SecureField("API Key（留空 = 用判断接口的）", text: $prefs.replyKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if replyHostMismatch {
                Label("回复接口没填 Key，会沿用判断接口那把；但两边的地址不是同一家，请求会失败。点上面的预设按钮把地址也换过去。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            testRow(route: .reply)
        } header: {
            Text("回复接口")
        } footer: {
            Text("任何 OpenAI 兼容的 /chat/completions 都能用。地址填到 /v1 为止，App 自己拼后面的路径。")
        }
    }

    // MARK: - Vision route

    private var visionSection: some View {
        Section {
            Picker("识别方式", selection: $prefs.ocrEngine) {
                Text("本机离线").tag("ondevice")
                Text("视觉接口").tag("vision")
            }
            .pickerStyle(.segmented)

            if prefs.ocrEngine == "vision" {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Presets.visionPresets) { p in
                            Button(p.name) {
                                prefs.visionBaseUrl = p.baseUrl
                                prefs.visionModel = p.model
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

                LabeledContent("地址") {
                    TextField("https://…/v1", text: $prefs.visionBaseUrl)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.footnote)
                }
                LabeledContent("模型") {
                    TextField("qwen/qwen2.5-vl-72b-instruct", text: $prefs.visionModel)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote)
                }
                SecureField("API Key（留空 = 用回复接口的）", text: $prefs.visionKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            testRow(route: .vision)
        } header: {
            Text("截图识别")
        } footer: {
            Text(prefs.ocrEngine == "ondevice"
                 ? "用 iPhone 本机的识别引擎读截图：免费、离线、图片不出手机。中文识别由系统提供。"
                 : "把截图发给你配置的视觉模型。比本机识别准，但图片会离开这台手机，而且按量计费。")
        }
    }

    // MARK: - Analysis

    private var analysisSection: some View {
        Section {
            Toggle("启用分析", isOn: $prefs.enabled)
            Toggle("自动看剪贴板", isOn: $prefs.clipboardWatch)
            VStack(alignment: .leading, spacing: 6) {
                Text("我在聊天里的名字")
                    .font(.subheadline)
                TextField("我, me, 我的昵称", text: Binding(
                    get: { prefs.myNames.joined(separator: ", ") },
                    set: { prefs.myNames = $0.split(whereSeparator: { ",，".contains($0) })
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty } }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.footnote)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("对方是谁（默认关系）")
                    .font(.subheadline)
                TextField("对方是我的伴侣", text: $prefs.relationship, axis: .vertical)
                    .lineLimit(2...4)
                    .font(.footnote)
            }

            Picker("候选条数", selection: $prefs.candidateCount) {
                Text("1 条").tag(1)
                Text("2 条").tag(2)
                Text("3 条").tag(3)
            }
            .pickerStyle(.segmented)
            Picker("候选语言", selection: $prefs.replyLanguage) {
                Text("跟随对方").tag(ReplyLanguage.auto)
                Text("始终中文").tag(ReplyLanguage.chinese)
            }
            .pickerStyle(.segmented)

            Toggle("省流：应付消息不分析", isOn: $prefs.skipFiller)
            if prefs.skipFiller {
                Stepper("同内容复用 \(prefs.cacheMinutes) 分钟",
                        value: $prefs.cacheMinutes, in: 0...30, step: 5)
            }
            Toggle("高危消息复核一次", isOn: $prefs.dualJudge)
            Toggle("模仿我的口吻", isOn: $prefs.voiceProfileEnabled)
            Toggle("识别群聊", isOn: $prefs.groupAware)
        } header: {
            Text("分析")
        } footer: {
            Text("""
            「我的名字」用来在粘贴的对话里认出哪句是你说的。

            省流：整屏都是「哈哈 / 嗯 / 收到」时本地跳过，不发请求；同一屏在 5 分钟内重复导入会复用结果。改任何模型或分析设置都会自动让缓存失效。

            口吻画像只从你自己存下的历史里统计句长、语气词和 emoji，不上传、不另存文件；历史不足 5 条时不会瞎猜。

            只要 1 条候选时跳过排序请求，直接省一次判断调用。
            """)
        }
    }

    // MARK: - Speaking styles

    private var styleSection: some View {
        Section {
            ForEach(0..<StyleLibrary.slotCount, id: \.self) { i in
                VStack(alignment: .leading, spacing: 6) {
                    Picker("话术槽 \(i + 1)", selection: styleSlotBinding(i)) {
                        Text("不启用").tag("")
                        ForEach(StyleLibrary.builtIn) { Text($0.name).tag($0.name) }
                        Text("自定义…").tag(StyleLibrary.customTag)
                    }
                    .pickerStyle(.menu)
                    if styleSlotBinding(i).wrappedValue == StyleLibrary.customTag {
                        TextField("写「什么语气 + 别变成什么」最管用", text: customStyleBinding(i))
                            .font(.footnote)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }
            LabeledContent("当前生效",
                           value: StyleLibrary.summary(slots: prefs.styleSlots,
                                                       custom: prefs.customStyles))
                .font(.footnote)
        } header: {
            Text("话术库")
        } footer: {
            Text("每个槽位独立起草、出 2 条「前稳后放」候选，再统一排序取前 \(prefs.candidateCount) 条（只选 1 条时每槽 1 条）。留空 = 自然口吻，与「模仿我的口吻」叠加生效。")
        }
    }

    private func styleSlotBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { index < prefs.styleSlots.count ? prefs.styleSlots[index] : "" },
            set: { new in
                var slots = prefs.styleSlots
                while slots.count < StyleLibrary.slotCount { slots.append("") }
                slots[index] = new
                prefs.styleSlots = slots
            }
        )
    }

    private func customStyleBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { index < prefs.customStyles.count ? prefs.customStyles[index] : "" },
            set: { new in
                var customs = prefs.customStyles
                while customs.count < StyleLibrary.slotCount { customs.append("") }
                customs[index] = new
                prefs.customStyles = customs
            }
        )
    }

    // MARK: - Backup judge route

    private var fallbackSection: some View {
        Section {
            Toggle("失败时切换备用线路", isOn: $prefs.fallbackEnabled)
            if prefs.fallbackEnabled {
                LabeledContent("地址") {
                    TextField("https://api.deepseek.com/v1", text: $prefs.fallbackBaseUrl)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.footnote)
                }
                LabeledContent("模型") {
                    TextField("deepseek-chat", text: $prefs.fallbackModel)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote)
                }
                SecureField("API Key", text: $prefs.fallbackKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !prefs.fallbackIsUsable {
                    Label("地址、模型和 Key 三项配齐才会接管。", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("备用判断线路")
        } footer: {
            Text("主线路超时或报错时，用这条 OpenAI 兼容线路重判一次。排序请求也会跟着切过去。判断成功时绝不额外发请求。")
        }
    }

    // MARK: - Context

    private var contextSection: some View {
        Section {
            Toggle("记录聊天历史（只存本机）", isOn: $prefs.contextEnabled)
            if prefs.contextEnabled {
                Stepper("每次带上最近 \(prefs.contextHistoryCount) 条",
                        value: $prefs.contextHistoryCount, in: 0...100, step: 5)
            }
            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                Text("清空知识库与历史")
            }
        } header: {
            Text("知识库与上下文")
        } footer: {
            Text("历史默认关闭。开启后每次分析会带上这个人最近几条消息，只存在这台手机上，不落日志。")
        }
    }

    // MARK: - Backup

    private var backupSection: some View {
        Section {
            Toggle("导出时包含 API 密钥", isOn: $includeKeysInExport)
            Button {
                do {
                    let doc = BackupService.makeDocument(prefs: prefs,
                                                         includeKeys: includeKeysInExport)
                    let data = try BackupService.encode(doc)
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("jevassistant-backup-\(Int(Date().timeIntervalSince1970)).json")
                    try data.write(to: url)
                    exportURL = url
                    showShare = true
                } catch {
                    backupResult = "导出失败：\(error.localizedDescription)"
                }
            } label: {
                Label("导出配置与知识库", systemImage: "square.and.arrow.up")
            }

            Button {
                showImport = true
            } label: {
                Label("从文件导入", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("备份与迁移")
        } footer: {
            Text("""
            导出的是一个 JSON，包含全部设置、笔记、联系人和聊天历史。默认不含密钥——密钥单独保管，导入时也不会覆盖本机已有的 Key。勾选包含密钥等于把模型账户交出去，存到可信的地方。
            """)
        }
    }

    // MARK: - Keyboard

    private var keyboardSection: some View {
        Section {
            Button {
                openKeyboardSettings()
            } label: {
                Label("打开系统键盘设置", systemImage: "arrow.up.forward.app")
            }
            LabeledContent("共享容器", value: SharedPayload.groupID.isEmpty ? "未配置" : SharedPayload.groupID)
                .font(.footnote)
        } header: {
            Text("怎么把回复发出去")
        } footer: {
            Text("""
            两种方式，任选其一：

            ① 点候选回复复制到剪贴板，回聊天软件粘贴。

            ② 用内置的「Jev 回复」键盘直接插进当前输入框：先在 设置 → 通用 → 键盘 → 添加新键盘 里选「Jev 回复」，再点进这个键盘打开「允许完全访问」，然后在聊天输入框切到它，点候选即可填入。发送仍由你手动完成。

            候选通过 App Group 从主 App 传给键盘，只传最近一次排序结果，不含密钥、笔记和历史。
            """)
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        Section {
            Text("密钥存在系统钥匙串，聊天内容只在分析那一刻发给你自己配置的接口。这个 App 没有任何自建服务器。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("隐私")
        }
    }

    private var signingSection: some View {
        Section {
            if let info = signingInfo {
                LabeledContent("到期时间", value: info.expiryText)
                LabeledContent("状态", value: info.remainingText)
                if let team = info.teamID {
                    LabeledContent("签名 Team", value: team)
                }
                if info.isExpired {
                    Label("App 可能已无法启动。回电脑双击「Jev续签重装.command」重新签名安装，知识库和密钥不会丢。",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if info.isExpiringSoon {
                    Label("快到期了。回电脑双击「Jev续签重装.command」续签，本机数据不受影响。",
                          systemImage: "clock.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Label("当前构建没有签名描述文件（模拟器或 App Store 版），真机签名安装后会显示到期时间。",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("签名状态")
        } footer: {
            Text("免费 Apple ID 签发的描述文件只有 7 天。到期前在电脑上双击「Jev续签重装.command」重新签名，设置和知识库都保留。")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("版本", value: appVersion)
            LabeledContent("判断模型", value: prefs.judgeModel)
        } header: {
            Text("关于")
        } footer: {
            Text("基于 Jev 聊天助手（github.com/jev-chat/jev-chat-jarvis）二次开发的 iOS 版，MIT 协议。Jev 不会替你发送任何消息。")
        }
    }

    // MARK: - Test

    private func testRow(route: Route) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                runTest(route)
            } label: {
                HStack {
                    switch testState[route.rawValue] {
                    case .running:
                        ProgressView().controlSize(.small)
                        Text("正在测试…")
                    default:
                        Image(systemName: "bolt.horizontal.circle")
                        Text("测试连通性")
                    }
                }
            }
            .disabled(testState[route.rawValue] == .running)

            switch testState[route.rawValue] {
            case .ok(let msg):
                Label(msg, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .failed(let msg):
                Label(msg, systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            default:
                EmptyView()
            }
        }
    }

    private func runTest(_ route: Route) {
        testState[route.rawValue] = .running
        Task {
            do {
                let message = try await SettingsTest.run(route: route, prefs: prefs)
                testState[route.rawValue] = .ok(message)
            } catch {
                testState[route.rawValue] = .failed(
                    (error as? ApiException)?.errorDescription ?? error.localizedDescription
                )
            }
        }
    }

    /// The footer has to say something different for each mode: one is the
    /// calibrated model, the other is a prompt telling a chat model to pretend.
    private var judgeFooter: String {
        if prefs.judgeMode == JudgeConfig.Mode.chatCompletions.rawValue {
            return """
            用通用模型回答这 7 道题。省事，只用一把 Key，但**准确度明显不如 Jev**。

            Jev 是专门为这些题训练的，返回的概率是校准过的；通用模型给的是「看起来合理」的答案，把握度百分比基本是编的。危险等级和意图判断建议只当参考。

            想更准就换成 OpenRouter（一次判断约 $0.00004）。
            """
        }
        return """
        Jev 判断模型。只回答选择题和打分，不生成文字，一次约 1 秒。这是必填的一项——回复和视觉接口留空都会沿用它。

        OpenRouter、博查 Jev、TypeSafe 直连、Vercel Gateway、OpenCode Zen 走的都是 Jev 判断接口；想用 DeepSeek 跑判断，把上面的「判断方式」切到「通用模型」。
        """
    }

    /// True when the reply route would inherit the judge key but post it to a
    /// different company's host — e.g. judge switched to DeepSeek while reply
    /// still points at OpenRouter. That combination can only ever 401, and the
    /// error message does not say why.
    private var replyHostMismatch: Bool {
        guard prefs.replyKey.isEmpty else { return false }   // has its own key: its own business
        guard let a = URL(string: prefs.replyBaseUrl)?.host,
              let b = URL(string: prefs.judgeBaseUrl)?.host else { return false }
        return a != b
    }

    private var judgeModeBinding: Binding<String> {
        Binding(get: { prefs.judgeMode }, set: { prefs.judgeMode = $0 })
    }

    private var providerBinding: Binding<String> {
        Binding(get: { prefs.judgeProvider }, set: { prefs.judgeProvider = $0 })
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    private func openKeyboardSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The connectivity tests behind the three "测试连通性" buttons.
///
/// Each exercises the route's REAL call shape rather than a generic ping, so a
/// green result actually means the analysis path will work.
///
/// Main-actor bound because it reads the live `Prefs` to build each config;
/// the requests themselves still run off the main actor.
@MainActor
enum SettingsTest {

    static func run(route: Route, prefs: Prefs) async throws -> String {
        switch route {
        case .judge:
            return try await judge(prefs)
        case .reply:
            return try await reply(prefs)
        case .vision:
            return try await vision(prefs)
        }
    }

    /// One real decisions call with a trivial question — proves the key, the
    /// URL, and the model name all line up.
    private static func judge(_ prefs: Prefs) async throws -> String {
        guard !prefs.judgeKey.isEmpty else { throw ApiException(route: .judge, status: nil, snippet: "还没填 Key") }
        let snapshot = ChatSnapshot(
            title: "连通性测试",
            messages: [Msg(side: "other", text: "在吗"), Msg(side: "me", text: "在")]
        )
        let analysis = await JudgeClient(config: prefs.judgeConfig)
            .judge(snapshot: snapshot, relationship: prefs.relationship, ctx: nil)
        if let err = analysis.error { return "失败：\(err)" }
        let intent = analysis.trueIntent?.label ?? "（没返回）"
        return "连上了 · \(analysis.latencyMs)ms · 意图：\(intent)"
    }

    private static func reply(_ prefs: Prefs) async throws -> String {
        guard !prefs.effectiveReplyKey.isEmpty else {
            throw ApiException(route: .reply, status: nil, snippet: "还没填 Key（回复接口留空会用判断接口的）")
        }
        let out = try await ReplyClient(config: prefs.replyConfig).ping()
        return "连上了 · 回复：\(out.prefix(20))"
    }

    private static func vision(_ prefs: Prefs) async throws -> String {
        guard prefs.ocrEngine == "vision" else {
            return "当前用本机离线识别，不需要视觉接口"
        }
        guard !prefs.effectiveVisionKey.isEmpty else {
            throw ApiException(route: .vision, status: nil, snippet: "还没填 Key")
        }
        guard VisionClient.supportsVision(prefs.visionBaseUrl) else {
            throw ApiException(route: .vision, status: nil,
                               snippet: "该接口不支持视觉（DeepSeek 官方没有视觉模型）")
        }
        // A 1×1 white JPEG — enough to prove the route accepts image_url.
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        guard let data = pixel.jpegData(compressionQuality: 0.6) else {
            throw ApiException(route: .vision, status: nil, snippet: "测试图生成失败")
        }
        let out = try await VisionClient(config: prefs.visionConfig)
            .ask(imageBase64Jpeg: data.base64EncodedString(), prompt: "这张图是什么颜色？只答一个词。")
        return "连上了 · 回答：\(out.prefix(20))"
    }
}
