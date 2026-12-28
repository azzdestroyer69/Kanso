import SwiftUI
import WebKit
import PDFKit
import UIKit

@main
struct KansoApp: App {
    var body: some Scene {
        WindowGroup {
            KansoRoot()
        }
    }
}

struct KansoRoot: View {
    @State private var graphite = false

    var body: some View {
        let ink = graphite ? (35.0, 35.0, 37.0) : (250.0, 251.0, 248.0)
        Workspace(onTheme: { graphite = $0 })
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .background(Color(.sRGB, red: ink.0 / 255, green: ink.1 / 255,
                              blue: ink.2 / 255, opacity: 1).ignoresSafeArea())
            .preferredColorScheme(graphite ? .dark : .light)
    }
}

struct Workspace: UIViewControllerRepresentable {
    let onTheme: (Bool) -> Void
    func makeUIViewController(context: Context) -> Desk {
        let controller = Desk()
        controller.onTheme = onTheme
        return controller
    }
    func updateUIViewController(_ controller: Desk, context: Context) {}
}

final class Desk: UIViewController, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
    var onTheme: ((Bool) -> Void)?
    private var pdfFiles: [String: PDFDocument] = [:]
    private func showPage(_ token: String, _ number: Int) {
        var info: [String: Any] = ["token": token]
        if let pdf = pdfFiles[token], !pdf.isLocked, number > 0, number <= pdf.pageCount,
           let page = pdf.page(at: number - 1),
           let image = page.thumbnail(of: CGSize(width: 720, height: 960), for: .cropBox).pngData() {
            info["num"] = number
            info["total"] = pdf.pageCount
            info["image"] = "data:image/png;base64," + image.base64EncodedString()
        } else {
            info["error"] = "Cannot display this PDF. Check that it opens in Files and is not password protected."
        }
        web.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('kanso-page',{detail:info}));",
            arguments: ["info": info], in: nil, in: .page, completionHandler: nil)
    }

    private func openReader(_ pdf: PDFDocument, token: String, number: Int) {
        let reader = KansoReader()
        reader.pdf.document = pdf
        reader.initialPage = number
        reader.onClose = { [weak self] page in
            guard let self = self, self.pdfFiles[token] != nil else { return }
            self.showPage(token, page)
        }
        let nav = UINavigationController(rootViewController: reader)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }
    private var web: WKWebView!
    #if targetEnvironment(macCatalyst)
    private lazy var canvasPinch = UIPinchGestureRecognizer(target: self, action: #selector(magnify(_:)))
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
         shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return gestureRecognizer === canvasPinch
    }
    @objc private func magnify(_ sender: UIPinchGestureRecognizer) {
        let p = sender.location(in: web)
        let phase = sender.state == .began ? "begin" : (sender.state == .changed ? "move" : "end")
        let data: [String: Any] = ["phase":phase, "scale":Double(sender.scale), "cx":Double(p.x), "cy":Double(p.y)]
        web.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('kanso-magnify',{detail:payload}));",
            arguments: ["payload":data], in: nil, in: .page, completionHandler: nil)
    }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        let config = WKWebViewConfiguration()
        #if targetEnvironment(macCatalyst)
        config.userContentController.addUserScript(WKUserScript(source: "window.kansoPlatform='mac';", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #endif
        let script = """
        (() => {
          const send = obj => window.webkit.messageHandlers.kanso.postMessage(obj);
          document.addEventListener('DOMContentLoaded', () => {
            const style = document.createElement('style');
            style.textContent = `
              @media screen and (max-width:850px) {
                .writing .editor .desk { padding:0; background:var(--paper); }
                .writing .editor .paper {
                  margin:0; border-radius:0; box-shadow:none; max-width:none;
                  padding:25px clamp(19px, 6vw, 28px);
                }
              }`;
            document.head.appendChild(style);
            const syncTheme = () => send({kind:'theme', value:document.body.classList.contains('dark') ? 'dark' : 'light'});
            new MutationObserver(syncTheme).observe(document.body, {attributes:true, attributeFilter:['class']});
            syncTheme();
          }, {once:true});
          window.print = () => send({kind: 'print'});
          document.addEventListener('click', event => {
            const a = event.target.closest?.('a[download]');
            if (a && a.href.startsWith('blob:')) event.preventDefault();
          },true);
          const base = HTMLAnchorElement.prototype.click;
          HTMLAnchorElement.prototype.click = function() {
            if (this.download && this.href.startsWith('blob:')) {
              const request = new XMLHttpRequest();
              request.open('GET',this.href);
              request.onload = () => send({kind:'export',json:request.responseText,name:this.download});
              request.onerror = () => alert('Could not export this file.');
              request.send();
            } else { base.call(this); }
          };
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(self, name: "kanso")
        web = WKWebView(frame: .zero, configuration: config)
        #if targetEnvironment(macCatalyst)
        canvasPinch.isEnabled = false
        canvasPinch.cancelsTouchesInView = false
        canvasPinch.delegate = self
        view.addGestureRecognizer(canvasPinch)
        #endif
        web.uiDelegate = self
        web.navigationDelegate = self
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        view.addSubview(web)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: safe.topAnchor),
            web.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: safe.trailingAnchor)
        ])
        guard let file = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Web") else {
            fatalError("Missing Web/index.html")
        }
        web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.isFileURL || ["about","blob"].contains(url.scheme ?? "") {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated && ["https","http"].contains(url.scheme ?? "") {
                UIApplication.shared.open(url)
            }
        }
    }

    private func message(_ text: String, confirm: Bool, result: @escaping (Bool) -> Void) {
        let prompt = UIAlertController(title: "Kanso", message: text, preferredStyle: .alert)
        if confirm { prompt.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in result(false) }) }
        prompt.addAction(UIAlertAction(title: "OK", style: .default) { _ in result(true) })
        present(prompt, animated: true)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage text: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        message(text, confirm: false) { _ in completionHandler() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage text: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        message(text, confirm: true, result: completionHandler)
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, m.frameInfo.request.url?.isFileURL == true,
              let data = m.body as? [String:String] else { return }
        if let token = data["token"], let kind = data["kind"], kind.hasPrefix("pdf") {
            let number = Int(data["num"] ?? "") ?? 1
            switch kind {
            case "pdfOpen":
                let prefix = "data:application/pdf;base64,"
                if let raw = data["content"], raw.hasPrefix(prefix),
                   let bytes = Data(base64Encoded: String(raw.dropFirst(prefix.count))) {
                    pdfFiles[token] = PDFDocument(data: bytes)
                }
                showPage(token, 1)
            case "pdfPage": showPage(token, number)
            case "pdfFull":
                if let doc = pdfFiles[token], number >= 1, number <= doc.pageCount {
                    openReader(doc, token: token, number: number)
                }
            case "pdfClose": pdfFiles.removeValue(forKey: token)
            default: break
            }
            return
        }
        if data["kind"] == "board" {
            let active = data["value"] == "on"
            web.scrollView.pinchGestureRecognizer?.isEnabled = !active
            #if targetEnvironment(macCatalyst)
            canvasPinch.isEnabled = active
            #endif
            return
        }
        if data["kind"] == "theme" {
            onTheme?(data["value"] == "dark")
            return
        }
        let rect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        if data["kind"] == "print" {
            let printUI = UIPrintInteractionController.shared
            printUI.printFormatter = web.viewPrintFormatter()
            printUI.present(from: rect, in: view, animated: true, completionHandler: nil)
        } else if data["kind"] == "export", let raw = data["json"] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let proposed = (data["name"] ?? "") as NSString
            let safeName = proposed.lastPathComponent
            let file = folder.appendingPathComponent(safeName.hasPrefix("Kanso-") && safeName.hasSuffix(".json") ? safeName : "Kanso.json")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try raw.write(to: file, atomically: true, encoding: .utf8)
                let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                share.popoverPresentationController?.sourceView = view
                share.popoverPresentationController?.sourceRect = rect
                share.completionWithItemsHandler = { _,_,_,_ in try? FileManager.default.removeItem(at: folder) }
                present(share, animated: true)
            } catch { message(error.localizedDescription, confirm: false) { _ in } }
        }
    }
}

final class KansoReader: UIViewController {
    let pdf = PDFView()
    var initialPage = 1
    var onClose: ((Int) -> Void)?
    private var number: Int {
        guard let doc = pdf.document, let page = pdf.currentPage else { return initialPage }
        let index = doc.index(for: page)
        return index < doc.pageCount ? index + 1 : initialPage
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        pdf.displayMode = .singlePageContinuous
        pdf.displayDirection = .vertical
        pdf.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pdf)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            pdf.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            pdf.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            pdf.topAnchor.constraint(equalTo: guide.topAnchor),
            pdf.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(closePDF))
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)), name: .PDFViewPageChanged, object: pdf)
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pdf.autoScales = true
        if let page = pdf.document?.page(at: initialPage - 1) { pdf.go(to: page) }
        updatePage()
    }
    @objc private func pageChanged(_ event: Notification) { updatePage() }
    private func updatePage() {
        title = String(number) + " / " + String(pdf.document?.pageCount ?? 0)
    }
    @objc private func closePDF() {
        onClose?(number)
        dismiss(animated: true)
    }
}
