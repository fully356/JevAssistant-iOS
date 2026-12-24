import UIKit

/// The custom keyboard: the iOS answer to the Android build's `ACTION_SET_TEXT`.
///
/// iOS gives an app no way to write into another app's text field — that is a
/// deliberate platform boundary, not an oversight. A keyboard extension is the
/// one sanctioned path across it: it runs inside the host app's text input
/// session and may call `textDocumentProxy.insertText`.
///
/// So the flow is: analyze in the app → ranked candidates land in the App Group
/// → user switches to this keyboard in the chat → taps a candidate → the text
/// is inserted into the chat's input box. It only ever INSERTS. There is no
/// send button here, and there will not be one.
class KeyboardViewController: UIInputViewController {

    private let headerLabel = UILabel()
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private let emptyLabel = UILabel()
    private let nextKeyboardButton = UIButton(type: .system)

    private var replies: [SharedPayload.KeyboardReply] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    // MARK: - UI

    private func buildUI() {
        view.backgroundColor = UIColor.secondarySystemBackground

        // Header: what the keyboard is showing, plus the way out to another keyboard.
        headerLabel.font = .preferredFont(forTextStyle: .caption1)
        headerLabel.textColor = .secondaryLabel
        headerLabel.numberOfLines = 1
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        nextKeyboardButton.setImage(UIImage(systemName: "globe"), for: .normal)
        nextKeyboardButton.addTarget(self, action: #selector(advanceToNextInputMode), for: .touchUpInside)
        nextKeyboardButton.translatesAutoresizingMaskIntoConstraints = false

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerLabel)
        header.addSubview(nextKeyboardButton)

        // The candidate bar.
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
        view.addSubview(scroll)
        view.addSubview(emptyLabel)

        let height = view.heightAnchor.constraint(equalToConstant: 132)
        height.priority = .defaultHigh

        NSLayoutConstraint.activate([
            height,
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(equalToConstant: 22),

            headerLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: nextKeyboardButton.leadingAnchor,
                                                  constant: -8),
            nextKeyboardButton.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            nextKeyboardButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            nextKeyboardButton.widthAnchor.constraint(equalToConstant: 32),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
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

    // MARK: - Data

    private func reload() {
        let (items, analysisLine, age) = SharedPayload.replies()
        // Candidates older than two hours are stale — the conversation has moved
        // on, and inserting a reply drafted for a different moment is worse than
        // showing nothing.
        let fresh = age < 7200
        replies = fresh ? items : []

        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if replies.isEmpty {
            emptyLabel.isHidden = false
            emptyLabel.text = fresh
                ? "还没有候选回复。\n先到 Jev App 里分析一段对话。"
                : "候选回复太旧了，重新分析一次吧。"
            headerLabel.text = "Jev 回复"
            return
        }
        emptyLabel.isHidden = true
        headerLabel.text = analysisLine.isEmpty ? "Jev 候选回复" : "Jev · \(analysisLine)"

        for (i, reply) in replies.enumerated() {
            stack.addArrangedSubview(makeCard(reply, index: i))
        }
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

        // Brief confirmation on the card itself; no alert, which would steal
        // focus from the host app's text field.
        let original = sender.title(for: .normal)
        sender.setTitle("已填入 ✓", for: .normal)
        sender.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak sender] in
            sender?.setTitle(original, for: .normal)
            sender?.isEnabled = true
        }
    }
}
