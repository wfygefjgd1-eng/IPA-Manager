import SwiftUI
import WebKit

/// 点击书签时读取 WebKit 正在显示的地址，避免依赖上一次 didFinish 的快照。
private final class BrowserPage {
    weak var webView: WKWebView?
}

struct BrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    @State private var urlString: String
    @State private var addressDraft = ""
    @FocusState private var addressFocused: Bool
    @State private var isLoading = true
    @State private var hasPageContent = false
    @State private var canGoBack = false
    @State private var canGoForward = false
    @State private var showBookmarks = false
    @ObservedObject private var bookmarks = BookmarkStore.shared
    @State private var page = BrowserPage()
    @State private var showToast = false
    @State private var toastMessage = ""
    @State private var canReviewBookmark = false
    /// 当前 toast 的自动隐藏任务：新 toast 先取消旧的，避免前一条的计时器
    /// 提前把新 toast 藏掉（裸 asyncAfter 互不取消的互踩问题）
    @State private var toastWorkItem: DispatchWorkItem?

    /// 外部传入的初始 URL（例如从书签跳转）；为 nil 时加载默认主页。
    let initialURL: URL?

    init(initialURL: URL? = nil) {
        self.initialURL = initialURL
        // 有 initialURL 就作为初始页，否则回落到默认主页
        _urlString = State(initialValue: initialURL?.absoluteString ?? "https://github.com")
    }

    var body: some View {
        VStack(spacing: 0) {
            WebView(
                initialURL: initialURL,
                page: page,
                isLoading: $isLoading,
                hasPageContent: $hasPageContent,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                onDownloadDetected: startDownload,
                onURLChanged: { pageURL in
                    // 只回写页面地址，加载结束时不覆盖用户正在输入的草稿。
                    if !pageURL.isEmpty { urlString = pageURL }
                },
                onLoadFailed: { message in
                    showToastMessage(message, duration: 3)
                }
            )
            .overlay {
                if !hasPageContent {
                    VStack(spacing: 12) {
                        if isLoading {
                            ProgressView().controlSize(.large).tint(.blue)
                        }
                        Text(URL(string: urlString)?.host ?? "网页")
                            .font(.headline)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(isLoading ? "正在打开网页…" : "点按下方的刷新按钮重试")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, BrowserEdgeActions.contentInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if showToast {
                    HStack(spacing: 10) {
                        if canReviewBookmark {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .accessibilityHidden(true)
                        }
                        Text(toastMessage)
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("browser.notice")
                        if canReviewBookmark {
                            Button("查看") {
                                toastWorkItem?.cancel()
                                showToast = false
                                showBookmarks = true
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("browser.viewBookmarks")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, canReviewBookmark ? 4 : 12)
                    .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 7, y: 3)
                    .padding(16)
                    .allowsHitTesting(canReviewBookmark)
                    .transition(.opacity)
                }
            }
            addressBar
        }
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .leading) {
            BrowserEdgeActions(page: .browser,
                               bookmarked: bookmarks.contains(urlString),
                               upper: { dismiss() }, lower: addCurrentPageToBookmarks)
        }
        .sheet(isPresented: $showBookmarks) {
            BookmarkView { url in
                showBookmarks = false
                navigate(to: url.absoluteString)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showToast)
        .onDisappear {
            toastWorkItem?.cancel()
            showToast = false
        }
    }

    /// 浏览时展示域名，编辑时才显示完整地址。只有明确提交才让 WebKit 发出请求。
    private var addressBar: some View {
        HStack(spacing: 0) {
            if addressFocused {
                Button("取消") { addressFocused = false }
                    .font(.body)
                    .frame(minWidth: 52, minHeight: 48)
            } else {
                pageMenu
            }

            HStack(spacing: 6) {
                if isLoading && !addressFocused {
                    ProgressView().controlSize(.small)
                } else if !addressFocused {
                    let secure = urlString.lowercased().hasPrefix("https://")
                    Image(systemName: secure ? "lock.fill" : "lock.open")
                        .font(.caption)
                        .foregroundColor(secure ? .secondary : .orange)
                        .accessibilityLabel(secure ? "HTTPS" : "HTTP")
                }
                TextField("输入网址", text: Binding(
                    get: { addressFocused ? addressDraft : (URL(string: urlString)?.host ?? urlString) },
                    set: { addressDraft = $0 }
                ))
                .font(.subheadline)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onChange(of: addressFocused) { editing in
                    if editing { addressDraft = urlString }
                }
                .onSubmit {
                    navigate(to: addressDraft)
                    addressFocused = false
                }
                .frame(minHeight: 44)
                .accessibilityLabel("网址")
                .accessibilityIdentifier("browser.address")
            }
            .padding(.horizontal, 5)

            if addressFocused {
                Button {
                    addressDraft = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                }
                .accessibilityLabel("清空网址")
                .accessibilityIdentifier("browser.clear")
            } else {
                Button {
                    NotificationCenter.default.post(name: isLoading ? .browserStopLoading : .browserReload, object: nil)
                } label: {
                    Image(systemName: isLoading ? "stop.fill" : "arrow.clockwise")
                        .font(.body.weight(.medium))
                        .frame(width: 48, height: 48)
                }
                .accessibilityLabel(isLoading ? "停止加载" : "重新加载")
            }
        }
        .padding(.horizontal, 4)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.07)) }
        .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
        .frame(maxWidth: 660)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    /// 保留前进、后退手势。低频操作统一从地址栏打开，不再重复放置悬浮按钮。
    private var pageMenu: some View {
        Menu {
            Button {
                NotificationCenter.default.post(name: .browserGoBack, object: nil)
            } label: {
                Label("后退", systemImage: "chevron.backward")
            }
            .disabled(!canGoBack)
            Button {
                NotificationCenter.default.post(name: .browserGoForward, object: nil)
            } label: {
                Label("前进", systemImage: "chevron.forward")
            }
            .disabled(!canGoForward)
            Divider()
            Button { showBookmarks = true } label: {
                Label("查看书签", systemImage: "book")
            }
            Button {
                NotificationCenter.default.post(name: .browserOpenBrowser, object: nil)
            } label: {
                Label("用系统浏览器打开", systemImage: "safari")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("网页操作")
        .accessibilityIdentifier("browser.menu")
    }

    /// 统一的 toast 展示：新 toast 取消上一个的隐藏计时器（避免互踩——
    /// 裸 asyncAfter 互不取消时，前一条的 3s 计时器会提前把新 toast 藏掉）。
    private func showToastMessage(_ message: String, duration: TimeInterval, reviewBookmark: Bool = false) {
        toastMessage = message
        canReviewBookmark = reviewBookmark
        showToast = true
        toastWorkItem?.cancel()
        let work = DispatchWorkItem {
            self.showToast = false
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func startDownload(_ url: URL) {
        // 只允许 http/https；其它 scheme（data:/file:/javascript: 等）不建下载任务
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            showToastMessage("仅支持 http/https 链接下载", duration: 2)
            return
        }
        Logger.info("开始下载: \(url.absoluteString)")

        // 防盗链：下载请求携带当前页面 URL 作 Referer（点击下载时 urlString 即来源页地址）
        let referer = urlString

        // 登录态（Cookie）共享：WKWebView 用 WKWebsiteDataStore 的 cookie 存储，
        // 而 URLSession 默认配置用 HTTPCookieStorage.shared，两者互相隔离——
        // 浏览器里登录 GitHub/网盘后点下载，URLSession 不带登录 cookie 会 302 到登录页，
        // 下载到的就是 HTML 错误页。这里先把浏览器会话的全部 cookie 同步进共享存储。
        // getAllCookies 回调线程不定，同步完成后再回主线程发起下载
        // （DownloadManager 的模型/持久化约定在主队列读写）。
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let shared = HTTPCookieStorage.shared
            for cookie in cookies {
                shared.setCookie(cookie)
            }
            DispatchQueue.main.async {
                DownloadManager.shared.startDownload(
                    urlString: url.absoluteString,
                    referer: referer
                ) { _ in
                    Logger.info("下载任务已创建")
                }
                // 不再设置"开始下载：xxx"toast：紧随其后的 dismiss 会销毁本视图，
                // toast 根本来不及显示（切到下载 Tab + 任务出现即是反馈）
                // 下载已加入队列：关闭浏览器并切到“下载”标签页
                self.appState.selectedTab = 2
                self.dismiss()
            }
        }
    }

    /// 地址栏提交：规范化 URL 并导航（补全缺省 https:// 前缀；只接受 http/https）。
    /// 导航走 .browserNavigate 通知（与后退/前进/刷新同一通道）——地址栏文本变化
    /// 本身绝不触发 WebView 导航（逐键导航是历史缺陷：每敲一个字符发一次真实
    /// 网络请求，还会把中间态 URL 加载成 404 并覆盖正在输入的文本）。
    private func navigate(to raw: String) {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }

        // 缺 scheme 时默认补 https://（用户输入多了不带协议的域名/IP）
        if !candidate.lowercased().hasPrefix("http://"),
           !candidate.lowercased().hasPrefix("https://") {
            candidate = "https://" + candidate
        }
        // 只允许 http/https；其它 scheme 一律拒绝并提示（避免 javascript:/file: 等异常导航）
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            showToastMessage("仅支持 http/https 网址", duration: 2)
            return
        }
        urlString = url.absoluteString
        NotificationCenter.default.post(name: .browserNavigate, object: url)
    }

    private func addCurrentPageToBookmarks() {
        let address = page.webView?.url?.absoluteString ?? urlString
        let result = bookmarks.add(address, title: page.webView?.title)
        if result.isSaved { urlString = address }
        UINotificationFeedbackGenerator().notificationOccurred(result.isSaved ? .success : .error)
        UIAccessibility.post(notification: .announcement, argument: result.message)
        // 留足阅读和点击「查看」的时间，尤其是开启大字体时。
        showToastMessage(result.message, duration: result.isSaved ? 8 : 5, reviewBookmark: result.isSaved)
    }
}

extension Notification.Name {
    static let browserNavigate = Notification.Name("browserNavigate")
}

extension Notification.Name {
    static let browserGoBack = Notification.Name("browserGoBack")
    static let browserGoForward = Notification.Name("browserGoForward")
    static let browserOpenBrowser = Notification.Name("browserOpenBrowser")
    static let browserReload = Notification.Name("browserReload")
    static let browserStopLoading = Notification.Name("browserStopLoading")
}

private struct WebView: UIViewRepresentable {
    /// 初始 URL（仅 makeUIView 时加载一次）。导航统一走 .browserNavigate 通知，
    /// 不再持有 urlString 绑定——绑定会让地址栏每次键入都触发 updateUIView
    /// 里的真实导航（历史缺陷）。
    let initialURL: URL?
    let page: BrowserPage
    @Binding var isLoading: Bool
    @Binding var hasPageContent: Bool
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    var onDownloadDetected: (URL) -> Void
    /// 页面加载完成后回写地址栏文本（页面 URL 与地址栏同步）
    var onURLChanged: (String) -> Void
    /// 加载失败回调（向用户展示中文提示，替代仅写日志的静默失败）
    var onLoadFailed: (String) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        page.webView = webView
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.attach(webView: webView)

        #if targetEnvironment(simulator)
        // UI 测试仍使用 WKWebView，单独加载测试端传入的离线文档。控件查询不遍历
        // 网页的跨进程辅助功能树，避免外网页面或 WebKit 快照超时干扰原生控件检查。
        if let html = ProcessInfo.processInfo.environment["IPA_GAN_TEST_DOCUMENT"],
           let sample = initialURL ?? URL(string: "https://example.invalid/guide") {
            webView.accessibilityElementsHidden = true
            context.coordinator.currentURL = sample
            webView.loadHTMLString(html, baseURL: sample)
            return webView
        }
        #endif

        // 初始页：外部传入的 URL，无传入时回落默认主页（与 urlString 的初始值一致）
        if let url = initialURL ?? URL(string: "https://github.com") {
            context.coordinator.currentURL = url
            webView.load(URLRequest(url: url))
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // 导航不在这里触发：地址栏编辑文本与导航请求已分离（.browserNavigate
        // 通知），body 重算时不再对比 URL 发起 load
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: WebView
        weak var webView: WKWebView?
        var currentURL: URL?
        private var historyTitleObservation: NSKeyValueObservation?
        private var addressObservation: NSKeyValueObservation?

        /// block 版 NotificationCenter 观察者 token，deinit 时统一移除，避免悬垂指针
        private var notificationTokens: [NSObjectProtocol] = []

        init(parent: WebView) {
            self.parent = parent
        }

        deinit {
            for token in notificationTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notificationTokens.removeAll()
        }

        /// 绑定 webView 并注册通知（幂等，重复调用不会重复注册）
        func attach(webView: WKWebView) {
            self.webView = webView
            // 单页网站用 pushState 或锚点更改地址时不一定触发 didFinish。
            addressObservation = webView.observe(\.url) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, let webView = self.webView, !webView.isLoading,
                          let url = webView.url else { return }
                    self.parent.onURLChanged(url.absoluteString)
                }
            }
            subscribeActions()
        }

        private func subscribeActions() {
            guard notificationTokens.isEmpty else { return }
            notificationTokens.append(
                NotificationCenter.default.addObserver(
                    forName: .browserGoBack,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.goBack()
                }
            )
            notificationTokens.append(
                NotificationCenter.default.addObserver(
                    forName: .browserGoForward,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.goForward()
                }
            )
            notificationTokens.append(
                NotificationCenter.default.addObserver(
                    forName: .browserReload,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.reload()
                }
            )
            notificationTokens.append(
                NotificationCenter.default.addObserver(
                    forName: .browserStopLoading,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.stopLoading()
                }
            )
            notificationTokens.append(
                NotificationCenter.default.addObserver(
                    forName: .browserOpenBrowser,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.openInBrowser()
                }
            )
            notificationTokens.append(
                NotificationCenter.default.addObserver(
                    forName: .browserNavigate,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    // 地址栏提交/书签选择的显式导航入口
                    guard let url = notification.object as? URL else { return }
                    self?.navigateTo(url)
                }
            )
        }

        /// 显式导航：更新 currentURL 并加载（仅由 .browserNavigate 通知触发）
        func navigateTo(_ url: URL) {
            currentURL = url
            webView?.load(URLRequest(url: url))
        }

        func goBack() {
            webView?.goBack()
        }

        func goForward() {
            webView?.goForward()
        }

        func reload() {
            webView?.reload()
        }

        func stopLoading() {
            webView?.stopLoading()
        }

        func openInBrowser() {
            guard let url = webView?.url else { return }
            UIApplication.shared.open(url)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            self.webView = webView
            DispatchQueue.main.async {
                self.parent.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            historyTitleObservation = nil
            if let url = webView.url { parent.onURLChanged(url.absoluteString) }
            // 一旦有页面开始呈现就移除首屏提示，后续网页内跳转保留原有内容。
            parent.hasPageContent = true
        }

        @MainActor
        private func recordHistory(in webView: WKWebView) {
            guard let url = webView.url,
                  let id = BrowserHistoryStore.shared.record(url: url, title: webView.title) else { return }

            // WebKit 的标题通知可能晚于 didFinish，动态网页也会在首屏呈现后更新标题。
            historyTitleObservation = webView.observe(\.title) { view, _ in
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.url == url, !view.isLoading else { return }
                    BrowserHistoryStore.shared.updateTitle(view.title, for: id)
                }
            }
            // 在没有标题时只读一次主文档。已有标题时无需跨进程查询。
            let title = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty || title == url.host || title == url.absoluteString {
                webView.evaluateJavaScript("document.title") { [weak webView] result, _ in
                    guard let webView, webView.url == url else { return }
                    BrowserHistoryStore.shared.updateTitle(result as? String, for: id)
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            currentURL = webView.url
            // 只在主页面成功加载后记录最终地址。输入草稿、加载失败和拦截的下载不写入。
            recordHistory(in: webView)
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.canGoBack = webView.canGoBack
                self.parent.canGoForward = webView.canGoForward
                // 回写实际页面地址，保留仍在编辑的草稿。
                self.parent.onURLChanged(webView.url?.absoluteString ?? "")
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.onLoadFailed("页面加载失败：\(error.localizedDescription)")
            }
            Logger.error("网页加载失败: \(error)")
        }

        // 关键修复：provisional 阶段加载失败（证书错误 / 断网 / 被 .cancel 的下载导航）时
        // 复位 isLoading，否则工具栏 ProgressView 永远转圈（状态机不闭合）
        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.canGoBack = webView.canGoBack
                self.parent.canGoForward = webView.canGoForward
            }
            // 下载被 cancel（NSURLErrorCancelled）属于预期路径，不必记为错误。
            // WebKitErrorDomain Code=102（帧框加载已中断）也是下载导航被拦截后
            // WKWebView 的预期报错（下载任务已创建成功），同样不弹用户提示。
            let nsError = error as NSError
            let isExpected = nsError.code == NSURLErrorCancelled
                || (nsError.domain == "WebKitErrorDomain" && nsError.code == 102)
            if !isExpected {
                // 用户可见提示：证书错误/断网等失败场景给明确反馈
                DispatchQueue.main.async {
                    self.parent.onLoadFailed("加载失败：\(error.localizedDescription)")
                }
                Logger.error("网页加载失败(临时): \(error)")
            }
        }

        // 拦截下载：只以 ipa/zip 扩展名命中（本应用要处理的格式）；releases/download
        // 仅在扩展名为空时兜底，避免把 release 详情页跳转等普通导航误判为下载。
        // .tar/.apk/.tar.gz 等不再在这里拦截——它们走 WebKit 导航/响应层下载，完成态
        // 由 DownloadManager.validatedDownload 判定（完整下载按 completed 收尾）。
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            let urlStr = url.absoluteString.lowercased()
            let ext = url.pathExtension.lowercased()
            let isDownloadExt = ext == "ipa" || ext == "zip"
            // 兜底：releases/download 且无扩展名（GitHub 有时不带扩展名重定向）
            let isReleaseDownload = ext.isEmpty && urlStr.contains("releases/download")
            let isNewWindow = navigationAction.targetFrame == nil

            if isDownloadExt || (isNewWindow && isReleaseDownload) {
                parent.onDownloadDetected(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        // 兜底：服务器响应的 MIME/文件名指示文件下载时也拦截
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            let mime = navigationResponse.response.mimeType?.lowercased() ?? ""
            // 只把已知归档/二进制类型当下载；canShowMIMEType == false 覆盖大量
            // 可正常渲染的类型（典型：application/json 的 API 响应），旧实现一律
            // 拦成下载，浏览器里点开一个 JSON 接口就会莫名多出一条"已完成"任务
            let mimeIsDownload = mime.contains("zip")
                || mime.contains("octet-stream")
                || mime.contains("application/x-tar")
                || mime.contains("application/x-gzip")
            let isTextLike = mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml")

            if !isTextLike && (!navigationResponse.canShowMIMEType || mimeIsDownload) {
                if let url = navigationResponse.response.url {
                    parent.onDownloadDetected(url)
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // 内容进程被系统回收（长时间浏览/内存压力）时页面白屏且 isLoading 为 false：
        // 自动重载一次恢复，避免用户以为应用坏了
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            Logger.warning("网页内容进程被系统回收，自动重载")
            webView.reload()
        }

        // 新窗口打开（target=_blank）统一在当前浏览器打开
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                let urlStr = url.absoluteString.lowercased()
                let ext = url.pathExtension.lowercased()
                // 与 decidePolicyFor 保持一致：只拦截 ipa/zip + releases/download 无扩展名兜底
                let isDownload = ext == "ipa" || ext == "zip"
                    || (ext.isEmpty && urlStr.contains("releases/download"))
                if isDownload {
                    parent.onDownloadDetected(url)
                    return nil
                }
                webView.load(navigationAction.request)
                return nil
            }
            return nil
        }
    }
}
