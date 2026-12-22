import Foundation

struct EPUBReaderStyle: Equatable, Sendable {
    var fontSize: Double
    var dark: Bool
}

/// Generated files live only in the private preview directory. Each chapter
/// keeps its own document/CSS context and its original relative resource base.
enum ReaderDocumentBuilder {
    struct Chapter: Sendable {
        let sourceURL: URL
        let wrapperURL: URL
        let index: Int
    }
    struct Output: Sendable {
        let shellURL: URL
        let chapters: [Chapter]
        var generatedURLs: [URL] { chapters.map(\.wrapperURL) + [shellURL] }
        func removeGeneratedFiles() {
            for url in generatedURLs { try? FileManager.default.removeItem(at: url) }
        }
    }
    enum BuildError: Error { case invalidChapter, invalidToken }

    /// WebKit normalizes /var and /tmp aliases differently from Foundation.
    /// Compare canonical paths everywhere, including frame message identities.
    static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func build(rootURL: URL, chapters sources: [URL], style: EPUBReaderStyle, token: String) throws -> Output {
        guard !token.isEmpty, token.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }) else {
            throw BuildError.invalidToken
        }
        let rootPath = canonicalPath(rootURL)
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var chapters: [Chapter] = []
        let shellURL = rootURL.appendingPathComponent(".folio-reader-\(token).html")
        do {
            for (index, source) in sources.enumerated() {
                try Task.checkCancellation()
                guard source.isFileURL,
                      canonicalPath(source).hasPrefix(rootPrefix),
                      let text = decode(try Data(contentsOf: source)) else { throw BuildError.invalidChapter }
                let wrapper = source.deletingLastPathComponent().appendingPathComponent(".folio-read-\(token)-\(index).html")
                let chapter = Chapter(sourceURL: source, wrapperURL: wrapper, index: index)
                chapters.append(chapter)
                try wrap(text, style: style, continuous: true).write(to: wrapper, atomically: true, encoding: .utf8)
            }
            try shell(chapters: chapters, style: style).write(to: shellURL, atomically: true, encoding: .utf8)
            return Output(shellURL: shellURL, chapters: chapters)
        } catch {
            for chapter in chapters { try? FileManager.default.removeItem(at: chapter.wrapperURL) }
            try? FileManager.default.removeItem(at: shellURL)
            throw error
        }
    }

    static func decode(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func policy(allowsFrames: Bool = false) -> String {
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src file: data:; style-src 'unsafe-inline' file:; font-src file: data:; script-src 'none'; connect-src 'none'; media-src 'none'; object-src 'none'; frame-src \(allowsFrames ? "file:" : "'none'"); base-uri 'none'; form-action 'none'\">"
    }

    static func wrap(_ original: String, style: EPUBReaderStyle?, continuous: Bool = false) -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\">\(policy())</head><body>\(original)\(style.map { readingCSS($0, continuous: continuous) } ?? "")</body></html>"
    }

    static func readingCSS(_ style: EPUBReaderStyle, continuous: Bool) -> String {
        let size = min(36, max(12, style.fontSize))
        let background = style.dark ? "#202020" : "#fbfaf7"
        let foreground = style.dark ? "#e5e2db" : "#242321"
        let link = style.dark ? "#ffb060" : "#a84700"
        return """
        <style>
        :root { color-scheme: \(style.dark ? "dark" : "light"); }
        html { background: \(background) !important; \(continuous ? "height: auto !important; min-height: 0 !important; overflow: hidden !important;" : "") }
        body { box-sizing: border-box !important; width: auto !important; max-width: 48rem !important;
            \(continuous ? "height: auto !important; min-height: 0 !important; overflow: visible !important;" : "min-height: 95vh;")
            margin: 0 auto !important; padding: 38px 36px 70px !important;
            background: \(background) !important; color: \(foreground) !important;
            font-family: Georgia, 'Times New Roman', serif !important; font-size: \(size)px !important;
            line-height: 1.75 !important; overflow-wrap: break-word; }
        body p, body li, body div, body span, body blockquote { color: inherit !important; background-color: transparent !important;
            font-family: inherit !important; font-size: 1em !important; line-height: inherit !important; }
        body img, body svg { max-width: 100% !important; height: auto !important; }
        body table { max-width: 100% !important; }
        body pre { white-space: pre-wrap; overflow-wrap: anywhere; }
        body a { color: var(--folio-link, \(link)) !important; }
        </style>
        """
    }

    static func shell(chapters: [Chapter], style: EPUBReaderStyle) -> String {
        let background = style.dark ? "#202020" : "#fbfaf7"
        let frames = chapters.map {
            "<iframe id=\"folio-chapter-\($0.index)\" data-folio-index=\"\($0.index)\" data-folio-source=\"\(escape($0.wrapperURL.standardizedFileURL.resolvingSymlinksInPath().absoluteString))\" title=\"\(escape($0.sourceURL.lastPathComponent))\" scrolling=\"no\"></iframe>"
        }.joined(separator: "\n")
        return """
        <!doctype html><html><head><meta charset="utf-8">\(policy(allowsFrames: true))
        <style>html,body {margin:0;padding:0;background:\(background);color-scheme:\(style.dark ? "dark" : "light");overflow-anchor:none}
        iframe {display:block;border:0;width:100%;height:1200px;overflow:hidden;background:\(background)}</style>
        </head><body>\(frames)</body></html>
        """
    }

    /// Only Folio's isolated client world runs these scripts. EPUB JavaScript is
    /// disabled in WKWebpagePreferences and blocked independently by the CSP.
    static let clientScript = #"""
    (() => {
      const send = body => window.webkit.messageHandlers.folioReader.postMessage(body);
      const applyPalette = dark => {
        const background = dark ? '#202020' : '#fbfaf7';
        document.documentElement.style.colorScheme = dark ? 'dark' : 'light';
        document.documentElement.style.setProperty('background',background,'important');
        document.body.style.setProperty('background',background,'important');
        document.body.style.setProperty('color',dark ? '#e5e2db' : '#242321','important');
        document.body.style.setProperty('--folio-link',dark ? '#ffb060' : '#a84700');
      };
      if (window === window.top) {
        window.__folioReadSetStyle = (_,dark) => applyPalette(dark);
        const frames = Array.from(document.querySelectorAll('iframe[data-folio-index]'));
        const load = frame => { if (frame && !frame.hasAttribute('src')) frame.src = frame.dataset.folioSource; };
        const observer = new IntersectionObserver(entries => {
          for (const item of entries) if (item.isIntersecting) { load(item.target); observer.unobserve(item.target); }
        }, {rootMargin:'2500px 0px'});
        for (const frame of frames) observer.observe(frame);
        // Keep a chapter-local position as earlier lazy frames expand. A
        // programmatic scroll must not replace the restored character with
        // the beginning of its newly wrapped line.
        let pin = null, stamp = 0, programmedY = null;
        const align = () => {
          if (!pin) return;
          const frame = frames[pin.index];
          window.scrollTo(0, window.scrollY + frame.getBoundingClientRect().top + pin.y);
          programmedY = window.scrollY;
        };
        window.__folioReadGo = index => {
          const frame = frames[index]; if (!frame) return false;
          load(frame);
          window.__folioReadAnchor(index,0);
          return true;
        };
        window.__folioReadHeight = (index, height, y) => {
          const frame = frames[index]; if (!frame) return;
          const before = frame.getBoundingClientRect();
          const difference = height - before.height;
          frame.style.height = height + 'px';
          if (pin) {
            if (pin.index === index && Number.isFinite(y)) pin.y = y;
            align();
          } else if (before.bottom <= 0 && Math.abs(difference) > 1) {
            window.scrollBy(0, difference);
          }
        };
        window.__folioReadAnchor = (index, y) => {
          if (!frames[index] || !Number.isFinite(y)) return;
          stamp++;
          pin = {index,y};
          align();
        };
        window.__folioReadPin = (index, y, token) => {
          if (stamp === token && frames[index] && Number.isFinite(y)) pin = {index,y};
        };
        const visibleIndex = () => {
          let lo = 0, hi = frames.length;
          while (lo + 1 < hi) {
            const mid = Math.floor((lo + hi) / 2);
            if (frames[mid].getBoundingClientRect().top <= 70) lo = mid; else hi = mid;
          }
          return lo;
        };
        const position = index => {
          const frame = frames[index];
          if (!frame) return;
          const rect = frame.getBoundingClientRect();
          load(frame);
          send({type:'position',index,stamp:++stamp,top:-rect.top,bottom:innerHeight-rect.top});
        };
        window.__folioReadFrameReady = index => {
          if (!pin && visibleIndex() === index) position(index);
        };
        window.__folioReadMetrics = () => {
          const index = pin?.index ?? visibleIndex();
          return {index,top:frames[index]?.getBoundingClientRect().top,y:pin?.y,scrollY,height:innerHeight};
        };
        window.addEventListener('resize',align);
        window.addEventListener('scroll', () => {
          if (programmedY !== null && Math.abs(programmedY - window.scrollY) < 0.5) return;
          programmedY = null;
          pin = null;
          position(visibleIndex());
        }, {passive:true});
        for (const event of ['wheel','touchstart','pointerdown','keydown']) {
          window.addEventListener(event, () => send({type:'interaction'}), {passive:true});
        }
        send({type:'shellReady'});
      } else {
        const engine = window.__folioTextAnchor(document.body);
        engine.bind(selection => send({type:"selection",selection}));
        let retained = null, inset = 0, previous = -1, previousY = null, scheduled = false;
        const anchorTop = () => retained?.startContainer.isConnected
          ? retained.getBoundingClientRect().top + window.scrollY : null;
        const anchoredY = () => {
          const top = anchorTop();
          return top === null ? null : Math.max(0,top - inset);
        };
        const capture = (top,bottom) => engine.capture({
          left:0,right:innerWidth,top:Math.max(0,top),bottom
        },getComputedStyle(document.body).direction === 'rtl');
        const remember = (range,y) => {
          retained = range;
          inset = (anchorTop() ?? y) - y;
          previousY = anchoredY();
          return {anchor:engine.encode(range),y};
        };
        window.__folioReadLocation = () => ({anchor:engine.encode(retained),y:anchoredY()});
        window.__folioReadCapture = (top,bottom) => remember(capture(top,bottom),top);
        window.__folioReadTarget = (fragment,anchor) => {
          const range = anchor ? engine.resolve(anchor) : null;
          if (range) return remember(range,Math.max(0,range.getBoundingClientRect().top + window.scrollY - 12));
          const element = fragment ? (document.getElementById(fragment) || document.getElementsByName(fragment)[0]) : null;
          const y = element ? Math.max(0, element.getBoundingClientRect().top + window.scrollY) : 0;
          return remember(capture(y,y + 600),y);
        };
        const measure = () => {
          scheduled = false;
          if (!document.body) return;
          const body = document.body.getBoundingClientRect();
          let height = Math.ceil(body.height + Math.max(0, body.top) + window.scrollY);
          for (const element of document.body.children) {
            if (element.tagName !== 'STYLE' && element.tagName !== 'SCRIPT') {
              height = Math.max(height, Math.ceil(element.getBoundingClientRect().bottom + window.scrollY));
            }
          }
          height = Math.max(1, height);
          const y = anchoredY();
          if (height !== previous || y !== previousY) {
            previous = height;
            previousY = y;
            send({type:'height',height,y});
          }
        };
        const schedule = () => { if (!scheduled) {scheduled=true;setTimeout(measure,16);} };
        new ResizeObserver(schedule).observe(document.body);
        window.addEventListener('load', schedule);
        window.addEventListener('resize', schedule);
        if (document.fonts) document.fonts.ready.then(schedule);
        window.__folioReadSetStyle = (font,dark) => {
          applyPalette(dark);
          document.body.style.setProperty('font-size',Math.min(36,Math.max(12,font))+'px','important');
          measure();
        };
        for (const event of ['wheel','touchstart','pointerdown','keydown']) {
          window.addEventListener(event, () => send({type:'interaction'}), {passive:true});
        }
        measure();
        send({type:'chapterReady'});
      }
    })();
    """#
}
