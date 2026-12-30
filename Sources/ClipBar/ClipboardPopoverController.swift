import AppKit
import ServiceManagement

@MainActor
final class ClipboardPopoverController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: ClipboardStore
    private let searchField = NSSearchField()
    private let filterControl = NSSegmentedControl(labels: ["全部", "文本", "图片", "URL"], trackingMode: .selectOne, target: nil, action: nil)
    private let tableView = NSTableView()
    private let countLabel = NSTextField(labelWithString: "")
    private let pauseButton = NSButton(title: "暂停", target: nil, action: nil)
    private let loginButton = NSButton(checkboxWithTitle: "登录时启动", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")
    private var filtered: [ClipboardEntry] = []
    var onSelection: (() -> Void)?

    init(store: ClipboardStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("ClipboardPopoverController is created in code")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 540))
        root.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "剪贴板历史")
        title.font = .boldSystemFont(ofSize: 16)
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor

        let clearButton = NSButton(title: "清空", target: self, action: #selector(clearHistory))
        clearButton.bezelStyle = .rounded
        pauseButton.bezelStyle = .rounded
        pauseButton.target = self
        pauseButton.action = #selector(toggleMonitoring)
        loginButton.target = self
        loginButton.action = #selector(toggleLaunchAtLogin)

        let heading = NSStackView(views: [title, countLabel, NSView(), pauseButton, clearButton])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = 8
        heading.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "搜索文本或 URL"
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.translatesAutoresizingMaskIntoConstraints = false

        filterControl.selectedSegment = 0
        filterControl.target = self
        filterControl.action = #selector(filterChanged(_:))
        filterControl.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("clipboard-entry"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 64
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = tableView
        scroll.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        let footer = NSStackView(views: [loginButton, NSView(), statusLabel])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(heading)
        root.addSubview(searchField)
        root.addSubview(filterControl)
        root.addSubview(scroll)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            heading.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            searchField.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            searchField.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            filterControl.leadingAnchor.constraint(equalTo: searchField.leadingAnchor),
            filterControl.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            filterControl.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: filterControl.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            footer.heightAnchor.constraint(equalToConstant: 24)
        ])

        view = root
        store.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        filtered.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filtered.indices.contains(row) else { return nil }
        return ClipboardRowView(entry: filtered[row], store: store)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard filtered.indices.contains(row) else { return }
        store.copy(filtered[row])
        tableView.deselectRow(row)
        onSelection?()
    }

    @objc private func searchChanged() {
        refresh()
    }

    @objc private func filterChanged(_ sender: Any?) {
        refresh()
    }

    @objc private func toggleMonitoring() {
        store.toggleMonitoring()
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空剪贴板历史？"
        alert.informativeText = "已保存的文本、URL 和图片副本会从本机删除。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            store.clearHistory()
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if loginButton.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLogin()
        } catch {
            refreshLaunchAtLogin()
            let alert = NSAlert()
            alert.messageText = "无法更改登录启动设置"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedKind: ClipboardEntry.Kind?
        switch filterControl.selectedSegment {
        case 1: selectedKind = .text
        case 2: selectedKind = .image
        case 3: selectedKind = .url
        default: selectedKind = nil
        }
        filtered = store.entries.filter { entry in
            let matchesType = selectedKind == nil || entry.kind == selectedKind
            return matchesType && store.matches(entry, query: query)
        }
        countLabel.stringValue = filterControl.selectedSegment == 0
            ? "\(filtered.count) 条"
            : "\(filtered.count)/\(store.entries.count) 条"
        pauseButton.title = store.isPaused ? "继续" : "暂停"
        statusLabel.stringValue = store.isPaused ? "监控已暂停 · 仅本机" : "监控中 · 仅本机"
        tableView.reloadData()
        refreshLaunchAtLogin()
    }

    private func refreshLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        loginButton.state = (status == .enabled || status == .requiresApproval) ? .on : .off
        if status == .requiresApproval {
            statusLabel.stringValue = "需在系统设置中批准"
        }
    }
}

@MainActor
private final class ClipboardRowView: NSView {
    init(entry: ClipboardEntry, store: ClipboardStore) {
        super.init(frame: .zero)
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.setAccessibilityLabel(entry.kind == .image ? "剪贴板图片" : entry.kind == .url ? "网页链接" : "文本")
        if entry.kind == .image {
            imageView.image = store.thumbnail(for: entry)
        } else {
            let symbol = entry.kind == .url ? "link" : "doc.on.clipboard"
            imageView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            imageView.contentTintColor = .secondaryLabelColor
        }

        let title = NSTextField(labelWithString: entry.displayText)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 2
        title.font = .systemFont(ofSize: 12)
        title.toolTip = entry.value

        let time = NSTextField(labelWithString: DateFormatter.localizedString(from: entry.updatedAt, dateStyle: .none, timeStyle: .short))
        time.font = .systemFont(ofSize: 10)
        time.textColor = .secondaryLabelColor

        let labels = NSStackView(views: [title, time])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        labels.translatesAutoresizingMaskIntoConstraints = false

        addSubview(imageView)
        addSubview(labels)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 42),
            imageView.heightAnchor.constraint(equalToConstant: 42),
            labels.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 10),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }
}
