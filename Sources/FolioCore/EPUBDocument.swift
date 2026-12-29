import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import AppKit

/// An EPUB is the source of truth. All working changes stay in memory until a validated,
/// atomic replacement; neither the library directory nor the source gets sidecar files.
public final class EPUBDocument {
    private var archive: ZIPArchive
    private let packagePath: String
    private var package: XMLDocument
    private let dcURI = "http://purl.org/dc/elements/1.1/"

    public convenience init(url: URL) throws {
        try self.init(url: url, forTextSearch: false)
    }

    private init(url: URL, forTextSearch: Bool) throws {
        let archiveLimit = forTextSearch ? EPUBTextIndex.maximumArchiveBytes : ZIPArchive.maximumArchiveSize
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attrs[.size] as? NSNumber)?.int64Value ?? 0 <= Int64(archiveLimit) else {
            if forTextSearch { throw ZIPError.limit }
            throw EPUBError.invalid("EPUB слишком велик: предел — 250 МБ.")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        archive = try ZIPArchive(data: data, archiveLimit: archiveLimit,
                                 expandedLimit: forTextSearch ? EPUBTextIndex.maximumExpandedBytes : ZIPArchive.maximumExpandedSize,
                                 cancellable: forTextSearch)
        guard archive.entries["mimetype"] == Data("application/epub+zip".utf8) else { throw EPUBError.invalid("Файл не является EPUB: отсутствует корректный mimetype.") }
        guard let containerData = archive.entries["META-INF/container.xml"] else { throw EPUBError.invalid("В EPUB отсутствует META-INF/container.xml.") }
        let container = try Self.parseXML(containerData)
        guard let rootfile = try container.nodes(forXPath: "//*[local-name()='rootfile']").first as? XMLElement,
              let rawPath = rootfile.attribute(forName: "full-path")?.stringValue,
              let path = Self.resolve(rawPath, relativeTo: ""), let opf = archive.entries[path] else {
            throw EPUBError.invalid("Не удалось найти основной OPF-документ EPUB.")
        }
        packagePath = path
        package = try Self.parseXML(opf)
        guard package.rootElement()?.localName == "package", metadataElement != nil,
              manifest != nil, spine != nil else { throw EPUBError.invalid("В EPUB повреждена структура OPF.") }
        if let encryption = archive.entries["META-INF/encryption.xml"] {
            let xml = try Self.parseXML(encryption)
            let methods = try xml.nodes(forXPath: "//*[local-name()='EncryptionMethod']")
            let allowed = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]
            if methods.isEmpty || methods.contains(where: { node in
                guard let algorithm = (node as? XMLElement)?.attribute(forName: "Algorithm")?.stringValue else { return true }
                return !allowed.contains(algorithm)
            }) { throw EPUBError.invalid("EPUB защищён DRM. Редактирование зашифрованных книг не поддерживается.") }
        }
        try checkRequiredStructure()
    }

    public var metadata: BookMetadata {
        guard let node = metadataElement else { return BookMetadata() }
        let title = dcElements("title", in: node).first?.stringValue ?? ""
        let authors = authorElements(in: node).compactMap(\.stringValue)
        let date = dcElements("date", in: node).first?.stringValue ?? ""
        let year = Self.firstYear(date)
        let identifier = editableIdentifier(in: node)
        let meta = children("meta", in: node)
        let legacySeries = meta.first(where: { $0.attribute(forName: "name")?.stringValue == "calibre:series" })
        let collection = meta.first(where: { entry in
            guard entry.attribute(forName: "property")?.stringValue == "belongs-to-collection",
                  let id = entry.attribute(forName: "id")?.stringValue else { return false }
            return meta.contains { $0.attribute(forName: "refines")?.stringValue == "#" + id && $0.attribute(forName: "property")?.stringValue == "collection-type" && $0.stringValue == "series" }
        })
        let series = legacySeries?.attribute(forName: "content")?.stringValue ?? collection?.stringValue ?? ""
        let collectionID = collection?.attribute(forName: "id")?.stringValue ?? ""
        let index = meta.first(where: { $0.attribute(forName: "name")?.stringValue == "calibre:series_index" })?.attribute(forName: "content")?.stringValue
            ?? meta.first(where: { !collectionID.isEmpty && $0.attribute(forName: "refines")?.stringValue == "#" + collectionID && $0.attribute(forName: "property")?.stringValue == "group-position" })?.stringValue ?? ""
        return BookMetadata(title: title, authors: authors, series: series, seriesIndex: index,
                            publicationYear: year, language: dcElements("language", in: node).first?.stringValue ?? "",
                            publisher: dcElements("publisher", in: node).first?.stringValue ?? "",
                            identifier: identifier?.stringValue ?? "",
                            description: dcElements("description", in: node).first?.stringValue ?? "",
                            subjects: dcElements("subject", in: node).compactMap(\.stringValue))
    }

    public var resources: [EPUBResource] {
        guard let manifest else { return [] }
        return children("item", in: manifest).compactMap { item in
            guard let href = item.attribute(forName: "href")?.stringValue,
                  let path = Self.resolve(href, relativeTo: packagePath),
                  let type = item.attribute(forName: "media-type")?.stringValue else { return nil }
            return EPUBResource(id: path, mediaType: type)
        }
    }

    public var readingOrder: [EPUBResource] {
        guard let manifest, let spine else { return [] }
        let items = children("item", in: manifest)
        return children("itemref", in: spine).compactMap { ref in
            guard let id = ref.attribute(forName: "idref")?.stringValue,
                  let item = items.first(where: { $0.attribute(forName: "id")?.stringValue == id }),
                  let href = item.attribute(forName: "href")?.stringValue,
                  let path = Self.resolve(href, relativeTo: packagePath) else { return nil }
            return EPUBResource(id: path, mediaType: item.attribute(forName: "media-type")?.stringValue ?? "application/xhtml+xml")
        }
    }

    public var coverData: Data? {
        guard let item = coverItem, let href = item.attribute(forName: "href")?.stringValue,
              let path = Self.resolve(href, relativeTo: packagePath) else { return nil }
        return archive.entries[path]
    }

    public func data(for path: String) throws -> Data {
        guard resources.contains(where: { $0.id == path }), let data = archive.entries[path] else {
            throw EPUBError.invalid("Ресурс не найден в манифесте EPUB.")
        }
        return data
    }

    public func text(for path: String) throws -> String {
        guard resources.contains(where: { $0.id == path && $0.isEditable }), let data = archive.entries[path] else { throw EPUBError.invalid("Этот ресурс недоступен для редактирования.") }
        if let value = String(data: data, encoding: .utf8) { return value }
        if let value = String(data: data, encoding: .utf16) { return value }
        throw EPUBError.invalid("Не поддерживается кодировка ресурса \(path). Используйте UTF-8 или UTF-16.")
    }

    public func updateText(_ text: String, for path: String) throws {
        guard let resource = resources.first(where: { $0.id == path && $0.isEditable }) else { throw EPUBError.invalid("Этот ресурс недоступен для редактирования.") }
        var normalized = text
        let xmlTypes = ["application/xhtml+xml", "application/x-dtbncx+xml", "image/svg+xml"]
        if xmlTypes.contains(resource.mediaType), let declaration = normalized.range(of: #"^\uFEFF?\s*<\?xml\s[^?]*\?>"#, options: .regularExpression) {
            let current = String(normalized[declaration])
            let updated = current.replacingOccurrences(of: #"encoding\s*=\s*(["'])UTF-16(?:LE|BE)?\1"#, with: "encoding=\"UTF-8\"", options: [.regularExpression, .caseInsensitive])
            normalized.replaceSubrange(declaration, with: updated)
        }
        let data = Data(normalized.utf8)
        if !["text/css", "text/html", "application/javascript", "text/javascript", "application/ecmascript", "text/ecmascript"].contains(resource.mediaType) { _ = try Self.parseXML(data) }
        archive.entries[path] = data
    }

    /// Apply a reviewed set of text edits as one in-memory transaction.
    /// A rejected XML resource restores the original archive bytes, not a
    /// re-encoded approximation of the preceding resources.
    public var allowsAutomaticFormatting: Bool { archive.entries["META-INF/signatures.xml"] == nil }

    public func replaceTextBatch(_ values: [(path: String, text: String)]) throws {
        guard allowsAutomaticFormatting else { throw EPUBError.invalid("Форматирование EPUB с цифровой подписью недоступно.") }
        let originalArchive = archive
        do {
            for value in values {
                try updateText(value.text, for: value.path)
                guard archive.entries[value.path] == Data(value.text.utf8) else {
                    throw EPUBError.invalid("Форматирование потребовало бы изменения кодировки ресурса.")
                }
            }
        } catch {
            archive = originalArchive
            throw error
        }
    }

    /// Renaming remains within a resource's directory and retains its extension. All static
    /// references are rewritten together; unsupported scripted links abort the transaction.
    @discardableResult
    public func renameResource(from oldPath: String, to newPath: String) throws -> [String] {
        guard oldPath != newPath else { return [] }
        guard resources.contains(where: { $0.id == oldPath }), archive.entries[oldPath] != nil else {
            throw EPUBError.invalid("Переименовываемый ресурс отсутствует в EPUB.")
        }
        guard archive.entries["META-INF/signatures.xml"] == nil else {
            throw EPUBError.invalid("EPUB содержит цифровую подпись. Переименование сделает её недействительной и поэтому недоступно.")
        }
        let oldName = oldPath as NSString, newName = newPath as NSString
        guard oldName.deletingLastPathComponent == newName.deletingLastPathComponent,
              !newName.lastPathComponent.isEmpty,
              newName.lastPathComponent != ".", newName.lastPathComponent != "..",
              newName.lastPathComponent.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:#?%\0").union(.controlCharacters)) == nil,
              newName.lastPathComponent == newName.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines),
              newName.lastPathComponent.utf8.count <= 240,
              oldName.pathExtension.lowercased() == newName.pathExtension.lowercased(),
              Self.resolve(newPath, relativeTo: "") == newPath else {
            throw EPUBError.invalid("Укажите новое имя в той же папке, сохранив расширение. Символы /, \\, :, #, ?, % и управляющие символы не допускаются.")
        }
        let foldedNew = newPath.precomposedStringWithCanonicalMapping.lowercased()
        guard !archive.entries.keys.contains(where: { $0 != oldPath && $0.precomposedStringWithCanonicalMapping.lowercased() == foldedNew }) else {
            throw EPUBError.invalid("Файл с таким именем уже существует в EPUB.")
        }
        let originalArchive = archive
        let originalPackage = package
        do {
            // Edits to metadata may not yet have been serialized. Work from their current state.
            try syncPackage()
            var updated = archive.entries
            let mediaTypes = Dictionary(resources.map { ($0.id, $0.mediaType) }, uniquingKeysWith: { first, _ in first })
            var changed = Set<String>([oldPath, newPath])
            for path in archive.entries.keys.sorted() {
                guard let bytes = archive.entries[path] else { continue }
                let type = mediaTypes[path] ?? ""
                let ext = (path as NSString).pathExtension.lowercased()
                if Self.scriptTypes.contains(type) || ["js", "mjs", "cjs"].contains(ext) {
                    if !bytes.isEmpty { throw EPUBError.invalid("В EPUB есть JavaScript. Он может создавать ссылки на файлы во время чтения, поэтому безопасное переименование ресурсов этой книги недоступно.") }
                    continue
                }
                if type == "text/css" || ext == "css" {
                    guard let css = Self.resourceString(bytes) else { throw EPUBError.invalid("Не удалось прочитать CSS для обновления ссылок: \(path)") }
                    let result = Self.rewriteCSSReferences(css, base: ReferenceBase(path: path), from: oldPath, to: newPath)
                    if result != css { updated[path] = Data(result.utf8); changed.insert(path) }
                } else if path == packagePath || ["application/xhtml+xml", "text/html", "image/svg+xml", "application/x-dtbncx+xml", "application/smil+xml", "application/xml", "text/xml"].contains(type) || ["opf", "xhtml", "html", "htm", "svg", "ncx", "smil", "xml"].contains(ext) {
                    let xml: XMLDocument
                    do { xml = try Self.parseXML(bytes) }
                    catch { throw EPUBError.invalid("Не удалось безопасно обновить ссылки в \(path): \(error.localizedDescription)") }
                    let rewritten = try Self.rewriteXMLReferences(xml, path: path, from: oldPath, to: newPath)
                    if rewritten { updated[path] = xml.xmlData(options: [.nodePreserveAll]); changed.insert(path) }
                }
            }
            // A renamed XHTML document retains its updated incoming/self links.
            guard let renamed = updated.removeValue(forKey: oldPath) else { throw EPUBError.invalid("Ресурс исчез во время переименования.") }
            updated[newPath] = renamed
            archive.entries = updated
            guard let opf = updated[packagePath] else { throw EPUBError.invalid("Отсутствует пакет EPUB.") }
            package = try Self.parseXML(opf)
            try checkRequiredStructure()
            return changed.sorted()
        } catch {
            archive = originalArchive
            package = originalPackage
            throw error
        }
    }

    /// Computes the exact transaction without changing the book. Includes the deleted path.
    public func resourceDeletionChanges(for path: String) throws -> [String] {
        let originalArchive = archive
        let originalPackage = package
        defer { archive = originalArchive; package = originalPackage }
        return try deleteResource(path: path)
    }

    /// Deletes only the selected resource; shared images, fonts and styles are retained.
    /// Structural references and static links are updated in one reversible in-memory transaction.
    @discardableResult
    public func deleteResource(path: String) throws -> [String] {
        guard resources.contains(where: { $0.id == path }), archive.entries[path] != nil,
              path != packagePath, !path.hasPrefix("META-INF/"), path != "mimetype" else {
            throw EPUBError.invalid("Этот ресурс нельзя удалить из EPUB.")
        }
        guard archive.entries["META-INF/signatures.xml"] == nil else {
            throw EPUBError.invalid("EPUB содержит цифровую подпись. Удаление ресурсов сделает её недействительной.")
        }
        let originalArchive = archive
        let originalPackage = package
        do {
            package = try Self.parseXML(package.xmlData(options: [.nodePreserveAll]))
            guard let manifest, let spine else { throw EPUBError.invalid("Отсутствует manifest или spine.") }
            let items = children("item", in: manifest)
            let removedItems = items.filter { Self.resolve($0.attribute(forName: "href")?.stringValue ?? "", relativeTo: packagePath) == path }
            let removedIDs = Set(removedItems.compactMap { $0.attribute(forName: "id")?.stringValue })
            guard !removedItems.contains(where: { ($0.attribute(forName: "properties")?.stringValue ?? "").split(whereSeparator: { $0.isWhitespace }).contains("nav") }),
                  !removedIDs.contains(spine.attribute(forName: "toc")?.stringValue ?? "") else {
                throw EPUBError.invalid("Нельзя удалить действующее оглавление EPUB.")
            }
            let refs = children("itemref", in: spine)
            if refs.contains(where: { removedIDs.contains($0.attribute(forName: "idref")?.stringValue ?? "") }) {
                let remaining = refs.filter { !removedIDs.contains($0.attribute(forName: "idref")?.stringValue ?? "") && $0.attribute(forName: "linear")?.stringValue != "no" }
                guard remaining.contains(where: { ref in
                    items.contains { item in
                        item.attribute(forName: "id")?.stringValue == ref.attribute(forName: "idref")?.stringValue &&
                        !(item.attribute(forName: "properties")?.stringValue ?? "").split(whereSeparator: { $0.isWhitespace }).contains("nav")
                    }
                }) else { throw EPUBError.invalid("Нельзя удалить последнюю главу из порядка чтения EPUB.") }
            }
            var removedElementIDs = removedIDs
            for item in items where !removedIDs.contains(item.attribute(forName: "id")?.stringValue ?? "") {
                for name in ["fallback", "fallback-style"] where removedIDs.contains(item.attribute(forName: name)?.stringValue ?? "") {
                    throw EPUBError.invalid("Ресурс используется как обязательный резервный вариант другого файла. Сначала измените зависимый ресурс.")
                }
                if removedIDs.contains(item.attribute(forName: "media-overlay")?.stringValue ?? "") { item.removeAttribute(forName: "media-overlay") }
            }
            for ref in refs where removedIDs.contains(ref.attribute(forName: "idref")?.stringValue ?? "") {
                if let id = ref.attribute(forName: "id")?.stringValue { removedElementIDs.insert(id) }
                ref.detach()
            }
            for item in removedItems { item.detach() }
            if let metadataElement {
                var pending = true
                while pending {
                    pending = false
                    for meta in children("meta", in: metadataElement) {
                        let refines = meta.attribute(forName: "refines")?.stringValue ?? ""
                        let cover = meta.attribute(forName: "name")?.stringValue == "cover" && removedIDs.contains(meta.attribute(forName: "content")?.stringValue ?? "")
                        if cover || (refines.hasPrefix("#") && removedElementIDs.contains(String(refines.dropFirst()))) {
                            if let id = meta.attribute(forName: "id")?.stringValue { removedElementIDs.insert(id) }
                            meta.detach(); pending = true
                        }
                    }
                }
            }
            try syncPackage()
            let mediaTypes = Dictionary(resources.map { ($0.id, $0.mediaType) }, uniquingKeysWith: { first, _ in first })
            var changed: Set<String> = [path, packagePath]
            for currentPath in archive.entries.keys.sorted() where currentPath != path {
                guard let bytes = archive.entries[currentPath] else { continue }
                let type = mediaTypes[currentPath] ?? ""
                let ext = (currentPath as NSString).pathExtension.lowercased()
                if Self.scriptTypes.contains(type) || ["js", "mjs", "cjs"].contains(ext) {
                    if !bytes.isEmpty { throw EPUBError.invalid("Книга содержит исполняемые сценарии. Безопасное удаление ресурсов с динамическими ссылками недоступно.") }
                } else if type == "text/css" || ext == "css" {
                    guard let text = Self.resourceString(bytes) else { throw EPUBError.invalid("Не удалось прочитать CSS для обновления ссылок: \(currentPath)") }
                    let updated = Self.rewriteCSSReferences(text, base: ReferenceBase(path: currentPath), from: path, to: path, removing: true)
                    if updated != text { archive.entries[currentPath] = Data(updated.utf8); changed.insert(currentPath) }
                } else if currentPath == packagePath || ["application/xhtml+xml", "text/html", "image/svg+xml", "application/x-dtbncx+xml", "application/smil+xml", "application/xml", "text/xml"].contains(type) || ["opf", "xhtml", "html", "htm", "svg", "ncx", "smil", "xml"].contains(ext) {
                    let xml = try Self.parseXML(bytes)
                    // Reuse the script detection from the renamer before touching any links.
                    do { _ = try Self.rewriteXMLReferences(xml, path: currentPath, from: path, to: path) }
                    catch { throw EPUBError.invalid("Книга содержит неподдерживаемые динамические ссылки. Безопасное удаление ресурса недоступно.") }
                    if try Self.removeXMLReferences(xml, path: currentPath, deletedPath: path) {
                        if currentPath == "META-INF/encryption.xml", try xml.nodes(forXPath: "//*[local-name()='EncryptedData']").isEmpty {
                            archive.entries.removeValue(forKey: currentPath)
                        } else { archive.entries[currentPath] = xml.xmlData(options: [.nodePreserveAll]) }
                        changed.insert(currentPath)
                    }
                }
            }
            // Removing a script itself is safe only if no surviving executable script exists.
            // Its incoming <script src> nodes have been rejected above rather than guessed.
            archive.entries.removeValue(forKey: path)
            guard let opf = archive.entries[packagePath] else { throw EPUBError.invalid("Отсутствует пакет EPUB.") }
            package = try Self.parseXML(opf)
            try checkRequiredStructure()
            return changed.sorted()
        } catch {
            archive = originalArchive
            package = originalPackage
            throw error
        }
    }

    public func updateMetadata(_ value: BookMetadata, fields: Set<BookMetadataField>? = nil) throws {
        func includes(_ field: BookMetadataField) -> Bool { fields?.contains(field) ?? true }
        if fields != nil && archive.entries["META-INF/signatures.xml"] != nil {
            throw EPUBError.invalid("EPUB содержит цифровую подпись. Пакетное изменение метаданных сделает её недействительной.")
        }
        guard !value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw EPUBError.invalid("Укажите название книги.") }
        guard value.publicationYear.isEmpty || value.publicationYear.range(of: "^[0-9]{4}$", options: .regularExpression) != nil else { throw EPUBError.invalid("Укажите год четырьмя цифрами или оставьте поле пустым.") }
        guard value.seriesIndex.isEmpty || value.seriesIndex.range(of: "^[0-9]+(?:\\.[0-9]+)?$", options: .regularExpression) != nil else { throw EPUBError.invalid("Номер в цикле должен быть числом, например 1 или 1.5.") }
        let old = package
        package = try Self.parseXML(package.xmlData(options: [.nodePreserveAll]))
        do {
            guard let node = metadataElement, let root = package.rootElement() else { throw EPUBError.invalid("Отсутствуют метаданные EPUB.") }
            if root.resolveNamespace(forName: "dc:title") == nil { root.addNamespace(XMLNode.namespace(withName: "dc", stringValue: dcURI) as! XMLNode) }
            if includes(.title) { setPrimaryDC("title", value: value.title, in: node) }
            if includes(.language) { setPrimaryDC("language", value: value.language.isEmpty ? "und" : value.language, in: node) }
            if includes(.publisher) { setDC("publisher", values: value.publisher.isEmpty ? [] : [value.publisher], in: node) }
            if includes(.description) { setDC("description", values: value.description.isEmpty ? [] : [value.description], in: node) }
            if includes(.subjects) { setDC("subject", values: value.subjects.filter { !$0.isEmpty }, in: node) }

            // A change to another field must not truncate a full publication date to its year.
            let existingDate = dcElements("date", in: node).first?.stringValue ?? ""
            if includes(.publicationYear) && Self.firstYear(existingDate) != value.publicationYear {
                setDC("date", values: value.publicationYear.isEmpty ? [] : [value.publicationYear], in: node)
            }
            if includes(.authors) {
                let authors = authorElements(in: node)
                let newAuthors = value.authors.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                for (index, author) in newAuthors.enumerated() {
                    if index < authors.count {
                        let entry = authors[index]
                        if entry.stringValue != author {
                            entry.stringValue = author
                            if let attr = entry.attributes?.first(where: { $0.localName == "file-as" }) { entry.removeAttribute(forName: attr.name!) }
                            if let id = entry.attribute(forName: "id")?.stringValue {
                                for refinement in children("meta", in: node) where refinement.attribute(forName: "refines")?.stringValue == "#" + id && refinement.attribute(forName: "property")?.stringValue == "file-as" { refinement.detach() }
                            }
                        }
                    } else {
                        let entry = XMLElement(name: "dc:creator", uri: dcURI); entry.stringValue = author; node.addChild(entry)
                    }
                }
                for entry in authors.dropFirst(newAuthors.count) { removeElementAndRefinements(entry, from: node) }

            }
            if includes(.identifier) {
                let primaryID = root.attribute(forName: "unique-identifier")?.stringValue
                let identifiers = dcElements("identifier", in: node)
                let primary = identifiers.first(where: { $0.attribute(forName: "id")?.stringValue == primaryID }) ?? identifiers.first
                if let primary {
                    let identifier = editableIdentifier(in: node) ?? primary
                    // Retain required EPUB identity if the editor leaves ISBN blank.
                    if !value.identifier.isEmpty && value.identifier != identifier.stringValue {
                        if identifier === primary && archive.entries["META-INF/encryption.xml"] != nil {
                            // Font obfuscation derives its key from the package identifier. Keep that
                            // identity intact and store the edited bibliographic ID as another dc field.
                            let secondary = XMLElement(name: "dc:identifier", uri: dcURI)
                            setAttribute(secondary, "id", uniqueID("folio-bibliographic-identifier"))
                            secondary.stringValue = value.identifier; node.addChild(secondary)
                        } else { identifier.stringValue = value.identifier }
                    }
                    if primary.attribute(forName: "id") == nil { setAttribute(primary, "id", uniqueID("folio-identifier")) }
                    setAttribute(root, "unique-identifier", primary.attribute(forName: "id")!.stringValue!)
                } else {
                    let id = uniqueID("folio-identifier")
                    let entry = XMLElement(name: "dc:identifier", uri: dcURI)
                    entry.stringValue = value.identifier.isEmpty ? "urn:uuid:" + UUID().uuidString : value.identifier
                    setAttribute(entry, "id", id); node.addChild(entry); setAttribute(root, "unique-identifier", id)
                }
            }
            if includes(.series) { updateSeries(value, in: node) }
            refreshModified(in: node)
            try syncPackage()
        } catch { package = old; throw error }
    }

    public func setCover(data: Data) throws {
        let originalPackage = package
        let originalArchive = archive
        package = try Self.parseXML(package.xmlData(options: [.nodePreserveAll]))
        do { try replaceCover(data: data) }
        catch { package = originalPackage; archive = originalArchive; throw error }
    }

    private func replaceCover(data: Data) throws {
        guard data.count <= 25 * 1_024 * 1_024, let image = NSBitmapImageRep(data: data), image.pixelsWide > 0,
              image.pixelsHigh > 0, image.pixelsWide <= 16_000, image.pixelsHigh <= 16_000 else { throw EPUBError.invalid("Выберите изображение обложки до 25 МБ и 16000 × 16000 пикселей.") }
        guard let manifest, let node = metadataElement else { throw EPUBError.invalid("Отсутствует манифест EPUB.") }
        let oldCover = coverItem
        let oldHref = oldCover?.attribute(forName: "href")?.stringValue
        let oldPath = oldHref.flatMap { Self.resolve($0, relativeTo: packagePath) }
        var format: NSBitmapImageRep.FileType = .jpeg
        var type = "image/jpeg"
        var ext = "jpg"
        if oldCover?.attribute(forName: "media-type")?.stringValue == "image/png" || image.hasAlpha { format = .png; type = "image/png"; ext = "png" }
        let encoded: Data
        if format == .png, data.starts(with: [137, 80, 78, 71]) { encoded = data }
        else if format == .jpeg, data.starts(with: [255, 216, 255]) { encoded = data }
        else if let converted = image.representation(using: format, properties: [.compressionFactor: 0.92]) { encoded = converted }
        else { throw EPUBError.invalid("Не удалось прочитать изображение обложки.") }
        let item: XMLElement
        let path: String
        let href: String
        if let oldCover, let oldPath, let oldHref, oldCover.attribute(forName: "media-type")?.stringValue == type {
            item = oldCover; path = oldPath; href = oldHref
        } else {
            let directory = (packagePath as NSString).deletingLastPathComponent
            var filename = "folio-cover.\(ext)"
            var candidate = directory.isEmpty ? filename : directory + "/" + filename
            var suffix = 2
            while archive.entries[candidate] != nil { filename = "folio-cover-\(suffix).\(ext)"; candidate = directory.isEmpty ? filename : directory + "/" + filename; suffix += 1 }
            path = candidate; href = filename
            // Keep the old resource in the manifest: a CSS background or another illustration
            // can still reference it after a MIME-type change. It simply stops being the cover.
            item = XMLElement(name: opfName("item")); setAttribute(item, "id", uniqueID("folio-cover")); manifest.addChild(item)
            setAttribute(item, "href", href)
            setAttribute(item, "media-type", type)
            // Cover pages continue to point at the new image, including SVG image hrefs.
            if let oldPath { try rewriteImageReferences(from: oldPath, to: path) }
        }
        archive.entries[path] = encoded
        if isEPUB3 {
            var properties = (item.attribute(forName: "properties")?.stringValue ?? "").split(separator: " ").map(String.init)
            if !properties.contains("cover-image") { properties.append("cover-image") }
            setAttribute(item, "properties", properties.joined(separator: " "))
        }
        for other in children("item", in: manifest) where other !== item {
            let properties = (other.attribute(forName: "properties")?.stringValue ?? "").split(separator: " ").map(String.init).filter { $0 != "cover-image" }
            if properties.isEmpty { other.removeAttribute(forName: "properties") } else { setAttribute(other, "properties", properties.joined(separator: " ")) }
        }
        for entry in children("meta", in: node) where entry.attribute(forName: "name")?.stringValue == "cover" { entry.detach() }
        let meta = XMLElement(name: opfName("meta")); setAttribute(meta, "name", "cover"); setAttribute(meta, "content", item.attribute(forName: "id")!.stringValue!); node.addChild(meta)
        refreshModified(in: node)
        try syncPackage()
    }

    /// Builds a bounded plain-text snapshot of the saved reading order; never renders or
    /// executes a document and never writes an EPUB. Large or malformed books are reported
    /// by the caller instead of producing a misleading complete search.
    public static func makeTextIndex(url: URL) throws -> EPUBTextIndex {
        try Task.checkCancellation()
        let document = try EPUBDocument(url: url, forTextSearch: true)
        var chapters: [EPUBTextChapter] = []
        var skipped = 0
        var textBytes = 0
        var seen = Set<String>()
        for resource in document.readingOrder {
            try Task.checkCancellation()
            guard seen.insert(resource.id).inserted else { continue }
            guard ["application/xhtml+xml", "text/html"].contains(resource.mediaType),
                  let data = document.archive.entries[resource.id],
                  resource.id.utf8.count <= 4096,
                  data.count <= EPUBTextIndex.maximumChapterSourceBytes,
                  let text = EPUBTextExtractor.extract(data,
                    limit: min(EPUBTextIndex.maximumChapterTextBytes, EPUBTextIndex.maximumTextBytes - textBytes - resource.id.utf8.count)) else {
                skipped += 1
                continue
            }
            textBytes += text.utf8.count + resource.id.utf8.count
            chapters.append(EPUBTextChapter(path: resource.id, text: text))
        }
        try Task.checkCancellation()
        return EPUBTextIndex(chapters: chapters, skippedChapters: skipped)
    }

    /// An advisory EPUB inspection, not a normative schema/EPUBCheck run.
    /// No resource is changed, external URLs are never opened, and findings
    /// retain a bounded set of exact archive paths/references.
    public func detailedValidation() throws -> EPUBDiagnosticReport {
        var report = EPUBDiagnosticReport()
        let info = metadata
        if info.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { report.add(.init(.missingTitle)) }
        if info.authors.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { report.add(.init(.missingAuthor)) }
        if info.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { report.add(.init(.missingLanguage)) }
        if info.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { report.add(.init(.missingIdentifier)) }
        if coverData == nil { report.add(.init(.missingCover)) }
        if let node = metadataElement {
            let primary = package.rootElement()?.attribute(forName: "unique-identifier")?.stringValue
            if primary?.isEmpty != false || !dcElements("identifier", in: node).contains(where: {
                $0.attribute(forName: "id")?.stringValue == primary && !($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                report.add(.init(.invalidPrimaryIdentifier, resource: packagePath, reference: primary))
            }
        }
        if let manifest, let spine {
            let items = children("item", in: manifest)
            let hasNavigation: Bool
            if isEPUB3 {
                hasNavigation = items.contains { item in
                    (item.attribute(forName: "properties")?.stringValue ?? "").split(whereSeparator: \.isWhitespace).contains("nav") &&
                    item.attribute(forName: "media-type")?.stringValue == "application/xhtml+xml"
                }
            } else {
                let ncxID = spine.attribute(forName: "toc")?.stringValue
                hasNavigation = ncxID != nil && items.contains {
                    $0.attribute(forName: "id")?.stringValue == ncxID &&
                    $0.attribute(forName: "media-type")?.stringValue == "application/x-dtbncx+xml"
                }
            }
            if !hasNavigation { report.add(.init(.missingNavigation, resource: packagePath)) }
        }
        let order = readingOrder
        if order.isEmpty { report.add(.init(.emptyReadingOrder, resource: packagePath)) }
        var seen = Set<String>()
        for item in order {
            if !seen.insert(item.id).inserted { report.add(.init(.repeatedSpineResource, resource: item.id)) }
            // SVG is also a valid content document in the spine. Other
            // resource types may have a fallback, so report rather than repair.
            if !["application/xhtml+xml", "text/html", "image/svg+xml"].contains(item.mediaType) {
                report.add(.init(.invalidSpineMedia, resource: item.id, reference: item.mediaType))
            }
        }
        for resource in resources {
            try Task.checkCancellation()
            guard let data = archive.entries[resource.id] else {
                report.add(.init(.missingResource, resource: resource.id))
                continue
            }
            guard ["application/xhtml+xml", "text/html", "image/svg+xml", "application/x-dtbncx+xml", "application/smil+xml"].contains(resource.mediaType) else { continue }
            // Bound additional DOM inspections; normal validation remains the
            // original save guard, which is not the same as this advisory pass.
            guard data.count <= 8 * 1024 * 1024 else { report.add(.init(.uninspectedResource, resource: resource.id)); continue }
            guard let xml = try? Self.parseXML(data), let root = xml.rootElement() else {
                report.add(.init(resource.mediaType == "text/html" ? .uninspectedResource : .invalidXML, resource: resource.id))
                continue
            }
            let documentBase = ReferenceBase(path: resource.id)
            var htmlBase = documentBase
            if root.localName?.lowercased() == "html",
               let element = try xml.nodes(forXPath: "//*[local-name()='base'][@href]").first as? XMLElement,
               let value = element.attribute(forName: "href")?.stringValue {
                htmlBase = Self.derivedBase(value, from: documentBase)
            }
            let attributes: Set<String> = ["href", "src", "poster", "data"]
            // Iterative, depth-first traversal to avoid unbounded recursion.
            var stack: [(XMLElement, ReferenceBase)] = [(root, htmlBase)]
            var visited = 0
            while let (element, inherited) = stack.popLast() {
                visited += 1
                if visited % 256 == 0 { try Task.checkCancellation() }
                if visited > 100_000 || stack.count > 100_000 {
                    report.add(.init(.uninspectedResource, resource: resource.id))
                    break
                }
                var base = inherited
                if let xmlBase = element.attributes?.first(where: {
                    $0.name == "xml:base" || ($0.localName == "base" && $0.uri == "http://www.w3.org/XML/1998/namespace")
                }), let value = xmlBase.stringValue {
                    base = Self.derivedBase(value, from: inherited)
                }
                if !base.external, element.localName?.lowercased() != "base" {
                    for attribute in element.attributes ?? [] {
                        guard attributes.contains(attribute.localName?.lowercased() ?? ""),
                              let value = attribute.stringValue,
                              !value.isEmpty, !value.hasPrefix("#"), !value.hasPrefix("?"), !Self.externalReference(value),
                              !Self.referenceParts(value).0.hasSuffix("/") else { continue }
                        if let target = Self.referencePath(value, base: base), archive.entries[target] != nil { continue }
                        // Bound user-facing reference text as well as row count.
                        report.add(.init(.missingLinkedResource, resource: resource.id, reference: String(value.prefix(512))))
                    }
                }
                for child in (element.children ?? []).reversed() {
                    if let child = child as? XMLElement { stack.append((child, base)) }
                }
            }
        }
        return report
    }

    public func validate() -> [String] {
        var issues: [String] = []
        if metadata.title.isEmpty { issues.append("Не указано название книги.") }
        if metadata.authors.isEmpty { issues.append("Не указан автор.") }
        if metadata.language.isEmpty { issues.append("Не указан язык книги.") }
        if coverData == nil { issues.append("Обложка отсутствует.") }
        if readingOrder.isEmpty { issues.append("Список чтения EPUB пуст.") }
        for resource in resources {
            guard let data = archive.entries[resource.id] else { issues.append("Отсутствует ресурс: \(resource.id)"); continue }
            if ["application/xhtml+xml", "image/svg+xml", "application/x-dtbncx+xml"].contains(resource.mediaType), (try? Self.parseXML(data)) == nil { issues.append("Ошибка XML: \(resource.id)") }
        }
        return issues
    }

    public func save(to url: URL) throws {
        guard url.pathExtension.lowercased() == "epub" else { throw EPUBError.invalid("Сохранение доступно только в формате EPUB.") }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType == .typeSymbolicLink { throw EPUBError.invalid("Нельзя сохранять EPUB поверх символической ссылки.") }
        try syncPackage()
        try checkRequiredStructure()
        let encoded = try archive.encoded()
        // Decode before committing, so CRC/ZIP errors can never replace a good file.
        _ = try ZIPArchive(data: encoded)
        try encoded.write(to: url, options: .atomic)
    }

    public func extractPreview(to directory: URL) throws {
        let fm = FileManager.default
        // Preview owns a fresh directory; rejecting existing paths also prevents symlink races
        // introduced by untrusted EPUB members or reused extraction directories.
        guard !fm.fileExists(atPath: directory.path) else { throw EPUBError.invalid("Каталог предпросмотра уже существует.") }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            for (path, data) in archive.entries {
                guard let safe = Self.resolve(path, relativeTo: ""), safe == path else { throw EPUBError.invalid("Небезопасный путь в EPUB.") }
                let destination = directory.appendingPathComponent(path)
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
            }
        } catch { try? fm.removeItem(at: directory); throw error }
    }

    private var metadataElement: XMLElement? { package.rootElement().flatMap { children("metadata", in: $0).first } }
    private var manifest: XMLElement? { package.rootElement().flatMap { children("manifest", in: $0).first } }
    private var spine: XMLElement? { package.rootElement().flatMap { children("spine", in: $0).first } }
    private var isEPUB3: Bool { package.rootElement()?.attribute(forName: "version")?.stringValue?.hasPrefix("3") == true }
    private var coverItem: XMLElement? {
        guard let manifest, let node = metadataElement else { return nil }
        let items = children("item", in: manifest)
        if let cover = items.first(where: { ($0.attribute(forName: "properties")?.stringValue ?? "").split(separator: " ").contains("cover-image") }) { return cover }
        let id = children("meta", in: node).first(where: { $0.attribute(forName: "name")?.stringValue == "cover" })?.attribute(forName: "content")?.stringValue
        return items.first(where: { id != nil && $0.attribute(forName: "id")?.stringValue == id })
    }

    private static func parseXML(_ data: Data) throws -> XMLDocument {
        // Never expand custom entities, internal or external: EPUB does not require them.
        let entityScan = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
        if entityScan.range(of: "<!ENTITY", options: .caseInsensitive) != nil { throw EPUBError.invalid("XML с пользовательскими сущностями не поддерживается.") }
        do { return try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever]) }
        catch { throw EPUBError.invalid("Некорректный XML: \(error.localizedDescription)") }
    }

    private func children(_ localName: String, in element: XMLElement) -> [XMLElement] { (element.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == localName } }
    private func dcElements(_ localName: String, in element: XMLElement) -> [XMLElement] { children(localName, in: element).filter { $0.uri == dcURI || $0.name?.hasPrefix("dc:") == true } }
    private func authorElements(in element: XMLElement) -> [XMLElement] {
        let meta = children("meta", in: element)
        return dcElements("creator", in: element).filter { creator in
            let role = creator.attributes?.first(where: { $0.localName == "role" })?.stringValue
            let id = creator.attribute(forName: "id")?.stringValue
            let refined = meta.first(where: { id != nil && $0.attribute(forName: "refines")?.stringValue == "#" + id! && $0.attribute(forName: "property")?.stringValue == "role" })?.stringValue
            return (refined ?? role ?? "aut") == "aut"
        }
    }

    private func editableIdentifier(in node: XMLElement) -> XMLElement? {
        let identifiers = dcElements("identifier", in: node)
        let primaryID = package.rootElement()?.attribute(forName: "unique-identifier")?.stringValue
        // Secondary values created for obfuscated books remain editable without changing the
        // protected primary identity. Existing ISBNs are preferable to opaque UUIDs in the editor.
        return identifiers.first(where: { ($0.attribute(forName: "id")?.stringValue ?? "").hasPrefix("folio-bibliographic-identifier") })
            ?? identifiers.first(where: { entry in
                let scheme = entry.attributes?.first(where: { $0.localName == "scheme" })?.stringValue ?? ""
                return scheme.caseInsensitiveCompare("ISBN") == .orderedSame || (entry.stringValue ?? "").lowercased().hasPrefix("urn:isbn:")
            })
            ?? identifiers.first(where: { $0.attribute(forName: "id")?.stringValue == primaryID }) ?? identifiers.first
    }

    private func setDC(_ name: String, values: [String], in node: XMLElement) {
        let existing = dcElements(name, in: node)
        for (index, value) in values.enumerated() {
            if index < existing.count { existing[index].stringValue = value }
            else { let item = XMLElement(name: "dc:" + name, uri: dcURI); item.stringValue = value; node.addChild(item) }
        }
        for item in existing.dropFirst(values.count) { removeElementAndRefinements(item, from: node) }
    }

    private func setPrimaryDC(_ name: String, value: String, in node: XMLElement) {
        if let entry = dcElements(name, in: node).first { entry.stringValue = value }
        else { let item = XMLElement(name: "dc:" + name, uri: dcURI); item.stringValue = value; node.addChild(item) }
    }

    private func removeElementAndRefinements(_ entry: XMLElement, from node: XMLElement) {
        if let id = entry.attribute(forName: "id")?.stringValue {
            for refinement in children("meta", in: node) where refinement.attribute(forName: "refines")?.stringValue == "#" + id { refinement.detach() }
        }
        entry.detach()
    }

    private func updateSeries(_ value: BookMetadata, in node: XMLElement) {
        let all = children("meta", in: node)
        for meta in all where ["calibre:series", "calibre:series_index"].contains(meta.attribute(forName: "name")?.stringValue ?? "") { meta.detach() }
        let seriesCollections = all.filter { item in
            guard item.attribute(forName: "property")?.stringValue == "belongs-to-collection", let id = item.attribute(forName: "id")?.stringValue else { return false }
            return all.contains { $0.attribute(forName: "refines")?.stringValue == "#" + id && $0.attribute(forName: "property")?.stringValue == "collection-type" && $0.stringValue == "series" }
        }
        for collection in seriesCollections { removeElementAndRefinements(collection, from: node) }
        guard !value.series.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        for (name, content) in [("calibre:series", value.series), ("calibre:series_index", value.seriesIndex)] where !content.isEmpty {
            let entry = XMLElement(name: opfName("meta")); setAttribute(entry, "name", name); setAttribute(entry, "content", content); node.addChild(entry)
        }
        if isEPUB3 {
            let id = uniqueID("folio-series")
            let collection = XMLElement(name: opfName("meta")); setAttribute(collection, "property", "belongs-to-collection"); setAttribute(collection, "id", id); collection.stringValue = value.series; node.addChild(collection)
            for (property, value) in [("collection-type", "series"), ("group-position", value.seriesIndex)] where !value.isEmpty {
                let refinement = XMLElement(name: opfName("meta")); setAttribute(refinement, "refines", "#" + id); setAttribute(refinement, "property", property); refinement.stringValue = value; node.addChild(refinement)
            }
        }
    }

    private func refreshModified(in node: XMLElement) {
        guard isEPUB3 else { return }
        let old = children("meta", in: node).filter { $0.attribute(forName: "property")?.stringValue == "dcterms:modified" }
        for item in old { item.detach() }
        let item = XMLElement(name: opfName("meta")); setAttribute(item, "property", "dcterms:modified")
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime]
        item.stringValue = formatter.string(from: Date()); node.addChild(item)
    }

    private func setAttribute(_ element: XMLElement, _ name: String, _ value: String) {
        if let attribute = element.attribute(forName: name) { attribute.stringValue = value }
        else { element.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode) }
    }

    private func opfName(_ name: String) -> String {
        let rootName = package.rootElement()?.name ?? "package"
        if let colon = rootName.firstIndex(of: ":") { return String(rootName[..<colon]) + ":" + name }
        return name
    }

    private func uniqueID(_ base: String) -> String {
        let ids = Set((try? package.nodes(forXPath: "//@id"))?.compactMap(\.stringValue) ?? [])
        var id = base; var suffix = 2
        while ids.contains(id) { id = base + "-\(suffix)"; suffix += 1 }
        return id
    }

    private func syncPackage() throws {
        let data = package.xmlData(options: [.nodePreserveAll])
        _ = try Self.parseXML(data)
        archive.entries[packagePath] = data
    }

    private func checkRequiredStructure() throws {
        guard let manifest, let spine else { throw EPUBError.invalid("Отсутствует manifest или spine.") }
        var ids = Set<String>()
        for item in children("item", in: manifest) {
            guard let id = item.attribute(forName: "id")?.stringValue, !id.isEmpty, ids.insert(id).inserted,
                  let href = item.attribute(forName: "href")?.stringValue, let path = Self.resolve(href, relativeTo: packagePath), archive.entries[path] != nil else {
                throw EPUBError.invalid("Манифест EPUB содержит повторяющийся ID, небезопасную ссылку или отсутствующий файл.")
            }
        }
        for ref in children("itemref", in: spine) {
            guard let id = ref.attribute(forName: "idref")?.stringValue, ids.contains(id) else { throw EPUBError.invalid("Список чтения ссылается на отсутствующий ресурс.") }
        }
    }

    private func rewriteImageReferences(from oldPath: String, to newPath: String) throws {
        for resource in resources where ["application/xhtml+xml", "image/svg+xml"].contains(resource.mediaType) {
            guard let data = archive.entries[resource.id] else { continue }
            let document = try Self.parseXML(data)
            let attributes = (try? document.nodes(forXPath: "//@src | //@href | //@*[local-name()='href']")) ?? []
            var changed = false
            for attribute in attributes {
                guard let value = attribute.stringValue, Self.resolve(value, relativeTo: resource.id) == oldPath else { continue }
                attribute.stringValue = Self.relativePath(from: resource.id, to: newPath); changed = true
            }
            if changed { archive.entries[resource.id] = document.xmlData(options: [.nodePreserveAll]) }
        }
    }

    private static let scriptTypes = ["application/javascript", "text/javascript", "application/ecmascript", "text/ecmascript"]

    private struct ReferenceBase {
        var path: String
        var directory = false
        var external = false
    }

    private static func resourceString(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }

    private static func referenceParts(_ value: String) -> (String, String) {
        let end = value.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? value.endIndex
        return (String(value[..<end]), String(value[end...]))
    }

    private static func externalReference(_ value: String) -> Bool {
        value.hasPrefix("//") || value.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil
    }

    private static func referencePath(_ value: String, base: ReferenceBase) -> String? {
        guard !base.external, !externalReference(value) else { return nil }
        let path = referenceParts(value).0
        guard let decoded = path.removingPercentEncoding, !decoded.contains("\\"), !decoded.contains("\0") else { return nil }
        if decoded.isEmpty { return base.directory ? nil : base.path }
        var components = decoded.hasPrefix("/") ? [] : base.path.split(separator: "/").map(String.init)
        if !decoded.hasPrefix("/") && !base.directory && !components.isEmpty { components.removeLast() }
        for component in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                guard !components.isEmpty else { return nil }; components.removeLast()
            } else { components.append(String(component)) }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

    private static func derivedBase(_ value: String, from parent: ReferenceBase) -> ReferenceBase {
        guard !externalReference(value), !parent.external, let path = referencePath(value, base: parent) else {
            return ReferenceBase(path: "", directory: false, external: true)
        }
        return ReferenceBase(path: path, directory: referenceParts(value).0.hasSuffix("/"))
    }

    private static func rewriteReference(_ value: String, base: ReferenceBase, from oldPath: String, to newPath: String, removing: Bool = false) -> String {
        let (path, suffix) = referenceParts(value)
        // Fragment-only references remain correct when their own document is renamed.
        guard !path.isEmpty, referencePath(value, base: base) == oldPath else { return value }
        if removing { return "data:," }
        let result: String
        if path.hasPrefix("/") { result = "/" + newPath }
        else {
            let source = base.directory ? (base.path.isEmpty ? "__base__" : base.path + "/__base__") : base.path
            let relative = relativePath(from: source, to: newPath)
            result = path.hasPrefix("./") && !relative.hasPrefix(".") ? "./" + relative : relative
        }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "%?#"))
        return (result.addingPercentEncoding(withAllowedCharacters: allowed) ?? result) + suffix
    }

    private static func rewriteXMLReferences(_ xml: XMLDocument, path: String, from oldPath: String, to newPath: String) throws -> Bool {
        guard let root = xml.rootElement() else { return false }
        let documentBase = ReferenceBase(path: path)
        var htmlBase = documentBase
        if root.localName?.lowercased() == "html", let element = try xml.nodes(forXPath: "//*[local-name()='base'][@href]").first as? XMLElement,
           let value = element.attribute(forName: "href")?.stringValue {
            htmlBase = derivedBase(value, from: documentBase)
        }
        var changed = false
        let uriAttributes: Set<String> = ["href", "src", "poster", "data", "action", "formaction", "cite", "longdesc", "background", "textref", "full-path"]
        func walk(_ element: XMLElement, base inherited: ReferenceBase) throws {
            var base = inherited
            if let xmlBase = element.attributes?.first(where: { $0.name == "xml:base" || ($0.localName == "base" && $0.uri == "http://www.w3.org/XML/1998/namespace") }), let value = xmlBase.stringValue {
                let nextBase = Self.derivedBase(value, from: inherited)
                let rewritten = Self.rewriteReference(value, base: inherited, from: oldPath, to: newPath)
                if rewritten != value { xmlBase.stringValue = rewritten; changed = true }
                base = nextBase
            }
            let name = element.localName?.lowercased() ?? ""
            if name == "script" {
                let type = (element.attribute(forName: "type")?.stringValue ?? "").lowercased().split(separator: ";").first.map(String.init) ?? ""
                let executable = type.isEmpty || Self.scriptTypes.contains(type) || type == "module"
                if executable && (!(element.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || element.attribute(forName: "src") != nil) {
                    throw EPUBError.invalid("Книга содержит исполняемые сценарии. Безопасное переименование файлов с динамическими ссылками недоступно.")
                }
            }
            for attribute in element.attributes ?? [] {
                guard let value = attribute.stringValue else { continue }
                let attributeName = attribute.localName?.lowercased() ?? ""
                if (!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attributeName.hasPrefix("on") && attributeName.count > 2) || value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("javascript:") {
                    throw EPUBError.invalid("Книга содержит исполняемые сценарии. Безопасное переименование файлов с динамическими ссылками недоступно.")
                }
                let rewritten: String
                if attributeName == "style" {
                    rewritten = Self.rewriteCSSReferences(value, base: base, from: oldPath, to: newPath)
                } else if ["srcset", "imagesrcset"].contains(attributeName) {
                    rewritten = Self.rewriteSourceSet(value, base: base, from: oldPath, to: newPath)
                } else if attributeName == "uri" && name == "cipherreference" && path == "META-INF/encryption.xml" {
                    rewritten = Self.rewriteReference(value, base: ReferenceBase(path: "", directory: true), from: oldPath, to: newPath)
                } else if ["animate", "set"].contains(name), Self.animationReferencesResource(element), ["from", "to", "values"].contains(attributeName) {
                    rewritten = value.components(separatedBy: ";").map { Self.rewriteReference($0, base: base, from: oldPath, to: newPath) }.joined(separator: ";")
                } else if name == "meta", attributeName == "content", element.attribute(forName: "http-equiv")?.stringValue?.lowercased() == "refresh" {
                    rewritten = Self.rewriteRefresh(value, base: base, from: oldPath, to: newPath)
                } else if uriAttributes.contains(attributeName) {
                    rewritten = Self.rewriteReference(value, base: name == "base" ? documentBase : base, from: oldPath, to: newPath)
                } else { continue }
                if rewritten != value { attribute.stringValue = rewritten; changed = true }
            }
            if name == "style", let value = element.stringValue {
                let rewritten = Self.rewriteCSSReferences(value, base: base, from: oldPath, to: newPath)
                if rewritten != value { element.stringValue = rewritten; changed = true }
            }
            for child in (element.children ?? []).compactMap({ $0 as? XMLElement }) { try walk(child, base: base) }
        }
        try walk(root, base: htmlBase)
        // SVG/XML can attach CSS through an xml-stylesheet processing instruction.
        for node in xml.children ?? [] where node.kind == .processingInstruction && node.name == "xml-stylesheet" {
            guard let value = node.stringValue,
                  let regex = try? NSRegularExpression(pattern: #"\bhref\s*=\s*(["'])(.*?)\1"#, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let range = Range(match.range(at: 2), in: value) else { continue }
            let old = String(value[range]); let new = rewriteReference(old, base: documentBase, from: oldPath, to: newPath)
            if old != new { node.stringValue = value.replacingCharacters(in: range, with: new); changed = true }
        }
        return changed
    }

    private static func removeXMLReferences(_ xml: XMLDocument, path: String, deletedPath: String) throws -> Bool {
        guard let root = xml.rootElement() else { return false }
        let documentBase = ReferenceBase(path: path)
        var htmlBase = documentBase
        if root.localName?.lowercased() == "html", let element = try xml.nodes(forXPath: "//*[local-name()='base'][@href]").first as? XMLElement,
           let href = element.attribute(forName: "href")?.stringValue {
            guard referencePath(href, base: documentBase) != deletedPath else {
                throw EPUBError.invalid("Удаляемый файл задаёт базовый адрес ссылок. Сначала измените base в зависимом документе.")
            }
            htmlBase = derivedBase(href, from: documentBase)
        }
        var changed = false
        var affectedLists: [XMLElement] = []
        let uriAttributes: Set<String> = ["href", "src", "poster", "data", "action", "formaction", "cite", "longdesc", "background", "textref", "full-path"]
        func matches(_ value: String?, _ base: ReferenceBase) -> Bool {
            guard let value else { return false }
            return referencePath(value.trimmingCharacters(in: .whitespacesAndNewlines), base: base) == deletedPath
        }
        func ancestor(_ element: XMLElement, named name: String) -> XMLElement? {
            var node = element.parent as? XMLElement
            while let current = node {
                if current.localName?.lowercased() == name { return current }
                node = current.parent as? XMLElement
            }
            return nil
        }
        func walk(_ element: XMLElement, inherited: ReferenceBase) throws {
            var base = inherited
            let xmlBase = element.attributes?.first(where: { $0.name == "xml:base" || ($0.localName == "base" && $0.uri == "http://www.w3.org/XML/1998/namespace") })
            if let value = xmlBase?.stringValue {
                guard !matches(value, inherited) else {
                    throw EPUBError.invalid("Удаляемый файл задаёт базовый адрес ссылок. Сначала измените base в зависимом документе.")
                }
                base = derivedBase(value, from: inherited)
            }
            let name = element.localName?.lowercased() ?? ""
            // NCX children are promoted when their parent entry points to the removed page.
            // Do not discard their chapters along with the removed chapter's navigation entry.
            let directChildren = (element.children ?? []).compactMap { $0 as? XMLElement }
            let removesNavigation = ["navpoint", "pagetarget", "navtarget"].contains(name) && directChildren.contains { child in
                let childBase = child.attribute(forName: "xml:base")?.stringValue.map { derivedBase($0, from: base) } ?? base
                return child.localName?.lowercased() == "content" && matches(child.attribute(forName: "src")?.stringValue, childBase)
            }
            if removesNavigation, xmlBase != nil, directChildren.contains(where: { $0.localName?.lowercased() == "navpoint" }) {
                throw EPUBError.invalid("Вложенное оглавление использует xml:base. Сначала измените его ссылки перед удалением страницы.")
            }
            for child in directChildren where child.parent === element { try walk(child, inherited: base) }
            if removesNavigation {
                if let parent = element.parent as? XMLElement {
                    var position = element.index
                    for child in (element.children ?? []).compactMap({ $0 as? XMLElement }) where child.localName?.lowercased() == "navpoint" {
                        child.detach(); parent.insertChild(child, at: position); position += 1
                    }
                }
                element.detach(); changed = true; return
            }
            for attribute in element.attributes ?? [] {
                guard let value = attribute.stringValue else { continue }
                let attrName = attribute.localName?.lowercased() ?? ""
                if attrName == "style" {
                    let new = rewriteCSSReferences(value, base: base, from: deletedPath, to: deletedPath, removing: true)
                    if new != value { attribute.stringValue = new; changed = true }
                } else if ["srcset", "imagesrcset"].contains(attrName) {
                    let new = removeSourceSetReferences(value, base: base, deletedPath: deletedPath)
                    if new != value {
                        if new.isEmpty { attribute.detach() } else { attribute.stringValue = new }
                        changed = true
                    }
                } else if name == "cipherreference", attrName == "uri", path == "META-INF/encryption.xml", matches(value, ReferenceBase(path: "", directory: true)) {
                    (ancestor(element, named: "encrypteddata") ?? element).detach(); changed = true; return
                } else if ["animate", "set"].contains(name), animationReferencesResource(element), ["from", "to", "values"].contains(attrName), value.components(separatedBy: ";").contains(where: { matches($0, base) }) {
                    element.detach(); changed = true; return
                } else if name == "meta", attrName == "content", element.attribute(forName: "http-equiv")?.stringValue?.lowercased() == "refresh" {
                    if rewriteRefresh(value, base: base, from: deletedPath, to: "__folio_removed_resource__") != value {
                        element.detach(); changed = true; return
                    }
                } else if uriAttributes.contains(attrName), matches(value, base) {
                    if ["link", "reference", "source"].contains(name) || (["img", "image", "use", "iframe", "embed"].contains(name) && ["src", "href"].contains(attrName)) {
                        // Preserve meaningful alternative text when removing an HTML image.
                        if name == "img", let alt = element.attribute(forName: "alt")?.stringValue, !alt.isEmpty,
                           let parent = element.parent as? XMLElement {
                            parent.insertChild(XMLNode.text(withStringValue: alt) as! XMLNode, at: element.index)
                        }
                        element.detach(); changed = true; return
                    }
                    if ["text", "audio", "video"].contains(name), element.uri == "http://www.w3.org/ns/SMIL", let par = ancestor(element, named: "par") {
                        par.detach(); changed = true; return
                    }
                    if name == "a", ancestor(element, named: "nav") != nil {
                        if let li = ancestor(element, named: "li") { affectedLists.append(li) }
                        let prefix = element.prefix.map { $0.isEmpty ? "" : $0 + ":" } ?? ""
                        element.name = prefix + "span"
                    }
                    attribute.detach(); changed = true
                }
            }
            if name == "style", let text = element.stringValue {
                let new = rewriteCSSReferences(text, base: base, from: deletedPath, to: deletedPath, removing: true)
                if new != text { element.stringValue = new; changed = true }
            }
        }
        try walk(root, inherited: htmlBase)
        for li in affectedLists where li.parent != nil {
            if try li.nodes(forXPath: ".//*[local-name()='a'][@href]").isEmpty { li.detach() }
        }
        // Removing empty leaf groups can make their ancestors empty as well.
        if !affectedLists.isEmpty {
            for node in try xml.nodes(forXPath: "//*[local-name()='nav']//*[local-name()='li']").reversed() {
                guard let li = node as? XMLElement else { continue }
                if try li.nodes(forXPath: ".//*[local-name()='a'][@href]").isEmpty { li.detach() }
            }
            for nav in try xml.nodes(forXPath: "//*[local-name()='nav']") {
                guard let nav = nav as? XMLElement else { continue }
                let types = nav.attributes?.first(where: { $0.localName == "type" && ($0.prefix == "epub" || $0.uri == "http://www.idpf.org/2007/ops") })?.stringValue ?? ""
                if types.split(whereSeparator: { $0.isWhitespace }).contains("toc"), try nav.nodes(forXPath: ".//*[local-name()='a'][@href]").isEmpty {
                    throw EPUBError.invalid("Удаление оставит оглавление без ссылок. Сначала добавьте в него оставшиеся главы.")
                }
                // Empty optional landmarks/page-list sections are no longer useful.
                if !types.split(whereSeparator: { $0.isWhitespace }).contains("toc"), try nav.nodes(forXPath: ".//*[local-name()='a'][@href]").isEmpty { nav.detach() }
            }
        }
        if root.localName?.lowercased() == "ncx", changed {
            let points = try xml.nodes(forXPath: "//*[local-name()='navPoint']")
            guard !points.isEmpty else { throw EPUBError.invalid("Удаление оставит оглавление без ссылок. Сначала добавьте в него оставшиеся главы.") }
            for (index, node) in try xml.nodes(forXPath: "//*[local-name()='navPoint' or local-name()='pageTarget' or local-name()='navTarget']").enumerated() {
                guard let element = node as? XMLElement else { continue }
                if let order = element.attribute(forName: "playOrder") { order.stringValue = String(index + 1) }
            }
            for node in try xml.nodes(forXPath: "//*[local-name()='pageList' or local-name()='navList']") {
                if try node.nodes(forXPath: ".//*[local-name()='content'][@src]").isEmpty { node.detach() }
            }
            let pages = try xml.nodes(forXPath: "//*[local-name()='pageTarget']").compactMap { $0 as? XMLElement }
            for node in try xml.nodes(forXPath: "//*[local-name()='meta'][@name='dtb:totalPageCount' or @name='dtb:maxPageNumber']") {
                guard let meta = node as? XMLElement else { continue }
                let value = meta.attribute(forName: "name")?.stringValue == "dtb:totalPageCount" ? pages.count : (pages.compactMap { Int($0.attribute(forName: "value")?.stringValue ?? "") }.max() ?? 0)
                meta.attribute(forName: "content")?.stringValue = String(value)
            }
        }
        for node in xml.children ?? [] where node.kind == .processingInstruction && node.name == "xml-stylesheet" {
            guard let value = node.stringValue,
                  let regex = try? NSRegularExpression(pattern: #"\bhref\s*=\s*(["'])(.*?)\1"#, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let range = Range(match.range(at: 2), in: value), matches(String(value[range]), documentBase) else { continue }
            node.detach(); changed = true
        }
        return changed
    }

    private static func removeSourceSetReferences(_ value: String, base: ReferenceBase, deletedPath: String) -> String {
        // Follow srcset URL tokens; a data URI can contain commas, so splitting on commas
        // alone would corrupt surviving candidates.
        var kept: [String] = [], cursor = value.startIndex, removed = false
        while cursor < value.endIndex {
            while cursor < value.endIndex && (value[cursor].isWhitespace || value[cursor] == ",") { cursor = value.index(after: cursor) }
            let start = cursor
            while cursor < value.endIndex && !value[cursor].isWhitespace { cursor = value.index(after: cursor) }
            var urlEnd = cursor
            while urlEnd > start && value[value.index(before: urlEnd)] == "," { urlEnd = value.index(before: urlEnd) }
            if urlEnd == start { continue }
            let url = String(value[start..<urlEnd])
            if urlEnd == cursor { while cursor < value.endIndex && value[cursor] != "," { cursor = value.index(after: cursor) } }
            let candidate = String(value[start..<(urlEnd < cursor && value[value.index(before: cursor)] == "," ? urlEnd : cursor)]).trimmingCharacters(in: .whitespacesAndNewlines)
            if referencePath(url, base: base) == deletedPath { removed = true }
            else { kept.append(candidate) }
        }
        return removed ? kept.joined(separator: ", ") : value
    }

    private static func animationReferencesResource(_ element: XMLElement) -> Bool {
        let target = (element.attribute(forName: "attributeName")?.stringValue ?? "").split(separator: ":").last.map(String.init) ?? ""
        return ["href", "src", "poster", "data"].contains(target.lowercased())
    }

    private static func rewriteRefresh(_ value: String, base: ReferenceBase, from oldPath: String, to newPath: String) -> String {
        guard let match = value.range(of: #"(?i)(?:^|;)\s*url\s*=\s*"#, options: .regularExpression) else { return value }
        var start = match.upperBound, end = value.endIndex
        while end > start && value[value.index(before: end)].isWhitespace { end = value.index(before: end) }
        if start < end, ["\"", "'"].contains(value[start]), value[value.index(before: end)] == value[start] {
            start = value.index(after: start); end = value.index(before: end)
        }
        let rewritten = rewriteReference(String(value[start..<end]), base: base, from: oldPath, to: newPath)
        return value.replacingCharacters(in: start..<end, with: rewritten)
    }

    private static func rewriteSourceSet(_ value: String, base: ReferenceBase, from oldPath: String, to newPath: String) -> String {
        var result = "", cursor = value.startIndex
        while cursor < value.endIndex {
            while cursor < value.endIndex && (value[cursor].isWhitespace || value[cursor] == ",") { result.append(value[cursor]); cursor = value.index(after: cursor) }
            let start = cursor
            while cursor < value.endIndex && !value[cursor].isWhitespace { cursor = value.index(after: cursor) }
            var end = cursor
            while end > start && value[value.index(before: end)] == "," { end = value.index(before: end) }
            if end > start { result += rewriteReference(String(value[start..<end]), base: base, from: oldPath, to: newPath) }
            result += value[end..<cursor]
            // Descriptors continue to the next comma. A comma ending the URL already ended the candidate.
            if end == cursor {
                while cursor < value.endIndex && value[cursor] != "," { result.append(value[cursor]); cursor = value.index(after: cursor) }
            }
        }
        return result
    }

    private static func decodeCSSEscapes(_ value: String) -> String {
        var result = "", cursor = value.startIndex
        while cursor < value.endIndex {
            let character = value[cursor]; cursor = value.index(after: cursor)
            guard character == "\\", cursor < value.endIndex else { result.append(character); continue }
            if value[cursor] == "\n" || value[cursor] == "\r" { cursor = value.index(after: cursor); continue }
            var hex = ""
            while cursor < value.endIndex && hex.count < 6 && value[cursor].isHexDigit { hex.append(value[cursor]); cursor = value.index(after: cursor) }
            if !hex.isEmpty {
                if let integer = UInt32(hex, radix: 16), let scalar = UnicodeScalar(integer) { result.unicodeScalars.append(scalar) }
                if cursor < value.endIndex && value[cursor].isWhitespace { cursor = value.index(after: cursor) }
            } else { result.append(value[cursor]); cursor = value.index(after: cursor) }
        }
        return result
    }

    private static func rewriteCSSReferences(_ text: String, base: ReferenceBase, from oldPath: String, to newPath: String, removing: Bool = false) -> String {
        var result = "", cursor = text.startIndex
        var functions: [String] = []
        func skipString(_ start: String.Index) -> String.Index {
            let quote = text[start]; var position = text.index(after: start)
            while position < text.endIndex {
                if text[position] == "\\" { position = text.index(after: position); if position < text.endIndex { position = text.index(after: position) }; continue }
                let current = text[position]; position = text.index(after: position)
                if current == quote { return position }
            }
            return position
        }
        func identifierEnd(_ start: String.Index) -> String.Index {
            var position = start
            while position < text.endIndex {
                if text[position] == "\\" {
                    position = text.index(after: position)
                    var digits = 0
                    while position < text.endIndex && digits < 6 && text[position].isHexDigit { position = text.index(after: position); digits += 1 }
                    if digits == 0 { if position < text.endIndex { position = text.index(after: position) } }
                    else if position < text.endIndex && text[position].isWhitespace { position = text.index(after: position) }
                } else if text[position].isLetter || text[position].isNumber || text[position] == "-" || text[position] == "_" {
                    position = text.index(after: position)
                } else { break }
            }
            return position
        }
        func skipSpace(_ start: String.Index) -> String.Index {
            var position = start
            while position < text.endIndex {
                if text[position].isWhitespace { position = text.index(after: position) }
                else if text[position...].hasPrefix("/*") {
                    position = text.range(of: "*/", range: text.index(position, offsetBy: 2)..<text.endIndex)?.upperBound ?? text.endIndex
                } else { break }
            }
            return position
        }
        while cursor < text.endIndex {
            if text[cursor...].hasPrefix("/*") {
                let end = text.range(of: "*/", range: text.index(cursor, offsetBy: 2)..<text.endIndex)?.upperBound ?? text.endIndex
                result += text[cursor..<end]; cursor = end; continue
            }
            var start: String.Index?, contentEnd: String.Index?, tokenEnd: String.Index?
            let nameStart = text[cursor] == "@" ? text.index(after: cursor) : cursor
            let nameEnd = identifierEnd(nameStart)
            let name = decodeCSSEscapes(String(text[nameStart..<nameEnd])).lowercased()
            if text[cursor] == "@" && name == "import" {
                let position = skipSpace(nameEnd)
                if position < text.endIndex && (text[position] == "\"" || text[position] == "'") {
                    let end = skipString(position)
                    if end > text.index(after: position) && text[text.index(before: end)] == text[position] {
                        start = text.index(after: position); contentEnd = text.index(before: end); tokenEnd = end
                    }
                }
            } else if text[cursor] != "@" && name == "url" {
                var position = skipSpace(nameEnd)
                if position < text.endIndex && text[position] == "(" {
                    position = text.index(after: position)
                    while position < text.endIndex && text[position].isWhitespace { position = text.index(after: position) }
                    if position < text.endIndex && (text[position] == "\"" || text[position] == "'") {
                        let end = skipString(position)
                        var close = end
                        while close < text.endIndex && text[close].isWhitespace { close = text.index(after: close) }
                        if end > text.index(after: position), text[text.index(before: end)] == text[position], close < text.endIndex, text[close] == ")" {
                            start = text.index(after: position); contentEnd = text.index(before: end); tokenEnd = text.index(after: close)
                        }
                    } else {
                        let begin = position
                        while position < text.endIndex && text[position] != ")" {
                            if text[position] == "\\" { position = text.index(after: position); if position == text.endIndex { break } }
                            position = text.index(after: position)
                        }
                        if position < text.endIndex {
                            var end = position
                            while end > begin && text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
                            start = begin; contentEnd = end; tokenEnd = text.index(after: position)
                        }
                    }
                }
            }
            if let start, let contentEnd, let tokenEnd {
                let raw = String(text[start..<contentEnd]); let decoded = decodeCSSEscapes(raw)
                let rewritten = rewriteReference(decoded, base: base, from: oldPath, to: newPath, removing: removing)
                result += text[cursor..<start]
                result += rewritten == decoded ? raw : rewritten
                result += text[contentEnd..<tokenEnd]
                cursor = tokenEnd; continue
            }
            if text[cursor] == "\"" || text[cursor] == "'" {
                let end = skipString(cursor)
                if ["image-set", "-webkit-image-set", "image"].contains(functions.last ?? ""), end > text.index(after: cursor), text[text.index(before: end)] == text[cursor] {
                    let contents = text.index(after: cursor)..<text.index(before: end)
                    let raw = String(text[contents]); let decoded = decodeCSSEscapes(raw)
                    let rewritten = rewriteReference(decoded, base: base, from: oldPath, to: newPath, removing: removing)
                    result.append(text[cursor]); result += rewritten == decoded ? raw : rewritten; result.append(text[cursor])
                } else { result += text[cursor..<end] }
                cursor = end
            } else if nameEnd > nameStart {
                result += text[cursor..<nameEnd]; cursor = nameEnd
                if cursor < text.endIndex && text[cursor] == "(" { functions.append(name); result.append("("); cursor = text.index(after: cursor) }
            } else {
                if text[cursor] == "(" { functions.append("") }
                else if text[cursor] == ")" && !functions.isEmpty { functions.removeLast() }
                result.append(text[cursor]); cursor = text.index(after: cursor)
            }
        }
        return result
    }

    private static func relativePath(from source: String, to destination: String) -> String {
        var base = source.split(separator: "/").dropLast().map(String.init)
        var target = destination.split(separator: "/").map(String.init)
        while !base.isEmpty && !target.isEmpty && base.first == target.first { base.removeFirst(); target.removeFirst() }
        return (Array(repeating: "..", count: base.count) + target).joined(separator: "/")
    }

    private static func firstYear(_ value: String) -> String {
        guard let range = value.range(of: "[0-9]{4}", options: .regularExpression) else { return "" }
        return String(value[range])
    }

    /// Resolve relative EPUB hrefs without allowing traversal outside the archive.
    private static func resolve(_ href: String, relativeTo source: String) -> String? {
        let withoutFragment = String(href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard let decoded = withoutFragment.removingPercentEncoding, !decoded.isEmpty,
              !decoded.hasPrefix("/"), !decoded.contains("\\"), !decoded.contains(":"), !decoded.contains("\0"), !decoded.contains("?") else { return nil }
        var parts = source.isEmpty ? [] : source.split(separator: "/").dropLast().map(String.init)
        for part in decoded.split(separator: "/", omittingEmptySubsequences: false) {
            if part == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast() }
            else if part == "." { continue }
            else if part.isEmpty { return nil }
            else { parts.append(String(part)) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }
}
