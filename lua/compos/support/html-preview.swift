// Static HTML bytes on stdin, PNG on stdout, total page count on stderr.
// Rendering uses no window, profile, page scripts or disk-based document.
import AppKit
import WebKit

let args = CommandLine.arguments
guard (args.count == 4 || args.count == 5),
      let width = Int(args[1]), (1...4096).contains(width),
      let height = Int(args[2]), (1...4096).contains(height), width * height <= 4_194_304,
      let page = Int(args[3]), (1...512).contains(page) else { exit(2) }
let bgHex: String?
let bgColor: (CGFloat, CGFloat, CGFloat)?
if args.count == 5 {
    let bytes = Array(args[4].utf8)
    guard bytes.count == 7, bytes[0] == 0x23,
          bytes[1...6].allSatisfy({
              (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0)
          }),
          let rgb = UInt32(String(decoding: bytes[1...6], as: UTF8.self), radix: 16) else { exit(2) }
    bgHex = args[4]
    bgColor = (
        CGFloat((rgb >> 16) & 0xff) / 255.0,
        CGFloat((rgb >> 8) & 0xff) / 255.0,
        CGFloat(rgb & 0xff) / 255.0
    )
} else {
    bgHex = nil
    bgColor = nil
}
alarm(8)
let limit = 2 * 1024 * 1024
let input = FileHandle.standardInput.readData(ofLength: limit + 1)
guard !input.isEmpty, input.count <= limit, !input.contains(0),
      let html = String(data: input, encoding: .utf8) else { exit(2) }

// Keep framework diagnostics separate from the page-count channel.
let output = dup(STDERR_FILENO)
guard output >= 0, freopen("/dev/null", "w", stderr) != nil else { exit(1) }
let count = FileHandle(fileDescriptor: output, closeOnDealloc: true)

final class Preview: NSObject, WKNavigationDelegate {
    private var first = true
    let page: Int
    let bg: (CGFloat, CGFloat, CGFloat)?

    init(page: Int, bg: (CGFloat, CGFloat, CGFloat)?) {
        self.page = page
        self.bg = bg
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let initial = first && action.targetFrame?.isMainFrame == true &&
            action.request.url?.absoluteString == "about:blank"
        first = false
        decisionHandler(initial ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { exit(1) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A WKSnapshotConfiguration only covers the visible screen. WebKit's
        // PDF gives the full document height without injecting JavaScript.
        let width = Int(webView.bounds.width)
        let height = Int(webView.bounds.height)
        webView.createPDF(configuration: WKPDFConfiguration()) { [page, bg] result in
            guard let data = try? result.get(), data.count <= 64 * 1024 * 1024,
                  let provider = CGDataProvider(data: data as CFData),
                  let doc = CGPDFDocument(provider), (1...512).contains(doc.numberOfPages) else { exit(1) }
            // WebKit splits long documents every 14,400 points. A single
            // terminal viewport can straddle two of these PDF sheets.
            let sheets = (1...doc.numberOfPages).compactMap { doc.page(at: $0) }
            let total = sheets.reduce(CGFloat.zero) { $0 + $1.getBoxRect(.mediaBox).height }
            guard sheets.count == doc.numberOfPages, total > 0, total <= CGFloat(height * 512),
                  let context = CGContext(data: nil, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
            let pages = Int(ceil(total / CGFloat(height)))
            let bottom = CGFloat(height * min(page, pages))
            if let bg {
                context.setFillColor(red: bg.0, green: bg.1, blue: bg.2, alpha: 1)
            } else {
                context.setFillColor(gray: 1, alpha: 1)
            }
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var offset = CGFloat.zero
            for sheet in sheets {
                let bounds = sheet.getBoxRect(.mediaBox)
                if offset < bottom && offset + bounds.height > bottom - CGFloat(height) {
                    context.saveGState()
                    context.translateBy(x: -bounds.minX, y: bottom - offset - bounds.maxY)
                    context.clip(to: bounds)
                    context.drawPDFPage(sheet)
                    context.restoreGState()
                }
                offset += bounds.height
            }
            guard let image = context.makeImage(),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { exit(1) }
            FileHandle.standardOutput.write(png)
            count.write(Data("\(pages)\n".utf8))
            exit(0)
        }
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
let config = WKWebViewConfiguration()
config.websiteDataStore = .nonPersistent()
config.defaultWebpagePreferences.allowsContentJavaScript = false
config.preferences.javaScriptCanOpenWindowsAutomatically = false
config.mediaTypesRequiringUserActionForPlayback = .all
let delegate = Preview(page: page, bg: bgColor)
let view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
view.navigationDelegate = delegate
let bgStyle = bgHex.map { "<style>html{background:\($0);}</style>\n" } ?? ""
let policy = """
<!doctype html><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<meta http-equiv="x-dns-prefetch-control" content="off">
""" + bgStyle
// CSP alone does not prevent speculative <link rel=preconnect> connections.
// Install a WebKit content blocker before parsing any untrusted markup.
let rules = """
[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
 {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
 {"trigger":{"url-filter":"^about:blank$"},"action":{"type":"ignore-previous-rules"}}]
"""
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
do {
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
} catch { exit(1) }
guard let store = WKContentRuleListStore(url: tmp) else { exit(1) }
store.compileContentRuleList(forIdentifier: "LocalOnly", encodedContentRuleList: rules) { list, _ in
    try? FileManager.default.removeItem(at: tmp)
    guard let list else { exit(1) }
    view.configuration.userContentController.add(list)
    view.loadHTMLString(policy + html, baseURL: nil)
}
RunLoop.main.run()
