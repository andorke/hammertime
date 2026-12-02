import AppKit
import WebKit
import HammertimeCore

@MainActor
final class StageWebPreviewViewController: NSViewController, WKNavigationDelegate, WKScriptMessageHandler, NSTextFieldDelegate, HTThemeRefreshable {
    var onSendTextToAgent: ((String) -> Void)?
    var onStageDropHover: ((StageDropItem?) -> Void)?
    var onStageDropItem: ((StageDropItem) -> Void)?
    var onNavigatedURL: ((URL) -> Void)?

    private let toolbarView = NSView()
    private let backButton = HTHoverButton(symbolName: "chevron.left", iconSize: 12, pointSize: 12, cornerRadius: 5, toolTip: "Back")
    private let forwardButton = HTHoverButton(symbolName: "chevron.right", iconSize: 12, pointSize: 12, cornerRadius: 5, toolTip: "Forward")
    private let reloadButton = HTHoverButton(symbolName: "arrow.clockwise", iconSize: 12, pointSize: 12, cornerRadius: 5, toolTip: "Reload")
    private let urlField = NSTextField()
    private let inspectButton = HTHoverButton(symbolName: "scope", iconSize: 12, pointSize: 12, cornerRadius: 5, toolTip: "DOM Inspect (click an element to send context to Agent)")
    private let mobileButton = HTHoverButton(symbolName: "iphone", iconSize: 12, pointSize: 12, cornerRadius: 5, toolTip: "Toggle Mobile Viewport (390pt)")
    private let consoleButton = HTPillButton(title: "Console", fontSize: 10.5, cornerRadius: 5, horizontalPadding: 6, verticalPadding: 1, toolTip: "Toggle Runtime Console")
    private let topDivider = HTHairlineView(orientation: .horizontal)

    private let viewportBackdrop = NSView()
    private let webView: StageDroppableWebView
    private let bridgeContentController: WKUserContentController
    private var fullWidthConstraints: [NSLayoutConstraint] = []
    private var mobileWidthConstraints: [NSLayoutConstraint] = []

    private let consoleDivider = HTHairlineView(orientation: .horizontal)
    private let consoleDrawer = NSView()
    private let consoleHeaderLabel = NSTextField(labelWithString: "Runtime Console")
    private let fixErrorButton = HTActionButton(title: "Fix Error → Agent", role: .attention, symbolName: "wrench.and.screwdriver", iconSize: 11, cornerRadius: 5, horizontalPadding: 8, verticalPadding: 2)
    private let clearConsoleButton = HTPillButton(title: "Clear", fontSize: 10.5, cornerRadius: 4, horizontalPadding: 6, verticalPadding: 1)
    private let consoleScrollView = NSScrollView()
    private let consoleTextView = NSTextView()
    private var consoleHeightConstraint: NSLayoutConstraint?

    private var isMobileViewport = false
    private var isInspectEnabled = false
    private var isConsoleExpanded = false
    private var consoleErrors: [StageConsoleErrorEntry] = []

    private var currentMarkdownSource: (url: URL, title: String)?
    private var workspaceRootURL: URL?

    init(workspaceID: UUID?) {
        let config = WKWebViewConfiguration()
        if let workspaceID {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: workspaceID)
        } else {
            config.websiteDataStore = .nonPersistent()
        }
        let userContent = WKUserContentController()
        let script = WKUserScript(
            source: StageBridgeScript.scriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContent.addUserScript(script)
        config.userContentController = userContent

        self.bridgeContentController = userContent
        self.webView = StageDroppableWebView(frame: .zero, configuration: config)
        super.init(nibName: nil, bundle: nil)

        let weakHandler = WeakScriptMessageHandler(delegate: self)
        userContent.add(weakHandler, name: StageBridgeScript.handlerName)
        webView.navigationDelegate = self
        webView.currentDirectoryProvider = { [weak self] in
            self?.workspaceRootURL
        }
        webView.onDragHoverChanged = { [weak self] item in
            self?.onStageDropHover?(item)
        }
        webView.onDropItem = { [weak self] item in
            self?.onStageDropItem?(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let controller = bridgeContentController
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                controller.removeScriptMessageHandler(forName: StageBridgeScript.handlerName)
            }
        } else {
            DispatchQueue.main.async {
                controller.removeScriptMessageHandler(forName: StageBridgeScript.handlerName)
            }
        }
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 600))
        root.wantsLayer = true
        view = root

        setupToolbar()
        setupViewport()
        setupConsoleDrawer()
        applyViewportMode()
        updateConsoleUI()
        refreshTheme()
    }

    private func setupToolbar() {
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        toolbarView.wantsLayer = true
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        backButton.target = self
        backButton.action = #selector(goBackTapped)
        forwardButton.target = self
        forwardButton.action = #selector(goForwardTapped)
        reloadButton.target = self
        reloadButton.action = #selector(reloadTapped)

        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.placeholderString = "http://localhost:3000 or local .html / .md"
        urlField.font = HTTypography.monoCaption
        urlField.isBezeled = true
        urlField.bezelStyle = .roundedBezel
        urlField.delegate = self
        urlField.target = self
        urlField.action = #selector(urlSubmitted)

        inspectButton.target = self
        inspectButton.action = #selector(toggleInspectTapped)

        mobileButton.target = self
        mobileButton.action = #selector(toggleMobileTapped)

        consoleButton.target = self
        consoleButton.action = #selector(toggleConsoleTapped)

        toolbarView.addSubview(backButton)
        toolbarView.addSubview(forwardButton)
        toolbarView.addSubview(reloadButton)
        toolbarView.addSubview(urlField)
        toolbarView.addSubview(inspectButton)
        toolbarView.addSubview(mobileButton)
        toolbarView.addSubview(consoleButton)

        view.addSubview(toolbarView)
        view.addSubview(topDivider)

        NSLayoutConstraint.activate([
            toolbarView.topAnchor.constraint(equalTo: view.topAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            toolbarView.heightAnchor.constraint(equalToConstant: 34),

            backButton.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 6),
            backButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 22),
            backButton.heightAnchor.constraint(equalToConstant: 22),

            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 2),
            forwardButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
            forwardButton.widthAnchor.constraint(equalToConstant: 22),
            forwardButton.heightAnchor.constraint(equalToConstant: 22),

            reloadButton.leadingAnchor.constraint(equalTo: forwardButton.trailingAnchor, constant: 2),
            reloadButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
            reloadButton.widthAnchor.constraint(equalToConstant: 22),
            reloadButton.heightAnchor.constraint(equalToConstant: 22),

            urlField.leadingAnchor.constraint(equalTo: reloadButton.trailingAnchor, constant: 6),
            urlField.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            inspectButton.leadingAnchor.constraint(equalTo: urlField.trailingAnchor, constant: 6),
            inspectButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
            inspectButton.widthAnchor.constraint(equalToConstant: 24),
            inspectButton.heightAnchor.constraint(equalToConstant: 22),

            mobileButton.leadingAnchor.constraint(equalTo: inspectButton.trailingAnchor, constant: 2),
            mobileButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),
            mobileButton.widthAnchor.constraint(equalToConstant: 24),
            mobileButton.heightAnchor.constraint(equalToConstant: 22),

            consoleButton.leadingAnchor.constraint(equalTo: mobileButton.trailingAnchor, constant: 4),
            consoleButton.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -6),
            consoleButton.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            topDivider.topAnchor.constraint(equalTo: toolbarView.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func setupViewport() {
        viewportBackdrop.translatesAutoresizingMaskIntoConstraints = false
        viewportBackdrop.wantsLayer = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.wantsLayer = true

        viewportBackdrop.addSubview(webView)
        view.addSubview(viewportBackdrop)

        fullWidthConstraints = [
            webView.topAnchor.constraint(equalTo: viewportBackdrop.topAnchor),
            webView.leadingAnchor.constraint(equalTo: viewportBackdrop.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: viewportBackdrop.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: viewportBackdrop.bottomAnchor),
        ]

        let mobileWidth = webView.widthAnchor.constraint(equalToConstant: 390)
        mobileWidth.priority = .defaultHigh
        mobileWidthConstraints = [
            webView.topAnchor.constraint(equalTo: viewportBackdrop.topAnchor, constant: 10),
            webView.bottomAnchor.constraint(equalTo: viewportBackdrop.bottomAnchor, constant: -10),
            webView.centerXAnchor.constraint(equalTo: viewportBackdrop.centerXAnchor),
            mobileWidth,
            webView.widthAnchor.constraint(lessThanOrEqualTo: viewportBackdrop.widthAnchor, constant: -16),
        ]
    }

    private func setupConsoleDrawer() {
        consoleDivider.translatesAutoresizingMaskIntoConstraints = false
        consoleDrawer.translatesAutoresizingMaskIntoConstraints = false
        consoleDrawer.wantsLayer = true

        consoleHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        consoleHeaderLabel.font = HTTypography.caption

        fixErrorButton.target = self
        fixErrorButton.action = #selector(fixErrorTapped)
        fixErrorButton.isEnabled = false

        clearConsoleButton.target = self
        clearConsoleButton.action = #selector(clearConsoleTapped)

        consoleTextView.isEditable = false
        consoleTextView.isSelectable = true
        consoleTextView.font = HTTypography.monoCaption
        consoleTextView.drawsBackground = false

        consoleScrollView.translatesAutoresizingMaskIntoConstraints = false
        consoleScrollView.drawsBackground = false
        consoleScrollView.hasVerticalScroller = true
        consoleScrollView.borderType = .noBorder
        consoleScrollView.documentView = consoleTextView

        consoleDrawer.addSubview(consoleHeaderLabel)
        consoleDrawer.addSubview(fixErrorButton)
        consoleDrawer.addSubview(clearConsoleButton)
        consoleDrawer.addSubview(consoleScrollView)

        view.addSubview(consoleDivider)
        view.addSubview(consoleDrawer)

        let hConstraint = consoleDrawer.heightAnchor.constraint(equalToConstant: 0)
        consoleHeightConstraint = hConstraint

        NSLayoutConstraint.activate([
            viewportBackdrop.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            viewportBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewportBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewportBackdrop.bottomAnchor.constraint(equalTo: consoleDivider.topAnchor),

            consoleDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            consoleDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            consoleDivider.bottomAnchor.constraint(equalTo: consoleDrawer.topAnchor),

            consoleDrawer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            consoleDrawer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            consoleDrawer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hConstraint,

            consoleHeaderLabel.topAnchor.constraint(equalTo: consoleDrawer.topAnchor, constant: 6),
            consoleHeaderLabel.leadingAnchor.constraint(equalTo: consoleDrawer.leadingAnchor, constant: 10),

            clearConsoleButton.trailingAnchor.constraint(equalTo: consoleDrawer.trailingAnchor, constant: -8),
            clearConsoleButton.centerYAnchor.constraint(equalTo: consoleHeaderLabel.centerYAnchor),

            fixErrorButton.trailingAnchor.constraint(equalTo: clearConsoleButton.leadingAnchor, constant: -6),
            fixErrorButton.centerYAnchor.constraint(equalTo: consoleHeaderLabel.centerYAnchor),

            consoleScrollView.topAnchor.constraint(equalTo: consoleHeaderLabel.bottomAnchor, constant: 6),
            consoleScrollView.leadingAnchor.constraint(equalTo: consoleDrawer.leadingAnchor, constant: 8),
            consoleScrollView.trailingAnchor.constraint(equalTo: consoleDrawer.trailingAnchor, constant: -8),
            consoleScrollView.bottomAnchor.constraint(equalTo: consoleDrawer.bottomAnchor, constant: -6),
        ])
    }

    // MARK: - Loading

    func focusURLField() {
        loadViewIfNeeded()
        view.window?.makeFirstResponder(urlField)
        urlField.selectText(nil)
    }

    func load(target: StageTarget, workspaceRootURL: URL?) {
        loadViewIfNeeded()
        self.workspaceRootURL = workspaceRootURL
        consoleErrors.removeAll()
        updateConsoleUI()

        switch target {
        case .webURL(let url):
            currentMarkdownSource = nil
            urlField.stringValue = url.absoluteString
            webView.load(URLRequest(url: url))

        case .localFile(let fileURL):
            urlField.stringValue = fileURL.path
            let ext = fileURL.pathExtension.lowercased()
            if ext == "md" || ext == "markdown" {
                currentMarkdownSource = (fileURL, fileURL.lastPathComponent)
                renderCurrentMarkdown()
            } else {
                currentMarkdownSource = nil
                let readAccessURL: URL
                if let wsRoot = workspaceRootURL,
                   FileTreeOperations.isContained(fileURL, in: wsRoot) {
                    readAccessURL = wsRoot
                } else {
                    readAccessURL = fileURL.deletingLastPathComponent()
                }
                webView.loadFileURL(fileURL, allowingReadAccessTo: readAccessURL)
            }
        }
    }

    private func renderCurrentMarkdown() {
        guard let source = currentMarkdownSource else { return }
        let markdown = (try? String(contentsOf: source.url, encoding: .utf8)) ?? "# Unable to read file\n\n`\(source.url.path)`"
        let html = StageMarkdownRenderer.renderHTML(markdown: markdown, title: source.title)
        webView.loadHTMLString(html, baseURL: source.url.deletingLastPathComponent())
    }

    // MARK: - Actions

    @objc private func urlSubmitted() {
        var raw = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if raw.hasPrefix("localhost") || raw.hasPrefix("127.0.0.1") {
            raw = "http://" + raw
        }
        let cwd = workspaceRootURL?.path ?? FileManager.default.currentDirectoryPath
        do {
            let validated = try StageTargetValidator.validate(raw, currentDirectory: cwd)
            load(target: validated, workspaceRootURL: workspaceRootURL)
        } catch {
            NSSound.beep()
        }
    }

    @objc private func goBackTapped() {
        if webView.canGoBack { webView.goBack() }
    }

    @objc private func goForwardTapped() {
        if webView.canGoForward { webView.goForward() }
    }

    @objc private func reloadTapped() {
        if currentMarkdownSource != nil {
            renderCurrentMarkdown()
        } else {
            webView.reload()
        }
    }

    @objc private func toggleInspectTapped() {
        isInspectEnabled.toggle()
        inspectButton.isActiveState = isInspectEnabled
        let flag = isInspectEnabled ? "true" : "false"
        webView.evaluateJavaScript("window.__htSetInspectMode && window.__htSetInspectMode(\(flag));", completionHandler: nil)
    }

    @objc private func toggleMobileTapped() {
        isMobileViewport.toggle()
        mobileButton.isActiveState = isMobileViewport
        applyViewportMode()
    }

    @objc private func toggleConsoleTapped() {
        isConsoleExpanded.toggle()
        updateConsoleUI()
    }

    @objc private func clearConsoleTapped() {
        consoleErrors.removeAll()
        updateConsoleUI()
    }

    @objc private func fixErrorTapped() {
        guard let latest = consoleErrors.last else { return }
        onSendTextToAgent?(latest.formattedForAgent)
    }

    private func applyViewportMode() {
        NSLayoutConstraint.deactivate(fullWidthConstraints + mobileWidthConstraints)
        if isMobileViewport {
            NSLayoutConstraint.activate(mobileWidthConstraints)
            webView.layer?.cornerRadius = HTDesignTokens.Radius.l
            webView.layer?.borderWidth = 1
            webView.layer?.borderColor = HTColors.islandBorder.resolvedCGColor(in: webView)
            webView.layer?.masksToBounds = true
        } else {
            NSLayoutConstraint.activate(fullWidthConstraints)
            webView.layer?.cornerRadius = 0
            webView.layer?.borderWidth = 0
        }
    }

    private func updateConsoleUI() {
        let count = consoleErrors.count
        consoleButton.title = count > 0 ? "Console (\(count))" : "Console"
        consoleButton.isActiveState = isConsoleExpanded || count > 0
        fixErrorButton.isEnabled = count > 0
        consoleDivider.isHidden = !isConsoleExpanded
        consoleDrawer.isHidden = !isConsoleExpanded
        consoleHeightConstraint?.constant = isConsoleExpanded ? 145 : 0

        if consoleErrors.isEmpty {
            consoleTextView.string = "No runtime console errors."
        } else {
            consoleTextView.string = consoleErrors.map(\.formattedForAgent).joined(separator: "\n---\n")
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(StageTargetValidator.isAllowedWebNavigationURL(url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        backButton.isEnabled = webView.canGoBack
        forwardButton.isEnabled = webView.canGoForward
        if let url = webView.url, currentMarkdownSource == nil, url.absoluteString != "about:blank" {
            urlField.stringValue = url.isFileURL ? url.path : url.absoluteString
            onNavigatedURL?(url)
        }
        if isInspectEnabled {
            webView.evaluateJavaScript("window.__htSetInspectMode && window.__htSetInspectMode(true);", completionHandler: nil)
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == StageBridgeScript.handlerName,
              let event = StageBridgeScript.parse(body: message.body) else {
            return
        }
        switch event {
        case .consoleError(let entry):
            consoleErrors.append(entry)
            if consoleErrors.count > 50 {
                consoleErrors.removeFirst(consoleErrors.count - 50)
            }
            updateConsoleUI()

        case .domInspect(let entry):
            onSendTextToAgent?(entry.formattedForAgent)
            // Keep browsing clean: turn inspect off after capture
            isInspectEnabled = false
            inspectButton.isActiveState = false
            webView.evaluateJavaScript("window.__htSetInspectMode && window.__htSetInspectMode(false);", completionHandler: nil)
        }
    }

    // MARK: - Theme

    func refreshTheme() {
        view.layer?.backgroundColor = HTColors.mainBackground.resolvedCGColor(in: view)
        toolbarView.layer?.backgroundColor = HTColors.tabBarBackground.resolvedCGColor(in: toolbarView)
        viewportBackdrop.layer?.backgroundColor = HTColors.canvasFrame.resolvedCGColor(in: viewportBackdrop)
        consoleDrawer.layer?.backgroundColor = HTColors.islandSurface.resolvedCGColor(in: consoleDrawer)
        consoleHeaderLabel.textColor = HTColors.textSecondary
        consoleTextView.textColor = HTColors.signalError
        fixErrorButton.refreshTheme()
        if isMobileViewport {
            webView.layer?.borderColor = HTColors.islandBorder.resolvedCGColor(in: webView)
        }
        if currentMarkdownSource != nil {
            renderCurrentMarkdown()
        }
    }
}

@MainActor
private final class StageDroppableWebView: WKWebView {
    var currentDirectoryProvider: (() -> URL?)?
    var onDragHoverChanged: ((StageDropItem?) -> Void)?
    var onDropItem: ((StageDropItem) -> Void)?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes(StageDropExtractor.draggedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let cwd = currentDirectoryProvider?()
        if let item = StageDropExtractor.extract(from: sender, currentDirectory: cwd) {
            onDragHoverChanged?(item)
            return StageDropExtractor.dragOperation(for: sender, currentDirectory: cwd)
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let cwd = currentDirectoryProvider?()
        if let item = StageDropExtractor.extract(from: sender, currentDirectory: cwd) {
            onDragHoverChanged?(item)
            return StageDropExtractor.dragOperation(for: sender, currentDirectory: cwd)
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragHoverChanged?(nil)
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragHoverChanged?(nil)
        super.draggingEnded(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragHoverChanged?(nil)
        let cwd = currentDirectoryProvider?()
        if let item = StageDropExtractor.extract(from: sender, currentDirectory: cwd) {
            onDropItem?(item)
            return true
        }
        return super.performDragOperation(sender)
    }
}
