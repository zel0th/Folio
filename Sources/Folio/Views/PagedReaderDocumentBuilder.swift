import Foundation

/// A chapter is paginated in its own CSS context, beside its original resources.
/// Only this generated wrapper is changed; EPUB documents remain untouched.
enum PagedReaderDocumentBuilder {
    struct Output: Sendable {
        let sourceURL: URL
        let wrapperURL: URL
        func removeGeneratedFiles() { try? FileManager.default.removeItem(at: wrapperURL) }
    }

    static func build(rootURL: URL, sourceURL: URL, style: EPUBReaderStyle, token: String) throws -> Output {
        guard !token.isEmpty, token.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" }) else {
            throw ReaderDocumentBuilder.BuildError.invalidToken
        }
        let prefix = ReaderDocumentBuilder.canonicalPath(rootURL) + "/"
        guard sourceURL.isFileURL, ReaderDocumentBuilder.canonicalPath(sourceURL).hasPrefix(prefix),
              let original = ReaderDocumentBuilder.decode(try Data(contentsOf: sourceURL)) else {
            throw ReaderDocumentBuilder.BuildError.invalidChapter
        }
        try Task.checkCancellation()
        let wrapper = sourceURL.deletingLastPathComponent().appendingPathComponent(".folio-paged-\(token).html")
        do {
            try document(original: original, style: style).write(to: wrapper, atomically: true, encoding: .utf8)
            try Task.checkCancellation()
            return Output(sourceURL: sourceURL, wrapperURL: wrapper)
        } catch {
            try? FileManager.default.removeItem(at: wrapper)
            throw error
        }
    }

    static func document(original: String, style: EPUBReaderStyle) -> String {
        """
        <!doctype html><html data-folio-font="\(min(36, max(12, style.fontSize)))" data-folio-dark="\(style.dark ? "1" : "0")">
        <head><meta charset="utf-8">\(ReaderDocumentBuilder.policy())</head>
        <body><div id="folio-paged-viewport"><div id="folio-paged-content">\(original)</div></div>
        <style>
        html, body { box-sizing:border-box !important; margin:0 !important; padding:0 !important;
          width:100% !important; height:100% !important; min-height:0 !important; max-width:none !important;
          overflow:hidden !important; background:var(--folio-background,#fbfaf7) !important;
          color:var(--folio-foreground,#242321) !important; }
        #folio-paged-viewport { position:fixed !important; inset:0 !important; overflow:hidden !important;
          padding:32px var(--folio-gutter,40px) !important; box-sizing:border-box !important; }
        #folio-paged-content { box-sizing:border-box !important; margin:0 !important; padding:0 !important;
          width:var(--folio-width,500px) !important; height:var(--folio-height,500px) !important;
          min-height:0 !important; max-width:none !important; max-height:none !important;
          column-width:var(--folio-width,500px) !important; column-gap:var(--folio-gap,80px) !important;
          column-fill:auto !important; column-count:auto !important; overflow:visible !important;
          font-family:Georgia,'Times New Roman',serif !important;
          font-size:var(--folio-font,19px) !important; line-height:1.65 !important;
          color:var(--folio-foreground,#242321) !important; background:transparent !important;
          overflow-wrap:anywhere; will-change:transform; }
        #folio-paged-content p, #folio-paged-content li, #folio-paged-content div,
        #folio-paged-content span, #folio-paged-content blockquote {
          color:inherit !important; background-color:transparent !important;
          font-family:inherit !important; font-size:1em !important; line-height:inherit !important;
          max-width:100% !important; }
        #folio-paged-content h1, #folio-paged-content h2, #folio-paged-content h3 { break-after:avoid; }
        #folio-paged-content img, #folio-paged-content svg {
          max-width:100% !important; max-height:var(--folio-height,500px) !important;
          height:auto !important; object-fit:contain; break-inside:avoid; }
        #folio-paged-content table { max-width:100% !important; }
        #folio-paged-content pre { white-space:pre-wrap !important; overflow-wrap:anywhere; }
        #folio-paged-content a { color:var(--folio-link,#a84700) !important; }
        </style></body></html>
        """
    }

    /// Runs only in WKContentWorld.defaultClient. Book scripts remain disabled.
    static let clientScript = #"""
    (() => {
      const content = document.getElementById('folio-paged-content');
      if (!content || window !== window.top) return;
      const send = body => window.webkit.messageHandlers.folioPages.postMessage(body);
      let page = 0, count = 1, stride = 1, gutter = 40, ready = false, rtl = false, resizeTimer = 0;
      let wheelAmount = 0, wheelTimer = 0, lastWheelTurn = 0;
      const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
      const announce = () => send({type:'position',page:page + 1,count,rtl});
      const go = (target, animated = false) => {
        if (!Number.isFinite(target)) return;
        page = Math.max(0,Math.min(count - 1,Math.floor(target)));
        content.style.transition = animated && !reducedMotion.matches ? 'transform 160ms ease-out' : 'none';
        content.style.transform = `translateX(${(rtl ? 1 : -1) * page * stride}px)`;
        window.scrollTo(0,0);
        announce();
      };
      const capture = () => {
        if (!ready) return null;
        const selection = document.caretRangeFromPoint?.(rtl ? stride - gutter - 8 : gutter + 8,40);
        return selection && content.contains(selection.startContainer) ? selection.cloneRange() : null;
      };
      const rectPage = (rect, offset = 0) => Math.floor(((rtl ? stride - gutter - rect.right : rect.left - gutter) + offset + 1) / stride);
      const layout = (anchor = capture()) => {
        const progress = count > 1 ? page / (count - 1) : 0;
        stride = Math.max(160,window.innerWidth);
        gutter = Math.min(54,Math.max(20,stride * 0.06));
        const style = document.documentElement.style;
        style.setProperty('--folio-gutter',gutter + 'px');
        style.setProperty('--folio-gap',(2 * gutter) + 'px');
        style.setProperty('--folio-width',(stride - 2 * gutter) + 'px');
        style.setProperty('--folio-height',Math.max(100,window.innerHeight - 64) + 'px');
        content.style.transition = 'none';
        content.style.transform = 'none';
        rtl = getComputedStyle(content).direction === 'rtl';
        // RTL columns extend left of the element; measuring the text fragments
        // also covers engines that exclude negative overflow from scrollWidth.
        const range = document.createRange(); range.selectNodeContents(content);
        let extent = content.scrollWidth;
        for (const rect of range.getClientRects()) {
          extent = Math.max(extent,rtl ? stride - gutter - rect.left : rect.right - gutter);
        }
        count = Math.max(1,Math.ceil((extent + 2 * gutter - 1) / stride));
        let target = Math.round(progress * (count - 1));
        if (anchor && anchor.startContainer.isConnected) {
          const rect = anchor.getBoundingClientRect();
          if (Number.isFinite(rect.left)) target = rectPage(rect);
        }
        go(target);
        ready = true;
      };
      const applyStyle = (font,dark) => {
        const style = document.documentElement.style;
        style.setProperty('--folio-font',Math.max(12,Math.min(36,Number.isFinite(Number(font)) ? Number(font) : 19)) + 'px');
        style.setProperty('--folio-background',dark ? '#202020' : '#fbfaf7');
        style.setProperty('--folio-foreground',dark ? '#e5e2db' : '#242321');
        style.setProperty('--folio-link',dark ? '#ffb060' : '#a84700');
        style.colorScheme = dark ? 'dark' : 'light';
      };
      window.__folioPagedSetStyle = (font,dark) => {
        const anchor = capture(); applyStyle(font,dark); layout(anchor);
      };
      window.__folioPagedGo = (target,animated = false) => { go(target,animated); return page + 1; };
      window.__folioPagedTarget = (fragment,last,progress = null) => {
        if (last) { go(count - 1); return; }
        if (Number.isFinite(progress)) { go(Math.round(progress * (count - 1))); return; }
        const element = fragment ? (document.getElementById(fragment) || document.getElementsByName(fragment)[0]) : null;
        if (!element) { go(0); return; }
        const rect = element.getClientRects()[0] || element.getBoundingClientRect();
        go(rectPage(rect,page * stride));
      };
      window.__folioPagedMetrics = () => ({page:page + 1,count,stride,rtl,width:window.innerWidth,height:window.innerHeight});
      const turn = delta => {
        if (delta !== -1 && delta !== 1) return;
        if ((delta < 0 && page === 0) || (delta > 0 && page === count - 1)) send({type:'boundary',delta});
        else go(page + delta,true);
      };
      window.__folioPagedTurn = turn;
      const editable = target => target?.closest?.('input,textarea,select,[contenteditable="true"]');
      window.addEventListener('keydown',event => {
        if (editable(event.target) || event.metaKey || event.ctrlKey || event.altKey) return;
        let delta = 0;
        if (event.key === 'ArrowRight') delta = rtl ? -1 : 1;
        if (event.key === 'ArrowLeft') delta = rtl ? 1 : -1;
        if (event.key === 'PageDown' || (event.key === ' ' && !event.shiftKey)) delta = 1;
        if (event.key === 'PageUp' || (event.key === ' ' && event.shiftKey)) delta = -1;
        if (delta) { event.preventDefault(); turn(delta); }
      });
      window.addEventListener('wheel',event => {
        if (editable(event.target) || event.ctrlKey || Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return;
        event.preventDefault();
        if (Date.now() - lastWheelTurn < 380) return;
        wheelAmount += event.deltaX;
        clearTimeout(wheelTimer); wheelTimer = setTimeout(() => {wheelAmount = 0;},160);
        if (Math.abs(wheelAmount) >= 35) { turn(Math.sign(wheelAmount) * (rtl ? -1 : 1)); wheelAmount = 0; lastWheelTurn = Date.now(); }
      },{passive:false});
      window.addEventListener('click',event => {
        const link = event.target?.closest?.('a[href]');
        if (!link) return;
        event.preventDefault(); send({type:'link',url:link.href});
      });
      const schedule = () => { clearTimeout(resizeTimer); resizeTimer = setTimeout(() => layout(),50); };
      window.addEventListener('resize',schedule);
      window.addEventListener('load',schedule,true);
      if (document.fonts) document.fonts.ready.then(schedule);
      applyStyle(document.documentElement.dataset.folioFont,document.documentElement.dataset.folioDark === '1');
      layout();
      send({type:'ready'});
    })();
    """#
}
