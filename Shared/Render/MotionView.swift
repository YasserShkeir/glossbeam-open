import SwiftUI
import WebKit

/// An animated explanation. Claude writes a small self-contained HTML
/// document; it plays here in a web view that has no network and cannot
/// navigate anywhere.
struct MotionBlock: View {
    let html: String
    let isOpen: Bool

    @State private var replay = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if isOpen {
                    MotionPlaceholder(progress: html.count)
                } else {
                    MotionWebView(html: html, replay: replay)
                }
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .frame(maxWidth: .infinity)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            HStack(spacing: 16) {
                Label("Animated explanation", systemImage: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.markerText)
                Spacer()
                Group {
                    Button {
                        replay += 1
                    } label: {
                        Label("Replay", systemImage: "arrow.counterclockwise")
                    }
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.inkSoft)
                .buttonStyle(.plain)
                .disabled(isOpen)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline))
    }
}

private struct MotionPlaceholder: View {
    let progress: Int
    @State private var sweep = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.raised).frame(width: 120, height: 6)
                Capsule().fill(Theme.marker).frame(width: 44, height: 6)
                    .offset(x: sweep ? 76 : 0)
            }
            .onAppear {
                // The wait is said in words below; with Reduce Motion on, the bar stays still.
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { sweep = true }
            }
            Text("Drawing the animation…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.inkFaint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private typealias PlatformRepresentable = NSViewRepresentable

struct MotionWebView: PlatformRepresentable {
    let html: String
    let replay: Int
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        view.allowsLinkPreview = false
        view.navigationDelegate = coordinator
        return view
    }

    private func load(_ view: WKWebView, _ coordinator: Coordinator) {
        let dark = colorScheme == .dark
        let key = "\(replay)|\(dark)|\(html.hashValue)"
        guard coordinator.loaded != key else { return }
        coordinator.loaded = key
        coordinator.allowNext = true
        view.loadHTMLString(MotionDocument.wrap(html, dark: dark), baseURL: nil)
    }

    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) { load(view, context.coordinator) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""
        var allowNext = false

        /// Only the document Glossbeam loads itself is allowed. Whatever the
        /// animation's own script tries, it cannot take the view elsewhere.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if allowNext, navigationAction.targetFrame?.isMainFrame == true {
                allowNext = false
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}

enum MotionDocument {
    /// Puts Glossbeam's own head in front of the model's document: a content
    /// security policy that blocks every network load, the theme colours, and
    /// a layout that centres the stage.
    static func wrap(_ html: String, dark: Bool) -> String {
        var body = html
        if let doctype = body.range(of: "<!doctype[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            body.removeSubrange(doctype)
        }
        let variables = dark
            ? "--fg:#F3F1EC;--muted:#8F8E89;--surface:#1F2024;--accent:#FFD84D;--accent2:#7AB3FF;--good:#5BD778;--bad:#FF7B72;"
            : "--fg:#1A1A1E;--muted:#7C7D84;--surface:#F1EDE5;--accent:#E0A800;--accent2:#1F6FEB;--good:#1E8E3E;--bad:#C5221F;"
        return """
        <!doctype html>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>
        :root{color-scheme:\(dark ? "dark" : "light");\(variables)}
        html,body{margin:0;padding:0;width:100%;height:100%;background:transparent;color:var(--fg);font:15px -apple-system,system-ui,sans-serif;overflow:hidden;-webkit-user-select:none;-webkit-touch-callout:none}
        body{display:flex;align-items:center;justify-content:center}
        svg,canvas{display:block;width:100%;height:100%;max-width:100vw;max-height:100vh}
        </style>
        \(body)
        """
    }
}
