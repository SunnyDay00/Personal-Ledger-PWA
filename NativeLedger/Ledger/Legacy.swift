import WebKit

// A local, read-only bridge for the *existing* Capacitor origin. Never loads the PWA.
@MainActor
final class LegacyReader: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
    private var browser: WKWebView?
    private var waiting: CheckedContinuation<Void, Error>?
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "localhost" else { task.didFailWithError(URLError(.badURL)); return }
        let html = Data(#"<!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'">"#.utf8)
        task.didReceive(URLResponse(url:url, mimeType:"text/html", expectedContentLength:html.count, textEncodingName:"utf-8"))
        task.didReceive(html)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    private func finish(_ error: Error? = nil) {
        guard let pending = waiting else { return }
        waiting = nil
        if let error { pending.resume(throwing:error) } else { pending.resume() }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(error) }
    func read() async throws -> Data? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.setURLSchemeHandler(self, forURLScheme:"capacitor")
        let view = WKWebView(frame:.zero,configuration:config)
        browser = view
        defer { browser = nil; view.navigationDelegate = nil; view.stopLoading() }
        view.navigationDelegate = self
        try await withCheckedThrowingContinuation { (pending:CheckedContinuation<Void,Error>) in
            waiting = pending
            view.load(URLRequest(url:URL(string:"capacitor://localhost/")!))
            Task { [weak self] in
                try? await Task.sleep(for:.seconds(60))
                self?.finish(URLError(.timedOut))
            }
        }
        let script = #"""
        if (localStorage.getItem('ledger-account-reset-pending') === '1') return '';
        const names = (await indexedDB.databases()).map(x => x.name);
        if (!names.includes('FinanceDB_v9')) return '';
        const db = await new Promise((ok,fail) => {
            const r = indexedDB.open('FinanceDB_v9');
            r.onupgradeneeded = () => r.transaction.abort();
            r.onsuccess = () => ok(r.result);
            r.onerror = () => fail(r.error);
            r.onblocked = () => fail(new Error('blocked'));
        });
        const result = {};
        try {
            const read = (table, key) => new Promise((ok,fail) => {
                if (!db.objectStoreNames.contains(table)) return ok([]);
                const store = db.transaction(table, 'readonly').objectStore(table);
                const r = key === undefined ? store.getAll() : store.get(key);
                r.onsuccess = () => ok(r.result);
                r.onerror = () => fail(r.error);
            });
            for (const name of ['ledgers','categories','categoryGroups','transactions','aiConversations','aiMessages','operationLogs','backupLogs']) {
                result[name] = await read(name);
            }
            result.settings = (await read('settings','main'))?.value || {};
            result.settings.searchHistory = JSON.parse(localStorage.getItem('personal-ledger-search-history') || 'null') || result.settings.searchHistory || [];
            result.currentLedgerId = result.settings.defaultLedgerId || '';
            result.media = Object.create(null);
            result.pending = [];
            for (const key of new Set(result.transactions.flatMap(t => t.attachments || []))) {
                const pending = await read('pending_uploads',key);
                const blob = pending?.blob || (await read('images',key))?.blob;
                if (!blob) continue;
                if (pending?.blob) result.pending.push(key);
                result.media[key] = await new Promise((ok,fail) => {
                    const r = new FileReader();
                    r.onload = () => ok(r.result.split(',')[1]);
                    r.onerror = () => fail(r.error);
                    r.readAsDataURL(blob);
                });
            }
            return JSON.stringify(result);
        } finally { db.close(); }
        """#
        // Select the result-bearing overload explicitly. In Swift 5 the optional
        // callback overload otherwise returns Void and an "as? String" always fails.
        let text: String = try await withCheckedThrowingContinuation { pending in
            view.callAsyncJavaScript(script, arguments:[:], in:nil, in:.page, completionHandler: { result in
                switch result {
                case .success(let value):
                    guard let string = value as? String else {
                        pending.resume(throwing:LedgerError("旧版数据库读取中断，请重试或从备份导入。"))
                        return
                    }
                    pending.resume(returning:string)
                case .failure(let error): pending.resume(throwing:error)
                }
            })
        }
        return text.isEmpty ? nil : Data(text.utf8)
    }
}
