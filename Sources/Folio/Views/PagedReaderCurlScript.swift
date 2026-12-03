import Foundation

/// A short paper-corner transition in the isolated reader world. The snapshot
/// contains only inert DOM; the live chapter remains the source of pagination.
enum PagedReaderCurlScript {
    static let source = #"""
    (() => {
      if (window !== window.top) return;
      const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
      const svgNamespace = 'http://www.w3.org/2000/svg';
      let active = null, frame = 0, generation = 0;
      const cancel = () => {
        generation += 1;
        if (frame) cancelAnimationFrame(frame);
        frame = 0;
        active?.remove();
        active = null;
      };
      window.__folioPagedCancelCurl = cancel;

      const setStyle = (element, values) => {
        for (const [name,value] of Object.entries(values)) element.style.setProperty(name,String(value),'important');
      };
      const makeLayer = (tag, values) => {
        const element = document.createElement(tag);
        setStyle(element, {all:'initial',display:'block','box-sizing':'border-box',
          'pointer-events':'none','user-select':'none',...values});
        return element;
      };
      const svg = (tag, values = {}) => {
        const element = document.createElementNS(svgNamespace,tag);
        for (const [name,value] of Object.entries(values)) element.setAttribute(name,String(value));
        return element;
      };
      const copyStyle = (source,destination) => {
        const computed = getComputedStyle(source);
        for (let index = 0; index < computed.length; index++) {
          const name = computed[index];
          destination.style.setProperty(name,computed.getPropertyValue(name),'important');
        }
      };
      const snapshot = (content, rect, clipRect) => {
        // A bounded chapter clone preserves WebKit's exact column fragmentation.
        // Large chapters keep immediate navigation instead of copying a huge DOM.
        const walker = document.createTreeWalker(content,NodeFilter.SHOW_ELEMENT);
        let elements = 0;
        while (walker.nextNode()) if (++elements > 2400) return null;
        const originals = content.querySelectorAll('[id]');
        // Some EPUB generators put an ID on every word. Copying all computed
        // declarations for those nodes would outweigh this short transition.
        if (originals.length > 128) return null;
        const bounds = content.getBoundingClientRect();
        const clone = content.cloneNode(true);
        clone.removeAttribute('id');
        clone.setAttribute('data-folio-curl-content','');
        clone.setAttribute('aria-hidden','true');
        clone.setAttribute('inert','');
        const copied = clone.querySelectorAll('[id]');
        // ID selectors stop matching after sanitization. Preserve those few
        // elements' computed appearance without visiting every text element.
        for (let index = 0; index < copied.length; index++) copyStyle(originals[index],copied[index]);
        clone.querySelectorAll('script,style,link,iframe,object,embed,audio,video,source').forEach(node => node.remove());
        for (const element of [clone,...clone.querySelectorAll('*')]) {
          for (const attribute of [...element.attributes]) {
            if (attribute.name === 'id' || attribute.name === 'name' || attribute.name === 'autofocus' ||
                attribute.name === 'tabindex' || attribute.name.startsWith('on')) element.removeAttribute(attribute.name);
          }
        }
        copyStyle(content,clone);
        setStyle(clone,{position:'absolute',left:(bounds.left - clipRect.left)+'px',
          top:(bounds.top - clipRect.top)+'px',right:'auto',bottom:'auto',margin:'0',
          transform:'none',transition:'none',animation:'none','pointer-events':'none'});
        const clipping = makeLayer('folio-curl-text',{position:'absolute',
          left:(clipRect.left - rect.left)+'px',top:(clipRect.top - rect.top)+'px',
          width:clipRect.width+'px',height:clipRect.height+'px',overflow:'hidden'});
        clipping.append(clone);
        return clipping;
      };
      // Clip a rectangle by x + y <= crease (or its opposite). Reflecting the
      // removed triangle across that line creates the visible back of the paper.
      const clip = (polygon, crease, keepFront) => {
        const result = [];
        const inside = point => keepFront ? point[0] + point[1] <= crease : point[0] + point[1] >= crease;
        for (let index = 0; index < polygon.length; index++) {
          const a = polygon[index], b = polygon[(index + 1) % polygon.length];
          const aInside = inside(a), bInside = inside(b);
          if (aInside) result.push(a);
          if (aInside !== bInside) {
            const ratio = (crease - a[0] - a[1]) / (b[0] + b[1] - a[0] - a[1]);
            result.push([a[0] + ratio * (b[0] - a[0]),a[1] + ratio * (b[1] - a[1])]);
          }
        }
        return result;
      };

      window.__folioPagedCurl = ({content,direction,rtl,rect,clipRect = rect}) => {
        cancel();
        if (motion.matches || !content?.isConnected || (direction !== -1 && direction !== 1) ||
            !rect || ![rect.left,rect.top,rect.width,rect.height].every(Number.isFinite) ||
            rect.width < 80 || rect.height < 80 || document.visibilityState === 'hidden') return false;
        const oldText = snapshot(content,rect,clipRect);
        if (!oldText) return false;
        const version = generation;
        const scheme = getComputedStyle(document.documentElement).colorScheme;
        const dark = scheme === 'dark' || (scheme !== 'light' && document.documentElement.dataset.folioDark === '1');
        const background = getComputedStyle(document.documentElement).getPropertyValue('--folio-background').trim() || (dark ? '#202020' : '#fbfaf7');
        const layer = makeLayer('folio-reader-curl-layer',{position:'fixed',inset:'0',overflow:'hidden',
          'z-index':'2147483646',contain:'strict',isolation:'isolate'});
        layer.setAttribute('data-folio-curl','');
        layer.setAttribute('aria-hidden','true');
        layer.setAttribute('inert','');
        layer.setAttribute('role','presentation');
        const face = makeLayer('folio-curl-page',{position:'absolute',left:rect.left+'px',top:rect.top+'px',
          width:rect.width+'px',height:rect.height+'px',background,overflow:'hidden','will-change':'clip-path'});
        face.append(oldText);
        layer.append(face);

        const canvas = svg('svg',{width:'100%',height:'100%','aria-hidden':'true'});
        setStyle(canvas,{position:'absolute',inset:'0',width:'100%',height:'100%',overflow:'visible','pointer-events':'none'});
        const defs = svg('defs');
        const identifier = 'folio-curl-shade-' + generation;
        const gradient = svg('linearGradient',{id:identifier,gradientUnits:'userSpaceOnUse'});
        const shades = dark ? ['#111111','#343432','#4a4945','#292927'] : ['#b6aea0','#e8e2d6','#fffdf6','#f3eee3'];
        [0,0.1,0.32,1].forEach((offset,index) => gradient.append(svg('stop',{offset,'stop-color':shades[index]})));
        defs.append(gradient); canvas.append(defs);
        const fold = svg('polygon',{'data-folio-curl-fold':'',fill:`url(#${identifier})`});
        setStyle(fold,{filter:dark ? 'drop-shadow(1px 4px 8px #0008)' : 'drop-shadow(2px 5px 9px #0004)'});
        canvas.append(fold);
        const edge = svg('polyline',{fill:'none',stroke:dark ? '#a7a294' : '#8e8675','stroke-opacity':'.3','stroke-width':'.7'});
        canvas.append(edge);
        layer.append(canvas);
        document.body.append(layer);
        active = layer;

        const width = rect.width, height = rect.height;
        const mirror = direction > 0 ? Boolean(rtl) : !rtl;
        layer.dataset.folioCurlCorner = mirror ? 'left' : 'right';
        const rectangle = [[0,0],[width,0],[width,height],[0,height]];
        const local = point => [mirror ? width - point[0] : point[0],point[1]];
        const absolute = point => { const p = local(point); return [rect.left + p[0],rect.top + p[1]]; };
        const points = polygon => polygon.map(point => point.join(',')).join(' ');
        const render = progress => {
          const eased = 1 - Math.pow(1 - progress,2.4);
          const crease = (width + height) * (1 - eased);
          const front = clip(rectangle,crease,true).map(local);
          face.style.setProperty('clip-path',front.length >= 3 ? `polygon(${front.map(p => `${p[0]}px ${p[1]}px`).join(',')})` : 'polygon(0 0,0 0,0 0)','important');
          const back = clip(rectangle,crease,false).map(point => absolute([crease - point[1],crease - point[0]]));
          fold.setAttribute('points',points(back));
          const middle = [(width - height + crease) / 2,(height - width + crease) / 2];
          const shadeWidth = Math.min(85,Math.max(12,(width + height - crease) * .2));
          const start = absolute(middle), end = absolute([middle[0] - shadeWidth,middle[1] - shadeWidth]);
          gradient.setAttribute('x1',start[0]); gradient.setAttribute('y1',start[1]);
          gradient.setAttribute('x2',end[0]); gradient.setAttribute('y2',end[1]);
          const creasePoints = front.filter(point => Math.abs((mirror ? width - point[0] : point[0]) + point[1] - crease) < .01)
            .map(point => [rect.left + point[0],rect.top + point[1]]);
          edge.setAttribute('points',points(creasePoints));
          canvas.style.opacity = String(progress > .78 ? (1 - progress) / .22 : 1);
          layer.dataset.folioCurlProgress = progress.toFixed(3);
        };
        render(0);
        let started = null;
        const tick = now => {
          if (version !== generation || !layer.isConnected) return;
          if (started === null) started = now;
          const progress = Math.min(1,(now - started) / 440);
          render(progress);
          if (progress < 1) frame = requestAnimationFrame(tick);
          else cancel();
        };
        frame = requestAnimationFrame(tick);
        return true;
      };
      motion.addEventListener('change',event => { if (event.matches) cancel(); });
      window.addEventListener('pagehide',cancel);
      document.addEventListener('visibilitychange',() => { if (document.visibilityState === 'hidden') cancel(); });
    })();
    """#
}
