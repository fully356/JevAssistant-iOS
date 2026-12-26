import UIKit
import ReplayKit

/// The custom keyboard: the iOS answer to the Android build's `ACTION_SET_TEXT`.
///
/// iOS gives an app no way to write into another app's text field — that is a
/// deliberate platform boundary, not an oversight. A keyboard extension is the
/// one sanctioned path across it: it runs inside the host app's text input
/// session and may call `textDocumentProxy.insertText`.
///
/// Two ways to get candidates:
///   · Main app analyzed a paste / screenshot → ranked candidates land in the
///     App Group → tap a card to insert.
///   · Live mode → broadcast extension OCRs the screen into a snapshot → tap
///     「读屏幕分析」 → the keyboard runs the same judge/draft/rank pipeline
///     (using config published by the main app) and shows candidates inline.
/// It only ever INSERTS. There is no send button here, and there will not be one.
class KeyboardViewController: UIInputViewController {

    private let headerLabel = UILabel()
    private let statusLabel = UILabel()
    private let broadcastToggle = UIButton(type: .system)
    private let broadcastRow = UIView()
    private let broadcastHint = UILabel()
    private var broadcastPicker: RPSystemBroadcastPickerView?
    private var broadcastRowHeight: NSLayoutConstraint!
    private let liveStack = UIStackView()
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private let emptyLabel = UILabel()
    private let nextKeyboardButton = UIButton(type: .system)
    private var heightConstraint: NSLayoutConstraint!

    private var replies: [SharedPayload.KeyboardReply] = []
    private var liveTargets: [String] = []
    private var lastSignature = ""
    private var analyzing = false
    private var pollTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
        startPolling()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reportPanelHeight()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - Data

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        reportPanelHeight()
        let enabled = LiveStore.keyboardLiveEnabled
        let snap = LiveStore.load()
        let fresh = snap.map(LiveStore.isFresh) ?? false
        let primary = (enabled && fresh) ? (snap?.latestIncoming ?? snap?.recent.first) : nil
        let targets = (enabled && fresh) ? Array((snap?.recent ?? []).prefix(3)) : []
        // 广播一启动就自动收起系统选择器行，不用用户再点一次。
        if fresh, !broadcastRow.isHidden {
            broadcastRow.isHidden = true
            broadcastRowHeight.constant = 0
        }
        let sig = "\(enabled)|\(fresh)|\(primary ?? "-")|\(targets.joined(separator: "||"))|\(analyzing)|\(broadcastRow.isHidden)"
        guard sig != lastSignature else { return }
        lastSignature = sig
        liveTargets = targets
        reload()
    }

    /// Tell the broadcast extension how much of the screen the keyboard covers,
    /// so it can raise the bottom crop and avoid OCR-ing our own buttons.
    /// 关掉广播读屏时上报 0，扩展不必为键盘留裁剪。
    private func reportPanelHeight() {
        let screenH = UIScreen.main.bounds.height
        guard screenH > 0 else { return }
        let fraction = LiveStore.keyboardLiveEnabled ? Double(view.frame.height / screenH) : 0
        LiveStore.setKeyboardPanel(fraction: fraction)
    }

    // MARK: - UI

    private func buildUI() {
        view.backgroundColor = UIColor.secondarySystemBackground

        headerLabel.font = .preferredFont(forTextStyle: .caption1)
        headerLabel.textColor = .secondaryLabel
        headerLabel.numberOfLines = 1
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .preferredFont(forTextStyle: .caption2)
        statusLabel.textColor = .tertiaryLabel
        statusLabel.numberOfLines = 1
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        broadcastToggle.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        broadcastToggle.contentEdgeInsets = UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        broadcastToggle.layer.cornerRadius = 7
        broadcastToggle.translatesAutoresizingMaskIntoConstraints = false
        broadcastToggle.addTarget(self, action: #selector(toggleBroadcast(_:)), for: .touchUpInside)
        broadcastToggle.accessibilityIdentifier = "broadcastToggle"

        nextKeyboardButton.setImage(UIImage(systemName: "globe"), for: .normal)
        nextKeyboardButton.addTarget(self, action: #selector(advanceToNextInputMode), for: .touchUpInside)
        nextKeyboardButton.translatesAutoresizingMaskIntoConstraints = false

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerLabel)
        header.addSubview(broadcastToggle)
        header.addSubview(nextKeyboardButton)

        broadcastHint.font = .preferredFont(forTextStyle: .caption2)
        broadcastHint.textColor = .secondaryLabel
        broadcastHint.numberOfLines = 2
        broadcastHint.translatesAutoresizingMaskIntoConstraints = false
        broadcastHint.text = "点左侧系统按钮开始广播；若没反应，回 Jev 助手 → 直播页开启"

        broadcastRow.isHidden = true
        broadcastRow.translatesAutoresizingMaskIntoConstraints = false
        let picker = makeBroadcastPicker()
        broadcastPicker = picker
        broadcastRow.addSubview(picker)
        broadcastRow.addSubview(broadcastHint)

        liveStack.axis = .vertical
        liveStack.spacing = 5
        liveStack.translatesAutoresizingMaskIntoConstraints = false

        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        emptyLabel.font = .preferredFont(forTextStyle: .footnote)
        emptyLabel.textColor = .tertiaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(header)
        view.addSubview(statusLabel)
        view.addSubview(broadcastRow)
        view.addSubview(liveStack)
        view.addSubview(scroll)
        view.addSubview(emptyLabel)

        heightConstraint = view.heightAnchor.constraint(equalToConstant: 132)
        heightConstraint.priority = .defaultHigh
        broadcastRowHeight = broadcastRow.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            heightConstraint,
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 22),

            headerLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: broadcastToggle.leadingAnchor,
                                                  constant: -8),
            broadcastToggle.trailingAnchor.constraint(equalTo: nextKeyboardButton.leadingAnchor,
                                                      constant: -6),
            broadcastToggle.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            nextKeyboardButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            nextKeyboardButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            nextKeyboardButton.widthAnchor.constraint(equalToConstant: 32),

            statusLabel.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 1),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

            broadcastRow.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 2),
            broadcastRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            broadcastRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            broadcastRowHeight,

            picker.leadingAnchor.constraint(equalTo: broadcastRow.leadingAnchor),
            picker.centerYAnchor.constraint(equalTo: broadcastRow.centerYAnchor),
            picker.widthAnchor.constraint(equalToConstant: 52),
            picker.heightAnchor.constraint(equalToConstant: 36),
            broadcastHint.leadingAnchor.constraint(equalTo: picker.trailingAnchor, constant: 6),
            broadcastHint.trailingAnchor.constraint(equalTo: broadcastRow.trailingAnchor),
            broadcastHint.centerYAnchor.constraint(equalTo: broadcastRow.centerYAnchor),

            liveStack.topAnchor.constraint(equalTo: broadcastRow.bottomAnchor, constant: 4),
            liveStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            liveStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),

            scroll.topAnchor.constraint(equalTo: liveStack.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -12),
            stack.heightAnchor.constraint(equalTo: scroll.heightAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
    }

    /// RPSystemBroadcastPickerView must have a non-zero frame at init, or its
    /// internal button lays out at (inf, inf, 0, 0) and can never be tapped.
    /// preferredExtension must equal the broadcast upload extension's bundle ID.
    private func makeBroadcastPicker() -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 52, height: 36))
        picker.showsMicrophoneButton = false
        let mainBundle = (Bundle.main.bundleIdentifier ?? "").replacingOccurrences(of: ".keyboard", with: "")
        picker.preferredExtension = Bundle.main.object(forInfoDictionaryKey: "JevBroadcastExtension") as? String
            ?? (mainBundle.isEmpty ? nil : mainBundle + ".live")
        picker.isAccessibilityElement = true
        picker.accessibilityIdentifier = "broadcastPicker"
        picker.accessibilityLabel = "开始屏幕广播"
        return picker
    }

    private func reload() {
        let (items, analysisLine, age) = SharedPayload.replies()
        let fresh = age < 7200
        replies = fresh ? items : []

        let enabled = LiveStore.keyboardLiveEnabled
        let listening = enabled && LiveStore.isListening

        liveStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let toggleTitle = !enabled ? "广播 关" : (listening ? "广播 开" : "广播")
        broadcastToggle.setTitle(toggleTitle, for: .normal)
        broadcastToggle.backgroundColor = listening
            ? UIColor.systemGreen.withAlphaComponent(0.18)
            : (enabled ? UIColor.tintColor.withAlphaComponent(0.12) : UIColor.tertiarySystemFill)
        broadcastToggle.setTitleColor(listening ? .systemGreen : (enabled ? .tintColor : .secondaryLabel),
                                      for: .normal)
        broadcastToggle.layer.borderWidth = listening ? 1 : 0
        broadcastToggle.layer.borderColor = UIColor.systemGreen.withAlphaComponent(0.5).cgColor

        if !enabled {
            statusLabel.text = "广播读屏已关 · 点右上角「广播」重新打开"
        } else if analyzing {
            statusLabel.text = "直播监听中 · 正在分析屏幕对话…"
        } else if !liveTargets.isEmpty {
            statusLabel.text = "直播监听中 · 免复制，点上面的按钮直接分析"
        } else if listening {
            statusLabel.text = "直播监听中 · 还没读到对方的新消息，回聊天界面停一两秒"
        } else {
            statusLabel.text = ""
        }

        for (i, target) in liveTargets.enumerated() where i < 3 {
            let flat = target.replacingOccurrences(of: "\n", with: " ")
            let preview = String(flat.prefix(34)) + (flat.count > 34 ? "…" : "")
            let title = i == 0 ? "读屏幕分析：「\(preview)」" : "回复更早：「\(preview)」"
            liveStack.addArrangedSubview(makeLiveButton(title: title, primary: i == 0, target: target))
        }

        let pickerVisible = enabled && !broadcastRow.isHidden
        broadcastRowHeight.constant = pickerVisible ? 38 : 0
        headerLabel.text = enabled ? (analysisLine.isEmpty ? "Jev 回复" : "Jev · \(analysisLine)") : "Jev 回复"

        if !pickerVisible {
            heightConstraint.constant = !enabled ? 108
                : (liveTargets.isEmpty ? 132 : (liveTargets.count >= 3 ? 214 : 186))
        } else {
            heightConstraint.constant = 182
        }

        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if replies.isEmpty {
            emptyLabel.isHidden = false
            emptyLabel.text = !enabled
                ? "广播读屏已关。\n候选回复仍可点选填入输入框。"
                : (fresh
                   ? "还没有候选回复。\n先到 Jev App 里分析一段对话，或点上面的读屏按钮。"
                   : "候选回复太旧了，重新分析一次吧。")
            return
        }
        emptyLabel.isHidden = true

        for (i, reply) in replies.enumerated() {
            stack.addArrangedSubview(makeCard(reply, index: i))
        }
    }

    private func makeLiveButton(title: String, primary: Bool, target: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: primary ? .semibold : .regular)
        button.titleLabel?.numberOfLines = 2
        button.contentHorizontalAlignment = .leading
        button.contentEdgeInsets = UIEdgeInsets(top: 7, left: 11, bottom: 7, right: 11)
        button.backgroundColor = primary ? UIColor.tintColor.withAlphaComponent(0.16) : UIColor.systemBackground
        button.layer.cornerRadius = 9
        button.layer.borderWidth = primary ? 1 : 0.5
        button.layer.borderColor = (primary ? UIColor.tintColor.withAlphaComponent(0.5)
                                    : UIColor.separator).cgColor
        button.setTitleColor(primary ? UIColor.tintColor : UIColor.label, for: .normal)
        button.accessibilityIdentifier = target
        button.addTarget(self, action: #selector(analyzeLiveTarget(_:)), for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: primary ? 38 : 32).isActive = true
        return button
    }

    private func makeCard(_ reply: SharedPayload.KeyboardReply, index: Int) -> UIView {
        let button = UIButton(type: .system)
        button.backgroundColor = .systemBackground
        button.layer.cornerRadius = 12
        button.layer.borderWidth = index == 0 ? 1.5 : 0.5
        button.layer.borderColor = (index == 0
            ? UIColor.tintColor.withAlphaComponent(0.6)
            : UIColor.separator).cgColor
        button.contentEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        button.setTitleColor(.label, for: .normal)
        button.contentHorizontalAlignment = .leading

        var title = reply.text
        if index == 0 && reply.prob > 0 {
            title = "★ " + title
        }
        button.setTitle(title, for: .normal)
        button.tag = index
        button.addTarget(self, action: #selector(insertReply(_:)), for: .touchUpInside)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        return button
    }

    // MARK: - Broadcast toggle

    @objc private func toggleBroadcast(_ sender: UIButton) {
        let enabled = !LiveStore.keyboardLiveEnabled
        LiveStore.setKeyboardLiveEnabled(enabled)
        if enabled && !LiveStore.isListening {
            // 尝试直接从键盘拉起系统广播选择器；iOS 若不允许从扩展弹面板，
            // 这行提示会告诉用户去主 App 的直播页开启。
            broadcastRow.isHidden = false
        } else {
            broadcastRow.isHidden = true
        }
        lastSignature = ""
        reportPanelHeight()
        reload()
    }

    // MARK: - Live analysis

    @objc private func analyzeLiveTarget(_ sender: UIButton) {
        guard !analyzing, LiveStore.keyboardLiveEnabled,
              let target = sender.accessibilityIdentifier, !target.isEmpty else { return }
        guard let config = KeyboardRuntime.load() else {
            statusLabel.text = "还没同步接口配置，先打开 Jev 助手分析一次"
            return
        }
        analyzing = true
        let snap = LiveStore.load()
        let context = snap?.contextText
        lastSignature = ""
        reload()

        Task { [weak self] in
            let result = await KeyboardAnalyzer.analyze(target: target, context: context, config: config)
            guard let self else { return }
            self.analyzing = false
            self.lastSignature = ""
            switch result {
            case .success(let replies):
                self.statusLabel.text = "读屏候选已就绪 · 点一下填入输入框"
                self.replies = replies
                self.reload()
            case .failure(let message):
                self.statusLabel.text = "分析失败：\(message)"
                self.reload()
            }
        }
    }

    // MARK: - Insertion

    /// Insert the candidate into the host app's text field.
    ///
    /// Insert, never send. Whatever the host app does with the text afterwards
    /// is the user's action, taken with their own thumb on their own send
    /// button — which is the whole point of the design.
    @objc private func insertReply(_ sender: UIButton) {
        guard sender.tag < replies.count else { return }
        let text = replies[sender.tag].text
        textDocumentProxy.insertText(text)

        let original = sender.title(for: .normal)
        sender.setTitle("已填入 ✓", for: .normal)
        sender.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak sender] in
            sender?.setTitle(original, for: .normal)
            sender?.isEnabled = true
        }
    }
}
