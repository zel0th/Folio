/// Shared by the paged chapter and each independently loaded continuous frame.
/// This runs in WKContentWorld.defaultClient only. No book script is evaluated.
enum ReaderTextAnchorScript {
    static let source = #"""
    (() => {
      window.__folioTextAnchor = root => {
        const doc = root.ownerDocument;
        let index = null;
        const changes = new MutationObserver(() => { index = null; });
        changes.observe(root,{subtree:true,childList:true,characterData:true});

        // Stable offsets use the source text, not innerText's layout-dependent
        // line breaks. JS string indices and DOM Range both count UTF-16 units.
        const textIndex = () => {
          if (changes.takeRecords().length) index = null;
          if (index) return index;
          const walker = doc.createTreeWalker(root,NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT,{
            acceptNode(node) {
              if (node.nodeType === Node.TEXT_NODE) {
                return /\S/u.test(node.data) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
              }
              if (node.matches('head,title,script,style,template,noscript,iframe,object,[hidden],[aria-hidden="true"]')) {
                return NodeFilter.FILTER_REJECT;
              }
              const style = getComputedStyle(node);
              return style.display === 'none' || style.visibility !== 'visible' || Number(style.opacity) === 0
                ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP;
            }
          });
          const nodes = [], starts = new WeakMap(), pieces = [];
          let length = 0, node;
          while ((node = walker.nextNode())) {
            starts.set(node,length);
            nodes.push(node);
            pieces.push(node.data);
            length += node.length;
          }
          index = {nodes,starts,text:pieces.join('')};
          return index;
        };
        const lowSurrogate = (text,i) => i > 0 && i < text.length && /[\uDC00-\uDFFF]/.test(text[i]);
        const character = (data,offset) => {
          const {nodes,starts,text} = data;
          if (lowSurrogate(text,offset)) offset--;
          while (offset < text.length && /[\s\u200B\u2060]/u.test(text[offset])) offset++;
          if (offset >= text.length) return null;
          let lo = 0, hi = nodes.length;
          while (lo + 1 < hi) {
            const mid = Math.floor((lo + hi) / 2);
            if (starts.get(nodes[mid]) <= offset) lo = mid;
            else hi = mid;
          }
          const node = nodes[lo], start = offset - starts.get(node);
          const range = doc.createRange();
          range.setStart(node,start);
          range.setEnd(node,start + (node.data.codePointAt(start) > 0xffff ? 2 : 1));
          return range;
        };
        const encode = range => {
          if (!range || !root.contains(range.startContainer)) return null;
          const {text,starts} = textIndex();
          const base = starts.get(range.startContainer);
          if (base === undefined) return null;
          let offset = base + range.startOffset;
          if (lowSurrogate(text,offset)) offset--;
          if (offset >= text.length) return null;
          let from = Math.max(0,offset - 64), to = Math.min(text.length,offset + 64);
          if (lowSurrogate(text,from)) from++;
          if (lowSurrogate(text,to)) to--;
          return {offset,prefix:text.slice(from,offset),suffix:text.slice(offset,to)};
        };
        const resolve = anchor => {
          if (!anchor || !Number.isSafeInteger(anchor.offset) || anchor.offset < 0 ||
              typeof anchor.prefix !== 'string' || typeof anchor.suffix !== 'string' ||
              !anchor.suffix || anchor.prefix.length > 128 || anchor.suffix.length > 128) return null;
          const data = textIndex(), {text} = data;
          const {offset,prefix,suffix} = anchor;
          // With repeated phrases the original position wins. If an edit moved
          // the passage, choose the matching context closest to that position.
          const nearest = (quote,before) => {
            const at = Math.max(0,offset - before);
            const next = text.indexOf(quote,at);
            if (next === at) return next + before;
            const prior = text.lastIndexOf(quote,at);
            if (prior < 0 && next < 0) return null;
            return (prior < 0 || (next >= 0 && next - at < at - prior) ? next : prior) + before;
          };
          let match = nearest(prefix + suffix,prefix.length);
          if (match === null && suffix.length >= 16) match = nearest(suffix,0);
          return match === null ? null : character(data,match);
        };
        const capture = ({left,top,right,bottom},rtl = false) => {
          if (![left,top,right,bottom].every(Number.isFinite) || right <= left || bottom <= top) return null;
          const data = textIndex();
          // Read individual glyph boxes in document order. A binary search
          // avoids walking every earlier paragraph on every scroll or turn.
          // Page columns advance horizontally first, then lines vertically.
          let lo = 0, hi = data.text.length, first = null, partial = null;
          while (lo < hi) {
            const mid = Math.floor((lo + hi) / 2);
            const range = character(data,mid);
            if (!range) { hi = mid; continue; }
            const r = range.getBoundingClientRect();
            const before = rtl ? r.left >= right : r.right <= left;
            const after = rtl ? r.right <= left : r.left >= right;
            if (before || (!after && r.top < top - 1)) {
              if (!before && r.bottom > top && r.width > 0) partial = range;
              lo = mid + 1;
            } else {
              if (!after && r.top < bottom && r.height > 0 && r.width > 0) first = range;
              hi = mid;
            }
          }
          return first || partial;
        };
        // Range endpoints may be in different text nodes. Work in the same
        // stable, UTF-16-based index used for reader positions.
        const choose = () => {
          const selection = doc.getSelection();
          if (!selection || selection.rangeCount !== 1 || selection.isCollapsed) return null;
          const range = selection.getRangeAt(0), data = textIndex();
          const start = data.starts.get(range.startContainer), end = data.starts.get(range.endContainer);
          if (start === undefined || end === undefined) return null;
          const first = character(data,start + range.startOffset);
          const anchor = encode(first);
          if (!anchor) return null;
          const stop = end + range.endOffset, count = stop - anchor.offset;
          if (count <= 0 || count > 2048 || lowSurrogate(data.text,stop)) return null;
          const quote = data.text.slice(anchor.offset, stop);
          return quote.trim() ? {anchor,quote} : null;
        };
        const rangeFor = item => {
          if (!item || typeof item.quote !== 'string' || !item.quote.length || item.quote.length > 2048) return null;
          const first = resolve(item.anchor), data = textIndex();
          if (!first) return null;
          const offset = data.starts.get(first.startContainer) + first.startOffset;
          const stop = offset + item.quote.length;
          if (data.text.slice(offset,stop) !== item.quote || lowSurrogate(data.text,stop)) return null;
          const last = data.nodes.find(node => {
            const start = data.starts.get(node);
            return start < stop && start + node.length >= stop;
          });
          if (!last) return null;
          const range = doc.createRange();
          range.setStart(first.startContainer,first.startOffset);
          range.setEnd(last,stop - data.starts.get(last));
          return range;
        };
        const render = items => {
          // Keep marks in the WebKit highlight registry instead of changing
          // XHTML, text nodes or the existing reading-position offsets.
          if (!window.CSS?.highlights || typeof Highlight !== 'function') return false;
          if (!Array.isArray(items)) return false;
          const ranges = items.slice(0,2000).map(rangeFor).filter(Boolean);
          window.CSS.highlights.set('folio-reading-highlight',new Highlight(...ranges));
          return true;
        };
        const bind = report => {
          const style = doc.createElement('style');
          style.textContent = '::highlight(folio-reading-highlight){background-color:rgba(255,190,50,.57);color:inherit}';
          doc.head?.append(style);
          window.__folioRenderAnnotations = render;
          doc.addEventListener('selectionchange',() => report(choose()));
        };
        return {encode,resolve,capture,choose,rangeFor,bind};
      };
    })();
    """#
}
