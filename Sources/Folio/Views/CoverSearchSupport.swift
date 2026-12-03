import Foundation

enum CoverSearchProvider: String, CaseIterable, Identifiable {
    case yandexImages, yandexBooks, litres

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yandexImages: return "Яндекс Картинки"
        case .yandexBooks: return "Яндекс Книги"
        case .litres: return "Литрес"
        }
    }

    func searchURL(query: String) -> URL {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .yandexImages:
            var components = URLComponents(string: "https://yandex.ru/images/search")!
            components.queryItems = [URLQueryItem(name: "text", value: query)]
            return components.url!
        case .yandexBooks:
            // The public catalogue uses a path component, not a ?q= query.
            // Its /search page links directly to /search/all/<search phrase>.
            var components = URLComponents(string: "https://books.yandex.ru/search")!
            if !query.isEmpty {
                let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
                components.percentEncodedPath = "/search/all/" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }
            return components.url!
        case .litres:
            var components = URLComponents(string: "https://www.litres.ru/search/")!
            components.queryItems = [URLQueryItem(name: "q", value: query)]
            return components.url!
        }
    }
}

enum CoverImagePickerScript {
    static let handlerName = "folioCoverPicker"

    // This script runs in WKContentWorld.defaultClient, separate from website JS.
    // Only trusted mouse events can send an image selection to the native app.
    static let source = #"""
    (() => {
        if (window.__folioCoverPicker) return;
        const state = { enabled: false };
        const imageExtension = /\.(?:jpe?g|png|webp|avif|gif|tiff?|bmp)(?:$|[?#])/i;
        function absolute(value) {
            if (typeof value !== 'string' || value.length > 16384) return null;
            try {
                const url = new URL(value.trim(), document.baseURI);
                return /^https?:$/.test(url.protocol) && !url.username && !url.password ? url.href : null;
            } catch (_) { return null; }
        }
        function srcset(value) {
            if (!value) return [];
            return value.split(/,\s*/).map(part => {
                const match = part.trim().match(/^(\S+)(?:\s+(\d+(?:\.\d+)?)[wx])?$/);
                return match ? { url: match[1], size: Number(match[2] || 1) } : null;
            }).filter(Boolean).sort((a, b) => b.size - a.size).map(item => item.url);
        }
        function candidatesForElement(element) {
            if (!element || element.nodeType !== Node.ELEMENT_NODE) return [];
            const image = element.matches('img') ? element : element.closest('picture')?.querySelector('img') || element.querySelector('img');
            const values = [];
            const anchor = (image || element).closest('a[href]');
            if (anchor) {
                try {
                    const url = new URL(anchor.href, document.baseURI);
                    for (const key of ['img_url', 'imgurl', 'image_url', 'mediaurl']) {
                        const original = url.searchParams.get(key);
                        if (original) values.push(original);
                    }
                    if (imageExtension.test(url.href)) values.push(url.href);
                } catch (_) {}
            }
            // Yandex image tiles can expose the original URL in their tile data.
            // Read only image-related keys and bound the traversal of page data.
            let visited = 0;
            function originals(value, depth = 0) {
                if (!value || typeof value !== 'object' || depth > 5 || ++visited > 150) return;
                for (const [key, child] of Object.entries(value)) {
                    if (/^(origUrl|originalUrl|img_href|img_url|imageUrl)$/i.test(key) && typeof child === 'string') values.push(child);
                    else if (typeof child === 'object') originals(child, depth + 1);
                }
            }
            let ancestor = image || element;
            for (let depth = 0; ancestor && depth < 4; depth++, ancestor = ancestor.parentElement) {
                for (const name of ['data-bem', 'data-state']) {
                    const json = ancestor.getAttribute(name);
                    if (json && json.length < 100000) { try { originals(JSON.parse(json)); } catch (_) {} }
                }
            }
            if (image) {
                for (const name of ['data-original', 'data-original-src', 'data-full', 'data-src', 'data-lazy-src']) {
                    const value = image.getAttribute(name);
                    if (value) values.push(value);
                }
                values.push(...srcset(image.getAttribute('data-srcset')));
                values.push(...srcset(image.getAttribute('srcset')));
                const picture = image.closest('picture');
                if (picture) for (const source of picture.querySelectorAll('source[srcset]')) values.push(...srcset(source.getAttribute('srcset')));
                values.push(image.currentSrc, image.getAttribute('src'));
            } else {
                const background = getComputedStyle(element).backgroundImage;
                const match = background.match(/^url\(["']?(.*?)["']?\)$/);
                if (match) values.push(match[1]);
            }
            return Array.from(new Set(values.map(absolute).filter(Boolean))).slice(0, 8);
        }
        function imageAtEvent(event) {
            for (const element of event.composedPath()) {
                if (element?.nodeType === Node.ELEMENT_NODE && element.matches('img, picture')) return element;
            }
            const target = event.target?.nodeType === Node.ELEMENT_NODE ? event.target : null;
            const nested = target?.closest('a')?.querySelector('img');
            if (nested) return nested;
            for (const element of document.elementsFromPoint(event.clientX, event.clientY)) {
                if (element.matches('img, picture')) return element;
            }
            if (target && getComputedStyle(target).backgroundImage !== 'none') return target;
            return null;
        }
        function post(body) {
            window.webkit.messageHandlers.folioCoverPicker.postMessage(body);
        }
        document.addEventListener('click', event => {
            if (!event.isTrusted || !(state.enabled || event.altKey) || event.button !== 0) return;
            const element = imageAtEvent(event);
            if (!element) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            post({ type: 'image', urls: candidatesForElement(element), pageURL: location.href,
                   title: (element.getAttribute('alt') || document.title || '').slice(0, 300) });
        }, true);
        window.__folioCoverPicker = { candidatesForElement, setEnabled(value) { state.enabled = !!value; } };
        post({ type: 'ready' });
    })();
    """#
}
