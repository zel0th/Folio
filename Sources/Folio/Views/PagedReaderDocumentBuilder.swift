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
        <body><template id="folio-paged-source">\(ReaderDocumentBuilder.escape(original))</template>
        <div id="folio-paged-viewport"><div id="folio-paged-clip"><div id="folio-paged-content" class="folio-paged-content"></div></div></div>
        <style id="folio-paged-style">
        html, body { box-sizing:border-box !important; margin:0 !important; padding:0 !important;
          width:100% !important; height:100% !important; min-height:0 !important; max-width:none !important;
          position:static !important; transform:none !important; border:0 !important;
          overflow:hidden !important; background:var(--folio-background,#fbfaf7) !important;
          color:var(--folio-foreground,#242321) !important; }
        #folio-paged-viewport { position:fixed !important; inset:0 !important; overflow:hidden !important;
          margin:0 !important; padding:0 !important; border:0 !important; box-sizing:border-box !important; }
        #folio-paged-viewport::after { content:''; pointer-events:none; position:absolute;
          left:50%; top:0; bottom:0; width:1px; opacity:var(--folio-spread,0);
          background:var(--folio-seam,rgba(36,35,33,.11)); }
        #folio-paged-clip { position:absolute !important; left:var(--folio-canvas-left,0px) !important;
          top:var(--folio-top,32px) !important; width:var(--folio-canvas-width,100%) !important;
          height:var(--folio-height,500px) !important; margin:0 !important; padding:0 !important;
          border:0 !important; overflow:hidden !important; direction:ltr !important;
          mask-image:linear-gradient(to right,transparent 0,transparent var(--folio-gutter,40px),
            black var(--folio-gutter,40px),black calc(var(--folio-stride,580px) - var(--folio-gutter,40px)),
            transparent calc(var(--folio-stride,580px) - var(--folio-gutter,40px)),transparent 100%);
          mask-size:var(--folio-stride,580px) 100%; mask-repeat:repeat-x; }
        .folio-paged-content { position:absolute !important; left:var(--folio-content-left,40px) !important; top:0 !important;
          box-sizing:border-box !important; margin:0 !important; padding:0 !important; border:0 !important;
          width:var(--folio-width,500px) !important; height:var(--folio-height,500px) !important;
          min-height:0 !important; max-width:none !important; max-height:none !important;
          column-width:var(--folio-width,500px) !important; column-gap:var(--folio-gap,80px) !important;
          column-fill:auto !important; column-count:auto !important; overflow:visible !important;
          font-family:Georgia,'Times New Roman',serif !important;
          font-size:var(--folio-font,19px) !important; line-height:1.65 !important;
          color:var(--folio-foreground,#242321) !important; background:transparent !important;
          overflow-wrap:anywhere !important; will-change:transform; }
        .folio-paged-content * { box-sizing:border-box !important; min-width:0 !important;
          max-width:100% !important; overflow-wrap:anywhere !important; }
        .folio-paged-content :is(p,li,div,span,blockquote,section,article,main,figure,figcaption,dd,dt) {
          color:inherit !important; background-color:transparent !important;
          font-family:inherit !important; font-size:1em !important; line-height:inherit !important;
          white-space:normal !important; }
        .folio-paged-content :is(p,div,section,article,main,figure,figcaption,blockquote,h1,h2,h3,h4,h5,h6,pre,table,ul,ol,dl) {
          position:static !important; float:none !important; transform:none !important;
          width:auto !important; height:auto !important; min-height:0 !important;
          margin-inline:0 !important; padding-inline:0 !important; text-indent:0 !important;
          overflow:visible !important; }
        .folio-paged-content :is(p,li) { orphans:2; widows:2; }
        .folio-paged-content :is(ul,ol) { padding-inline-start:1.8em !important; }
        .folio-paged-content :is(h1,h2,h3,h4,h5,h6) { break-after:avoid; line-height:1.25 !important; white-space:normal !important; }
        .folio-paged-content :is(img,svg,video) {
          max-width:100% !important; max-height:var(--folio-height,500px) !important;
          height:auto !important; object-fit:contain; break-inside:avoid; }
        .folio-paged-content table { table-layout:fixed !important; width:100% !important; }
        /* Fixed column/cell widths can force a table beyond its own 100% width. */
        .folio-paged-content :is(col,colgroup,th,td) { width:auto !important; }
        .folio-paged-content :is(td,th) { white-space:normal !important; }
        .folio-paged-content :is(pre,code) { white-space:pre-wrap !important; }
        .folio-paged-content a { color:var(--folio-link,#a84700) !important; }
        </style></body></html>
        """
    }

    /// Runs only in WKContentWorld.defaultClient. Book scripts remain disabled.
    static let clientScript = #"""
    (() => {
      const content = document.getElementById('folio-paged-content');
      if (!content || window !== window.top) return;
      // Parse the EPUB separately: nested html/body tags otherwise merge their
      // attributes into the shell and can silently replace its page bounds.
      const source = document.getElementById('folio-paged-source');
      const book = new DOMParser().parseFromString(source.content.textContent,'text/html');
      const readerStyle = document.getElementById('folio-paged-style');
      for (const style of book.querySelectorAll('style,link[rel="stylesheet"]')) readerStyle.before(style);
      for (const attribute of ['lang','dir']) {
        const value = book.body.getAttribute(attribute) || book.documentElement.getAttribute(attribute);
        if (value) document.documentElement.setAttribute(attribute,value);
      }
      while (book.body.firstChild) content.append(book.body.firstChild);
      source.remove();
      const anchors = window.__folioTextAnchor(content);
      const send = body => window.webkit.messageHandlers.folioPages.postMessage(body);
      anchors.bind(selection => send({type:"selection",selection}));
      let page = 0, count = 1, stride = 1, gutter = 40, ready = false, rtl = false, resizeTimer = 0;
      let spreads = false, visiblePages = 1, canvasLeft = 0, canvasWidth = 1, top = 32, contentHeight = 500;
      let readingAnchor = null, request = 0;
      let wheelAmount = 0, wheelTimer = 0, lastWheelTurn = 0;
      const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
      const endPage = () => Math.min(count,page + visiblePages);
      const announce = didNavigate => {
        if (!request) return;
        const position = {type:'position',request,page:page + 1,endPage:endPage(),count,visiblePages,rtl};
        if (didNavigate && readingAnchor) position.anchor = anchors.encode(readingAnchor);
        send(position);
      };
      const alignedPage = target => Math.floor(Math.max(0,Math.min(count - 1,Math.floor(target))) / visiblePages) * visiblePages;
      const go = (target, animated = false, preservingAnchor = false, restoredRange = null) => {
        if (!Number.isFinite(target)) return;
        const next = alignedPage(target), direction = Math.sign(next - page);
        if (animated && direction && !reducedMotion.matches) {
          const right = (direction > 0) !== rtl;
          const left = canvasLeft + (right ? canvasWidth - stride : 0);
          window.__folioPagedCurl?.({content,direction,rtl,rect:{left,top:0,width:stride,height:innerHeight},
            clipRect:{left:left + gutter,top,width:stride - 2 * gutter,height:contentHeight}});
        } else window.__folioPagedCancelCurl?.();
        if (next !== page && animated) document.getSelection()?.removeAllRanges();
        page = next;
        content.style.transition = 'none';
        content.style.transform = `translateX(${(rtl ? 1 : -1) * page * stride}px)`;
        window.scrollTo(0,0);
        if (ready && !preservingAnchor) readingAnchor = restoredRange || capture();
        announce(!preservingAnchor);
      };
      const capture = () => {
        if (!ready) return null;
        for (let slot = 0; slot < visiblePages; slot++) {
          const left = canvasLeft + (rtl ? visiblePages - slot - 1 : slot) * stride + gutter;
          const range = anchors.capture({left,top,right:left + stride - 2 * gutter,bottom:top + contentHeight},rtl);
          if (range) return range;
        }
        return null;
      };
      // A reflow can put the reading character halfway down a new spread.
      // Keep that same character through repeated slider/resize updates instead
      // of recapturing each new first line and drifting backward a page at a time.
      const retainedAnchor = () => readingAnchor?.startContainer.isConnected ? readingAnchor : capture();
      const rectPage = (rect, offset = 0) => Math.floor(((rtl ? canvasLeft + canvasWidth - gutter - rect.right : rect.left - canvasLeft - gutter) + offset + 1) / stride);
      const layout = (anchor = retainedAnchor()) => {
        window.__folioPagedCancelCurl?.();
        const progress = count > 1 ? page / (count - 1) : 0;
        const width = Math.max(1,window.innerWidth), height = Math.max(1,window.innerHeight);
        visiblePages = spreads && width >= 760 ? 2 : 1;
        canvasWidth = Math.min(width,visiblePages === 2 ? 1520 : 820);
        canvasLeft = (width - canvasWidth) / 2;
        stride = canvasWidth / visiblePages;
        gutter = Math.min(60,Math.max(20,stride * 0.075));
        // Keep complete line boxes above the footer, with symmetric paper margins.
        const lineHeight = parseFloat(getComputedStyle(content).lineHeight) || 31;
        const minimumTop = Math.min(42,Math.max(20,height * 0.055));
        const availableHeight = Math.max(1,height - 2 * minimumTop);
        contentHeight = Math.max(1,Math.floor(availableHeight / lineHeight)) * lineHeight;
        contentHeight = Math.min(availableHeight,contentHeight);
        top = (height - contentHeight) / 2;
        rtl = getComputedStyle(document.documentElement).direction === 'rtl';
        content.style.direction = rtl ? 'rtl' : 'ltr';
        const style = document.documentElement.style;
        style.setProperty('--folio-canvas-left',canvasLeft + 'px');
        style.setProperty('--folio-canvas-width',canvasWidth + 'px');
        style.setProperty('--folio-content-left',(rtl ? canvasWidth - stride + gutter : gutter) + 'px');
        style.setProperty('--folio-top',top + 'px');
        style.setProperty('--folio-stride',stride + 'px');
        style.setProperty('--folio-gutter',gutter + 'px');
        style.setProperty('--folio-gap',(2 * gutter) + 'px');
        style.setProperty('--folio-width',(stride - 2 * gutter) + 'px');
        style.setProperty('--folio-height',contentHeight + 'px');
        style.setProperty('--folio-spread',visiblePages === 2 ? '1' : '0');
        content.style.transition = 'none';
        content.style.transform = 'none';
        // RTL columns extend left of the element; measure text fragments as well
        // as scrollWidth, since some engines omit the negative overflow.
        const range = document.createRange(); range.selectNodeContents(content);
        let extent = content.scrollWidth;
        for (const rect of range.getClientRects()) {
          extent = Math.max(extent,rtl ? canvasLeft + canvasWidth - gutter - rect.left : rect.right - canvasLeft - gutter);
        }
        count = Math.max(1,Math.ceil((extent + 2 * gutter - 1) / stride));
        let target = Math.round(progress * (count - 1));
        if (anchor && anchor.startContainer.isConnected) {
          const rect = anchor.getBoundingClientRect();
          if (Number.isFinite(rect.left)) target = rectPage(rect);
        }
        go(target,false,true);
        ready = true;
        readingAnchor = anchor?.startContainer.isConnected ? anchor : capture();
      };
      const applyStyle = (font,dark) => {
        const style = document.documentElement.style;
        style.setProperty('--folio-font',Math.max(12,Math.min(36,Number.isFinite(Number(font)) ? Number(font) : 19)) + 'px');
        style.setProperty('--folio-background',dark ? '#202020' : '#fbfaf7');
        style.setProperty('--folio-foreground',dark ? '#e5e2db' : '#242321');
        style.setProperty('--folio-link',dark ? '#ffb060' : '#a84700');
        style.setProperty('--folio-seam',dark ? 'rgba(229,226,219,.13)' : 'rgba(36,35,33,.11)');
        style.colorScheme = dark ? 'dark' : 'light';
      };
      window.__folioPagedSetStyle = (font,dark,twoPages = false) => {
        const anchor = retainedAnchor(); spreads = !!twoPages; applyStyle(font,dark); layout(anchor);
      };
      window.__folioPagedGo = (target,animated = false) => { go(target,animated); return page + 1; };
      window.__folioPagedTarget = (fragment,last,anchor = null,requestID = request) => {
        request = requestID;
        if (last) { go(count - 1); return; }
        const range = anchor && anchors.resolve(anchor);
        if (range) {
          // Keep the original reading character, even when it lands in the
          // middle of the second page after a font or layout change.
          const rect = range.getClientRects()[0];
          if (rect) { go(rectPage(rect,page * stride),false,false,range); return; }
        }
        const element = fragment ? (document.getElementById(fragment) || document.getElementsByName(fragment)[0]) : null;
        if (!element) { go(0); return; }
        const rect = element.getClientRects()[0] || element.getBoundingClientRect();
        go(rectPage(rect,page * stride));
      };
      window.__folioPagedMetrics = () => ({page:page + 1,endPage:endPage(),count,visiblePages,stride,pageWidth:stride,
        anchor:readingAnchor && anchors.encode(readingAnchor),
        contentWidth:stride - 2 * gutter,gutter,top,bottom:top + contentHeight,canvasLeft,canvasWidth,rtl,width:window.innerWidth,height:window.innerHeight});
      const turn = delta => {
        if (delta !== -1 && delta !== 1) return;
        if ((delta < 0 && page === 0) || (delta > 0 && endPage() === count)) send({type:'boundary',delta});
        else go(page + delta * visiblePages,true);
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
      window.addEventListener('load',event => {
        if (!event.target?.closest?.('[data-folio-curl]')) schedule();
      },true);
      if (document.fonts) document.fonts.ready.then(schedule);
      applyStyle(document.documentElement.dataset.folioFont,document.documentElement.dataset.folioDark === '1');
      layout();
      send({type:'ready'});
    })();
    """#
}
