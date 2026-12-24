import SwiftUI

/// Notes and contacts — the two things that make a reply fit *this* person
/// rather than sounding like a generic assistant.
struct KnowledgeView: View {

    @EnvironmentObject private var prefs: Prefs
    @State private var section: Pane = .notes
    @State private var notes: [Note] = []
    @State private var contacts: [Contact] = []
    @State private var editingNote: Note?
    @State private var editingContact: Contact?
    @State private var showNewNote = false
    @State private var showNewContact = false

    /// Named `Pane`, not `Section`: a nested type called `Section` shadows
    /// SwiftUI's own `Section` inside this view and breaks every `Section { }`.
    enum Pane: String, CaseIterable, Identifiable {
        case notes = "笔记"
        case contacts = "联系人"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $section) {
                    ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                List {
                    if section == .notes {
                        notesSection
                    } else {
                        contactsSection
                    }
                    explainSection
                }
                .listStyle(.insetGrouped)
            }
            .background(Theme.pageBackground)
            .navigationTitle("知识库")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if section == .notes { showNewNote = true } else { showNewContact = true }
                    } label: {
                        Label("新增", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showNewNote) {
                NoteEditorView(note: Note()) { saved in
                    KbStore.shared.saveNote(saved)
                    reload()
                }
            }
            .sheet(item: $editingNote) { note in
                NoteEditorView(note: note) { saved in
                    KbStore.shared.saveNote(saved)
                    reload()
                }
            }
            .sheet(isPresented: $showNewContact) {
                ContactEditorView(contact: Contact()) { saved in
                    KbStore.shared.saveContact(saved)
                    reload()
                }
            }
            .sheet(item: $editingContact) { contact in
                ContactEditorView(contact: contact) { saved in
                    KbStore.shared.saveContact(saved)
                    reload()
                }
            }
            .onAppear(perform: reload)
        }
    }

    // MARK: - Notes

    @ViewBuilder
    private var notesSection: some View {
        if notes.isEmpty {
            Section {
                EmptyHint(systemImage: "note.text",
                          title: "还没有笔记",
                          message: "把你知道的、模型不可能知道的事写进来：\n生日、忌口、在做的项目、答应过什么。")
            }
        } else {
            Section {
                ForEach(notes) { note in
                    Button { editingNote = note } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(note.title.isEmpty ? "（无标题）" : note.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                if note.alwaysOn { Pill(text: "常驻", color: .orange) }
                                if !note.enabled { Pill(text: "已停用", color: .secondary) }
                                Spacer(minLength: 0)
                            }
                            if !note.content.isEmpty {
                                Text(note.content)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if !note.tags.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(note.tags, id: \.self) { Pill(text: $0, color: .accentColor) }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { indexSet in
                    for i in indexSet { KbStore.shared.deleteNote(notes[i].id) }
                    reload()
                }
            } header: {
                Text("\(notes.count) 条")
            } footer: {
                Text("常驻笔记每次都带上；其它笔记要标签或标题出现在会话名字或最近几条消息里才会被带上，最多 5 条。")
            }
        }
    }

    // MARK: - Contacts

    @ViewBuilder
    private var contactsSection: some View {
        if contacts.isEmpty {
            Section {
                EmptyHint(systemImage: "person.crop.circle.badge.plus",
                          title: "还没有联系人",
                          message: "给某个人设好关系和别名，\n分析到他的对话时会自动带上。")
            }
        } else {
            Section {
                ForEach(contacts) { contact in
                    Button { editingContact = contact } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(contact.name.isEmpty ? "（无名）" : contact.name)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            if !contact.relationship.isEmpty {
                                Text(contact.relationship)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if !contact.aliases.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(contact.aliases.prefix(4), id: \.self) {
                                        Pill(text: $0, color: .purple)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .onDelete { indexSet in
                    for i in indexSet { KbStore.shared.deleteContact(contacts[i].id) }
                    reload()
                }
            } header: {
                Text("\(contacts.count) 个")
            } footer: {
                Text("会话名字和联系人姓名或任一别名一致时会命中。群名尾部的人数、首尾空格、大小写都会被忽略。")
            }
        }
    }

    private var explainSection: some View {
        Section {
            let counts = KbStore.shared.counts()
            LabeledContent("笔记", value: "\(counts.notes)")
            LabeledContent("联系人", value: "\(counts.contacts)")
            LabeledContent("历史消息", value: "\(counts.logLines)")
            LabeledContent("记录聊天历史",
                           value: prefs.contextEnabled ? "已开启" : "已关闭")
        } header: {
            Text("存了什么")
        } footer: {
            Text(prefs.contextEnabled
                 ? "聊天历史只存在这台手机上，用于分析时带上最近几条。可在设置里关闭并清空。"
                 : "历史记录默认关闭。打开后每次分析会带上这个人最近几条消息，只存本机。")
        }
    }

    private func reload() {
        notes = KbStore.shared.notes().sorted { $0.updatedAt > $1.updatedAt }
        contacts = KbStore.shared.contacts().sorted { $0.updatedAt > $1.updatedAt }
    }
}

// MARK: - Note editor

struct NoteEditorView: View {

    @Environment(\.dismiss) private var dismiss
    @State private var note: Note
    var onSave: (Note) -> Void

    init(note: Note, onSave: @escaping (Note) -> Void) {
        _note = State(initialValue: note)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标题") {
                    TextField("例如：她的生日", text: $note.title)
                }
                Section("内容") {
                    TextEditor(text: $note.content)
                        .frame(minHeight: 100)
                }
                Section {
                    TextField("标签，用逗号分隔", text: Binding(
                        get: { note.tags.joined(separator: ", ") },
                        set: { note.tags = $0.split(whereSeparator: { ",，".contains($0) })
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty } }
                    ))
                } header: {
                    Text("标签")
                } footer: {
                    Text("标签或标题出现在会话名字或最近消息里，这条笔记就会被带上。")
                }
                Section {
                    Toggle("每次都带上（常驻）", isOn: $note.alwaysOn)
                    Toggle("启用", isOn: $note.enabled)
                }
            }
            .navigationTitle(note.title.isEmpty ? "新笔记" : "编辑笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(note)
                        dismiss()
                    }
                    .disabled(note.title.trimmingCharacters(in: .whitespaces).isEmpty &&
                              note.content.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Contact editor

struct ContactEditorView: View {

    @Environment(\.dismiss) private var dismiss
    @State private var contact: Contact
    var onSave: (Contact) -> Void

    init(contact: Contact, onSave: @escaping (Contact) -> Void) {
        _contact = State(initialValue: contact)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("姓名") {
                    TextField("张三", text: $contact.name)
                }
                Section {
                    TextEditor(text: Binding(
                        get: { contact.aliases.joined(separator: "\n") },
                        set: { contact.aliases = $0.components(separatedBy: .newlines)
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty } }
                    ))
                    .frame(minHeight: 70)
                } header: {
                    Text("别名")
                } footer: {
                    Text("每行一个。同一个人在不同 App 里的会话名字不一样，都写在这里就能都匹配上。")
                }
                Section("关系") {
                    TextField("例如：我的伴侣，在一起三年", text: $contact.relationship, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    TextField("备注", text: $contact.notes, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("备注")
                } footer: {
                    Text("关于这个人的事实：在意什么、讨厌什么、最近在忙什么。分析时会带上。")
                }
            }
            .navigationTitle(contact.name.isEmpty ? "新联系人" : "编辑联系人")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(contact)
                        dismiss()
                    }
                    .disabled(contact.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
