import Foundation
import WebKit
import HammertimeCore

struct StageConsoleErrorEntry: Identifiable, Sendable, Equatable {
    let id = UUID()
    let message: String
    let source: String?
    let line: Int?
    let stack: String?
    let timestamp: Date

    var formattedForAgent: String {
        var lines: [String] = ["Browser runtime error: \(message)"]
        if let source, !source.isEmpty {
            if let line, line > 0 {
                lines.append("Source: \(source):\(line)")
            } else {
                lines.append("Source: \(source)")
            }
        }
        if let stack, !stack.isEmpty {
            let trimmedStack = stack.split(separator: "\n").prefix(8).joined(separator: "\n")
            lines.append("Stack:\n\(trimmedStack)")
        }
        return StageTargetValidator.sanitizeBridgeText(lines.joined(separator: "\n"))
    }
}

struct StageDOMInspectEntry: Sendable, Equatable {
    let selector: String
    let width: Int
    let height: Int
    let textSnippet: String

    var formattedForAgent: String {
        var out = "@dom:\(selector) (\(width)x\(height))"
        let cleanText = textSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanText.isEmpty {
            out += " \"\(cleanText)\""
        }
        return StageTargetValidator.sanitizeBridgeText(out) + " "
    }
}

enum StageBridgeEvent: Sendable, Equatable {
    case consoleError(StageConsoleErrorEntry)
    case domInspect(StageDOMInspectEntry)
}

@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: (any WKScriptMessageHandler)?

    init(delegate: any WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

enum StageBridgeScript {
    static let handlerName = "hammertimeStage"

    /// Injected at document start (main frame only). Captures console/runtime errors and exposes a dormant opt-in DOM inspector.
    static let scriptSource: String = """
    (function() {
      if (window.__htStageBridgeInstalled) return;
      window.__htStageBridgeInstalled = true;
      window.__htInspectEnabled = false;

      function post(payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName)) {
            window.webkit.messageHandlers.\(handlerName).postMessage(payload);
          }
        } catch (_) {}
      }

      function serializeArg(arg) {
        if (arg === null) return 'null';
        if (arg === undefined) return 'undefined';
        if (arg instanceof Error) return arg.stack || arg.message || String(arg);
        if (typeof arg === 'object') {
          try { return JSON.stringify(arg).slice(0, 1024); } catch (_) { return String(arg); }
        }
        return String(arg);
      }

      var origError = console.error;
      console.error = function() {
        try {
          var parts = [];
          for (var i = 0; i < arguments.length; i++) parts.push(serializeArg(arguments[i]));
          post({ kind: 'console_error', message: parts.join(' ').slice(0, 4096), source: location.href, line: 0, stack: '' });
        } catch (_) {}
        return origError.apply(console, arguments);
      };

      window.addEventListener('error', function(ev) {
        post({
          kind: 'console_error',
          message: String(ev.message || 'Uncaught error').slice(0, 4096),
          source: String(ev.filename || location.href).slice(0, 512),
          line: Number(ev.lineno || 0),
          stack: (ev.error && ev.error.stack) ? String(ev.error.stack).slice(0, 4096) : ''
        });
      });

      window.addEventListener('unhandledrejection', function(ev) {
        var r = ev.reason;
        post({
          kind: 'console_error',
          message: ('Unhandled rejection: ' + serializeArg(r)).slice(0, 4096),
          source: location.href,
          line: 0,
          stack: (r && r.stack) ? String(r.stack).slice(0, 4096) : ''
        });
      });

      var overlay = null;
      function ensureOverlay() {
        if (overlay && overlay.isConnected) return overlay;
        overlay = document.createElement('div');
        overlay.id = '__ht_dom_inspect_overlay';
        overlay.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;border:2px solid #3b82f6;background:rgba(59,130,246,0.12);border-radius:3px;display:none;transition:all 40ms ease;';
        if (document.documentElement) document.documentElement.appendChild(overlay);
        return overlay;
      }

      function computeSelector(el) {
        if (!el || el.nodeType !== 1) return 'unknown';
        if (el.id) return '#' + el.id;
        var parts = [];
        var cur = el;
        var depth = 0;
        while (cur && cur.nodeType === 1 && depth < 4) {
          var tag = cur.tagName.toLowerCase();
          if (cur.id) { parts.unshift(tag + '#' + cur.id); break; }
          var cls = (typeof cur.className === 'string')
            ? cur.className.trim().split(/\\s+/).filter(Boolean).slice(0, 2).join('.')
            : '';
          parts.unshift(cls ? (tag + '.' + cls) : tag);
          cur = cur.parentElement;
          depth++;
        }
        return parts.join(' > ');
      }

      window.__htSetInspectMode = function(enabled) {
        window.__htInspectEnabled = !!enabled;
        if (!enabled && overlay) overlay.style.display = 'none';
      };

      document.addEventListener('mousemove', function(ev) {
        if (!window.__htInspectEnabled) return;
        var target = ev.target;
        if (!target || target === overlay) return;
        var rect = target.getBoundingClientRect();
        var box = ensureOverlay();
        box.style.display = 'block';
        box.style.left = rect.left + 'px';
        box.style.top = rect.top + 'px';
        box.style.width = rect.width + 'px';
        box.style.height = rect.height + 'px';
      }, true);

      document.addEventListener('click', function(ev) {
        if (!window.__htInspectEnabled) return;
        ev.preventDefault();
        ev.stopPropagation();
        var target = ev.target;
        if (!target || target === overlay) return;
        var rect = target.getBoundingClientRect();
        var snippet = String(target.innerText || target.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 120);
        post({
          kind: 'dom_inspect',
          selector: computeSelector(target).slice(0, 256),
          width: Math.round(rect.width),
          height: Math.round(rect.height),
          text: snippet
        });
      }, true);
    })();
    """

    static func parse(body: Any) -> StageBridgeEvent? {
        guard let dict = body as? [String: Any],
              let kind = dict["kind"] as? String else {
            return nil
        }
        switch kind {
        case "console_error":
            let rawMsg = (dict["message"] as? String) ?? "Runtime error"
            let message = StageTargetValidator.sanitizeBridgeText(rawMsg, maxBytes: 4_096)
            let rawSource = dict["source"] as? String
            let source = rawSource.map { StageTargetValidator.sanitizeBridgeText($0, maxBytes: 512) }
            let line = dict["line"] as? Int
            let rawStack = dict["stack"] as? String
            let stack = rawStack.flatMap { s -> String? in
                let cleaned = StageTargetValidator.sanitizeBridgeText(s, maxBytes: 4_096)
                return cleaned.isEmpty ? nil : cleaned
            }
            return .consoleError(
                StageConsoleErrorEntry(
                    message: message,
                    source: source,
                    line: line,
                    stack: stack,
                    timestamp: Date()
                )
            )

        case "dom_inspect":
            let rawSel = (dict["selector"] as? String) ?? "element"
            let selector = StageTargetValidator.sanitizeBridgeText(rawSel, maxBytes: 256)
            let width = dict["width"] as? Int ?? 0
            let height = dict["height"] as? Int ?? 0
            let rawText = (dict["text"] as? String) ?? ""
            let snippet = StageTargetValidator.sanitizeBridgeText(rawText, maxBytes: 256)
            return .domInspect(
                StageDOMInspectEntry(
                    selector: selector,
                    width: width,
                    height: height,
                    textSnippet: snippet
                )
            )

        default:
            return nil
        }
    }
}
