import Foundation

/// Source strings are Russian; catalog values are English, German, French and Spanish.
/// User metadata and book contents are never translated.
enum FolioLocalization {
    static let supported = ["ru", "en", "de", "fr", "es"]
    static func resolvedLanguage(selection: String, preferred: [String] = Locale.preferredLanguages) -> String {
        if supported.contains(selection) { return selection }
        guard selection == "auto" else { return "en" }
        for identifier in preferred {
            let language = identifier.replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init) ?? ""
            if supported.contains(language) { return language }
        }
        return "en"
    }
    static var currentLanguage: String { resolvedLanguage(selection: UserDefaults.standard.string(forKey: "folio.language") ?? "auto") }
    static func string(_ source: String, language: String) -> String {
        guard language != "ru", let index = ["en", "de", "fr", "es"].firstIndex(of: language) else { return source }
        return translated(source, index: index, depth: 0)
    }

    private static func translated(_ source: String, index: Int, depth: Int) -> String {
        if let values = catalog[source], index < values.count { return values[index] }
        // Errors originate in independent EPUB/network modules. Translate their
        // known message templates while preserving filenames and server details.
        for (template, expression) in errorPatterns {
            guard let match = expression.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                  let translations = catalog[template] else { continue }
            let segments = translations[index].components(separatedBy: "%@")
            guard segments.count == match.numberOfRanges else { return source }
            var result = segments[0]
            for group in 1..<match.numberOfRanges {
                guard let range = Range(match.range(at: group), in: source) else { return source }
                let capture = String(source[range])
                result += (depth < 4 ? translated(capture, index: index, depth: depth + 1) : capture) + segments[group]
            }
            return result
        }
        return source
    }

    private static let errorPatterns: [(String, NSRegularExpression)] = [
        "Не удалось подтвердить замену книги. Проверенная резервная копия: %@",
        "Не удалось загрузить обложку: ответ сайта %@.",
        "Не поддерживается кодировка ресурса %@. Используйте UTF-8 или UTF-16.",
        "Не удалось прочитать CSS для обновления ссылок: %@",
        "Не удалось безопасно обновить ссылки в %@: %@",
        "Отсутствует ресурс: %@", "Ошибка XML: %@", "Некорректный XML: %@",
        "Сайт вернул ошибку HTTP %@. Попробуйте другой источник или повторите позже.",
        "%@ не предоставил результаты. Откройте сайт в браузере и вставьте прямую ссылку на страницу книги."
    ].compactMap { template in
        let pattern = "^" + template.components(separatedBy: "%@").map(NSRegularExpression.escapedPattern(for:)).joined(separator: "(.*?)") + "$"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        return (template, expression)
    }

    static let catalog: [String: [String]] = {
        var result: [String: [String]] = [:]
        for line in translations.split(separator: "\n") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false).map { String($0).replacingOccurrences(of: "\\n", with: "\n") }
            guard cells.count == 5 else { continue }
            result[cells[0]] = Array(cells.dropFirst())
        }
        return result
    }()

    private static let translations = #"""
Не удалось подтвердить замену книги. Проверенная резервная копия: %@|Could not verify replacement. Verified backup: %@|Der Austausch konnte nicht bestätigt werden. Geprüfte Sicherung: %@|Impossible de confirmer le remplacement. Sauvegarde vérifiée : %@|No se pudo confirmar la sustitución. Copia de seguridad verificada: %@
Для этого замечания нет однозначного исправления. Используйте редактор исходного кода.|No unambiguous repair is available. Use the source editor.|Keine eindeutige Korrektur verfügbar. Verwenden Sie den Quelltexteditor.|Aucune correction univoque disponible. Utilisez l’éditeur de code source.|No hay una corrección inequívoca. Utilice el editor de código fuente.
Автоматическое исправление для этого файла недоступно.|Automatic repair is unavailable for this file.|Automatische Korrektur für diese Datei nicht verfügbar.|La correction automatique est indisponible pour ce fichier.|La corrección automática no está disponible para este archivo.
Исправление не прошло контрольную проверку EPUBCheck. Файл не изменён.|The repair failed EPUBCheck verification. The file is unchanged.|Die Korrektur hat die EPUBCheck-Prüfung nicht bestanden. Die Datei ist unverändert.|La correction a échoué à la vérification EPUBCheck. Le fichier est inchangé.|La corrección no superó la verificación EPUBCheck. El archivo no ha cambiado.
Закройте книгу во всех вкладках и завершите другие операции.|Close this book in every tab and finish other operations.|Schließen Sie dieses Buch in allen Tabs und beenden Sie andere Vorgänge.|Fermez ce livre dans tous les onglets et terminez les autres opérations.|Cierre el libro en todas las pestañas y termine las demás operaciones.
Ресурс недоступен для редактирования или файл изменён.|Resource is not editable or the file has changed.|Die Ressource ist nicht bearbeitbar oder die Datei wurde geändert.|La ressource n’est pas modifiable ou le fichier a changé.|El recurso no es editable o el archivo ha cambiado.
Открыть исходный код|Open source code|Quelltext öffnen|Ouvrir le code source|Abrir código fuente
Исправить ошибки|Repair errors|Fehler korrigieren|Corriger les erreurs|Corregir errores
Замечание|Issue|Meldung|Problème|Incidencia
Используйте кнопку применения внизу панели.|Use the apply button at the bottom of the inspector.|Verwenden Sie die Schaltfläche unten im Inspektor.|Utilisez le bouton d’application en bas de l’inspecteur.|Use el botón de aplicación al pie del inspector.
Проверить исправление|Check repair|Korrektur prüfen|Vérifier la correction|Verificar corrección
Применить проверенное исправление?|Apply verified repair?|Geprüfte Korrektur übernehmen?|Appliquer la correction vérifiée ?|¿Aplicar la corrección verificada?
Применить исправление|Apply repair|Korrektur übernehmen|Appliquer la correction|Aplicar corrección
Исходная книга будет заменена только после создания проверенной резервной копии.|The original book will be replaced only after creating a verified backup.|Das Originalbuch wird erst nach Erstellung einer geprüften Sicherung ersetzt.|Le livre original ne sera remplacé qu’après création d’une sauvegarde vérifiée.|El libro original solo se sustituirá después de crear una copia de seguridad verificada.
Проверка исправления…|Checking repair…|Korrektur wird geprüft…|Vérification de la correction…|Verificando corrección…
Сохранение исправления…|Saving repair…|Korrektur wird gespeichert…|Enregistrement de la correction…|Guardando corrección…
Исправление сохранено|Repair saved|Korrektur gespeichert|Correction enregistrée|Corrección guardada
Показать резервную копию|Reveal backup|Sicherung anzeigen|Afficher la sauvegarde|Mostrar copia de seguridad
Проверенное исправление|Verified repair|Geprüfte Korrektur|Correction vérifiée|Corrección verificada
Удалено замечаний: %d|Issues removed: %d|Behobene Meldungen: %d|Problèmes résolus : %d|Incidencias resueltas: %d
Новых замечаний нет. Исходная книга ещё не изменена.|No new issues. The original book has not been changed.|Keine neuen Meldungen. Das Originalbuch wurde noch nicht geändert.|Aucun nouveau problème. Le livre original n’a pas été modifié.|No hay nuevas incidencias. El libro original aún no se ha modificado.
Найти обложку…|Find cover…|Cover suchen…|Rechercher une couverture…|Buscar portada…
Поиск обложки|Cover search|Coversuche|Recherche de couverture|Búsqueda de portada
Название книги или автор|Book title or author|Buchtitel oder Autor|Titre du livre ou auteur|Título del libro o autor
Назад|Back|Zurück|Retour|Atrás
Вперёд|Forward|Vorwärts|Suivant|Adelante
Обновить страницу|Reload page|Seite neu laden|Recharger la page|Recargar página
Выбрать изображение|Select image|Bild auswählen|Sélectionner une image|Seleccionar imagen
Нажмите на нужную картинку на странице. Для перехода по ссылкам выключите выбор изображения.|Click the image on the page. Turn off image selection to follow links.|Klicken Sie auf das gewünschte Bild. Deaktivieren Sie die Bildauswahl, um Links zu öffnen.|Cliquez sur l’image souhaitée. Désactivez la sélection d’image pour suivre les liens.|Haga clic en la imagen. Desactive la selección de imagen para seguir enlaces.
Откройте картинку нужного размера, затем нажмите «Выбрать изображение». Также можно нажать на картинку с клавишей ⌥.|Open the image at the desired size, then click Select image. You can also hold ⌥ and click an image.|Öffnen Sie das Bild in der gewünschten Größe und klicken Sie auf Bild auswählen. Alternativ klicken Sie mit gedrückter ⌥-Taste auf ein Bild.|Ouvrez l’image à la taille souhaitée, puis cliquez sur Sélectionner une image. Vous pouvez aussi cliquer sur l’image en maintenant ⌥.|Abra la imagen al tamaño deseado y pulse Seleccionar imagen. También puede mantener ⌥ al hacer clic en una imagen.
Скрыть сообщение|Dismiss message|Meldung ausblenden|Masquer le message|Ocultar mensaje
Если сайт просит войти или пройти проверку, выполните её на странице либо выберите другой источник.|If the site asks you to sign in or complete a check, do so on the page or choose another source.|Wenn die Website eine Anmeldung oder Prüfung verlangt, führen Sie diese auf der Seite durch oder wählen Sie eine andere Quelle.|Si le site demande une connexion ou une vérification, effectuez-la sur la page ou choisissez une autre source.|Si el sitio solicita iniciar sesión o completar una verificación, hágalo en la página o elija otra fuente.
Использовать обложку|Use cover|Cover verwenden|Utiliser la couverture|Usar portada
Предпросмотр обложки|Cover preview|Covervorschau|Aperçu de la couverture|Vista previa de portada
Загрузка изображения…|Downloading image…|Bild wird geladen…|Téléchargement de l’image…|Descargando imagen…
Отменить загрузку|Cancel download|Download abbrechen|Annuler le téléchargement|Cancelar descarga
Выбранная обложка|Selected cover|Ausgewähltes Cover|Couverture sélectionnée|Portada seleccionada
Обложка изменится после нажатия «Использовать обложку».|The cover changes after you click Use cover.|Das Cover wird nach einem Klick auf Cover verwenden geändert.|La couverture changera après un clic sur Utiliser la couverture.|La portada cambiará cuando pulse Usar portada.
Выберите картинку на странице, чтобы посмотреть её перед применением.|Select an image on the page to preview it before applying.|Wählen Sie ein Bild auf der Seite, um es vor dem Übernehmen anzusehen.|Sélectionnez une image sur la page pour la prévisualiser avant de l’appliquer.|Seleccione una imagen de la página para verla antes de aplicarla.
Не удалось получить адрес изображения. Откройте оригинал картинки или выберите другую.|Could not get the image address. Open the original image or choose another.|Die Bildadresse konnte nicht ermittelt werden. Öffnen Sie das Originalbild oder wählen Sie ein anderes.|Impossible d’obtenir l’adresse de l’image. Ouvrez l’original ou choisissez une autre image.|No se pudo obtener la dirección de la imagen. Abra la original o elija otra.
Не удалось загрузить изображение.|Could not download the image.|Das Bild konnte nicht geladen werden.|Impossible de télécharger l’image.|No se pudo descargar la imagen.
Не удалось открыть страницу. Попробуйте обновить её или выберите другой источник.|Could not open the page. Reload it or choose another source.|Die Seite konnte nicht geöffnet werden. Laden Sie sie neu oder wählen Sie eine andere Quelle.|Impossible d’ouvrir la page. Rechargez-la ou choisissez une autre source.|No se pudo abrir la página. Recárguela o elija otra fuente.
Страница была закрыта WebKit. Нажмите «Обновить страницу».|WebKit closed the page. Click Reload page.|WebKit hat die Seite geschlossen. Klicken Sie auf Seite neu laden.|WebKit a fermé la page. Cliquez sur Recharger la page.|WebKit cerró la página. Pulse Recargar página.
Этот адрес нельзя открыть в поиске обложек.|This address cannot be opened in cover search.|Diese Adresse kann nicht in der Coversuche geöffnet werden.|Cette adresse ne peut pas être ouverte dans la recherche de couverture.|Esta dirección no se puede abrir en la búsqueda de portadas.
Сайт временно недоступен или ограничил доступ. Можно пройти проверку на странице, обновить её или выбрать другой источник.|The site is unavailable or has restricted access. Complete its check, reload the page or choose another source.|Die Website ist nicht verfügbar oder schränkt den Zugriff ein. Führen Sie die Prüfung durch, laden Sie die Seite neu oder wählen Sie eine andere Quelle.|Le site est indisponible ou limite l’accès. Effectuez la vérification, rechargez la page ou choisissez une autre source.|El sitio no está disponible o restringe el acceso. Complete la verificación, recargue la página o elija otra fuente.
Яндекс Картинки|Yandex Images|Yandex Bilder|Yandex Images|Yandex Imágenes
Яндекс Книги|Yandex Books|Yandex Bücher|Yandex Livres|Yandex Libros
Обложка должна загружаться по общедоступной ссылке HTTP или HTTPS.|The cover must use a public HTTP or HTTPS link.|Das Cover muss über einen öffentlichen HTTP- oder HTTPS-Link geladen werden.|La couverture doit utiliser un lien public HTTP ou HTTPS.|La portada debe usar un enlace público HTTP o HTTPS.
Сайт не вернул изображение. Выберите другую картинку.|The site did not return an image. Choose another.|Die Website hat kein Bild zurückgegeben. Wählen Sie ein anderes.|Le site n’a pas renvoyé d’image. Choisissez-en une autre.|El sitio no devolvió una imagen. Elija otra.
Не удалось загрузить обложку: ответ сайта %@.|Could not download the cover: website response %@.|Das Cover konnte nicht geladen werden: Website-Antwort %@.|Impossible de télécharger la couverture : réponse du site %@.|No se pudo descargar la portada: respuesta del sitio %@.
Изображение слишком велико. Выберите обложку до 20 МБ и 40 миллионов пикселей.|The image is too large. Choose a cover under 20 MB and 40 million pixels.|Das Bild ist zu groß. Wählen Sie ein Cover unter 20 MB und 40 Millionen Pixeln.|L’image est trop grande. Choisissez une couverture de moins de 20 Mo et 40 millions de pixels.|La imagen es demasiado grande. Elija una portada de menos de 20 MB y 40 millones de píxeles.
По выбранной ссылке нет поддерживаемого изображения.|The selected link has no supported image.|Der gewählte Link enthält kein unterstütztes Bild.|Le lien sélectionné ne contient pas d’image prise en charge.|El enlace seleccionado no contiene una imagen compatible.
Сайт перенаправляет загрузку слишком много раз.|The site redirected the download too many times.|Die Website hat den Download zu oft umgeleitet.|Le site a redirigé le téléchargement trop de fois.|El sitio redirigió la descarga demasiadas veces.
Проверка изменений…|Checking changes…|Änderungen werden geprüft…|Vérification des modifications…|Comprobando cambios…
Папка недоступна · Книг в кэше: %d|Folder unavailable · Cached books: %d|Ordner nicht verfügbar · Bücher im Cache: %d|Dossier indisponible · Livres en cache : %d|Carpeta no disponible · Libros en caché: %d
Страницы|Pages|Seiten|Pages|Páginas
Предыдущая страница|Previous page|Vorherige Seite|Page précédente|Página anterior
Следующая страница|Next page|Nächste Seite|Page suivante|Página siguiente
Страница %d из %d в главе|Page %d of %d in chapter|Seite %d von %d im Kapitel|Page %d sur %d du chapitre|Página %d de %d del capítulo
Страницы %d–%d из %d в главе|Pages %d–%d of %d in chapter|Seiten %d–%d von %d im Kapitel|Pages %d–%d sur %d du chapitre|Páginas %d–%d de %d del capítulo
Страниц в развороте|Pages per spread|Seiten pro Ansicht|Pages par vue|Páginas por vista
Одна страница|One page|Eine Seite|Une page|Una página
Две страницы|Two pages|Zwei Seiten|Deux pages|Dos páginas
Одна страница или разворот. В узком окне разворот временно заменяется одной страницей.|One page or a two-page spread. Narrow windows temporarily show a single page.|Eine Seite oder eine Doppelseite. In schmalen Fenstern wird vorübergehend eine einzelne Seite angezeigt.|Une page ou une double page. Les fenêtres étroites affichent temporairement une seule page.|Una página o una doble página. Las ventanas estrechas muestran temporalmente una sola página.
← → · Пробел · Жест трекпада|← → · Space · Trackpad gesture|← → · Leertaste · Trackpad-Geste|← → · Espace · Geste du trackpad|← → · Espacio · Gesto del trackpad
Перелистывайте страницы стрелками, клавишей пробела или горизонтальным жестом на трекпаде. Размер страниц подстраивается под окно и шрифт.|Turn pages using arrow keys, the space bar or a horizontal trackpad gesture. Pages adapt to the window and font size.|Blättern Sie mit den Pfeiltasten, der Leertaste oder einer horizontalen Trackpad-Geste. Die Seiten passen sich an Fenster und Schriftgröße an.|Tournez les pages avec les flèches, la barre d’espace ou un geste horizontal du trackpad. Les pages s’adaptent à la fenêtre et à la taille du texte.|Pase las páginas con las flechas, la barra espaciadora o un gesto horizontal del trackpad. Las páginas se adaptan a la ventana y al tamaño de letra.
Проверка книги…|Checking book…|Buch wird geprüft…|Vérification du livre…|Comprobando libro…
Файл изменён. Повторите проверку.|The file has changed. Check it again.|Die Datei wurde geändert. Prüfen Sie sie erneut.|Le fichier a changé. Vérifiez-le à nouveau.|El archivo ha cambiado. Compruébelo de nuevo.
Проверяется сохранённый EPUB. Несохранённые изменения открытой книги не учитываются.|The saved EPUB is checked. Unsaved changes to an open book are not included.|Die gespeicherte EPUB-Datei wird geprüft. Ungespeicherte Änderungen eines geöffneten Buchs werden nicht berücksichtigt.|La vérification porte sur l’EPUB enregistré. Les modifications non enregistrées d’un livre ouvert ne sont pas prises en compte.|Se comprueba el EPUB guardado. No se incluyen los cambios sin guardar de un libro abierto.
Файл книги недоступен.|The book file is unavailable.|Die Buchdatei ist nicht verfügbar.|Le fichier du livre est indisponible.|El archivo del libro no está disponible.
Файл книги изменился во время проверки. Проверьте его снова.|The book file changed during validation. Check it again.|Die Buchdatei wurde während der Prüfung geändert. Prüfen Sie sie erneut.|Le fichier du livre a changé pendant la vérification. Vérifiez-le à nouveau.|El archivo del libro cambió durante la comprobación. Compruébelo de nuevo.
Дерево с обложками|Cover tree|Baumansicht mit Buchcovern|Arborescence avec couvertures|Árbol con portadas
Масштаб книг|Book size|Buchgröße|Taille des livres|Tamaño de los libros
Масштаб доступен в режимах с обложками|Size is adjustable in cover views|Die Größe lässt sich in Coveransichten ändern|La taille est réglable dans les vues avec couvertures|El tamaño se ajusta en las vistas con portadas
Развёрнуто|Expanded|Ausgeklappt|Développé|Expandido
Свёрнуто|Collapsed|Eingeklappt|Réduit|Contraído
Показать боковую панель|Show sidebar|Seitenleiste einblenden|Afficher la barre latérale|Mostrar barra lateral
Скрыть боковую панель|Hide sidebar|Seitenleiste ausblenden|Masquer la barre latérale|Ocultar barra lateral
Режим чтения|Reading layout|Lesemodus|Mode de lecture|Modo de lectura
По главам|Chapter by chapter|Kapitelweise|Chapitre par chapitre|Por capítulos
Сплошное полотно|Continuous scroll|Fortlaufendes Scrollen|Défilement continu|Desplazamiento continuo
Вся книга прокручивается непрерывно, без переключения между главами.|Scroll through the entire book without switching between chapters.|Scrollen Sie durch das gesamte Buch, ohne zwischen Kapiteln wechseln zu müssen.|Faites défiler tout le livre sans devoir changer de chapitre.|Desplácese por todo el libro sin cambiar de capítulo.
Не удалось открыть режим чтения.|Could not open the reader.|Der Lesemodus konnte nicht geöffnet werden.|Impossible d’ouvrir le mode de lecture.|No se pudo abrir el modo de lectura.
Показать книги автора: %@|Show books by: %@|Bücher von %@ anzeigen|Afficher les livres de %@|Mostrar libros de %@
Удалить ресурс…|Delete resource…|Ressource löschen…|Supprimer la ressource…|Eliminar recurso…
Удалить ресурс из книги?|Delete this resource from the book?|Diese Ressource aus dem Buch löschen?|Supprimer cette ressource du livre ?|¿Eliminar este recurso del libro?
Файл будет удалён из EPUB. Оглавление, порядок чтения и внутренние ссылки будут обновлены. Связанные изображения сохранятся.|The file will be removed from the EPUB. The table of contents, reading order and internal links will be updated. Related images will be kept.|Die Datei wird aus dem EPUB entfernt. Inhaltsverzeichnis, Lesereihenfolge und interne Links werden aktualisiert. Verknüpfte Bilder bleiben erhalten.|Le fichier sera supprimé de l’EPUB. La table des matières, l’ordre de lecture et les liens internes seront mis à jour. Les images associées seront conservées.|El archivo se eliminará del EPUB. Se actualizarán el índice, el orden de lectura y los enlaces internos. Se conservarán las imágenes relacionadas.
Изменяемые файлы|Affected files|Betroffene Dateien|Fichiers concernés|Archivos afectados
Изменения вступят в силу после сохранения EPUB.|Changes take effect when the EPUB is saved.|Änderungen werden beim Sichern des EPUB wirksam.|Les modifications prendront effet lors de l’enregistrement de l’EPUB.|Los cambios se aplicarán al guardar el EPUB.
Удалить|Delete|Löschen|Supprimer|Eliminar
Этот ресурс нельзя удалить из EPUB.|This resource cannot be deleted from the EPUB.|Diese Ressource kann nicht aus dem EPUB gelöscht werden.|Cette ressource ne peut pas être supprimée de l’EPUB.|Este recurso no se puede eliminar del EPUB.
EPUB содержит цифровую подпись. Удаление ресурсов сделает её недействительной.|This EPUB has a digital signature. Deleting resources would invalidate it.|Dieses EPUB enthält eine digitale Signatur. Das Löschen von Ressourcen würde sie ungültig machen.|Cet EPUB contient une signature numérique. La suppression de ressources l’invaliderait.|Este EPUB contiene una firma digital. Eliminar recursos la invalidaría.
Нельзя удалить действующее оглавление EPUB.|The EPUB table of contents currently in use cannot be deleted.|Das verwendete EPUB-Inhaltsverzeichnis kann nicht gelöscht werden.|La table des matières utilisée par l’EPUB ne peut pas être supprimée.|No se puede eliminar el índice que utiliza el EPUB.
Нельзя удалить последнюю главу из порядка чтения EPUB.|The last chapter in the EPUB reading order cannot be deleted.|Das letzte Kapitel der EPUB-Lesereihenfolge kann nicht gelöscht werden.|Le dernier chapitre de l’ordre de lecture de l’EPUB ne peut pas être supprimé.|No se puede eliminar el último capítulo del orden de lectura del EPUB.
Ресурс используется как обязательный резервный вариант другого файла. Сначала измените зависимый ресурс.|This resource is a required fallback for another file. Update the dependent resource first.|Diese Ressource ist ein erforderlicher Ersatz für eine andere Datei. Ändern Sie zuerst die abhängige Ressource.|Cette ressource est une solution de repli obligatoire pour un autre fichier. Modifiez d’abord la ressource qui en dépend.|Este recurso es una alternativa obligatoria para otro archivo. Modifique primero el recurso que depende de él.
Книга содержит исполняемые сценарии. Безопасное удаление ресурсов с динамическими ссылками недоступно.|This book contains executable scripts. Resources with dynamic references cannot be safely deleted.|Dieses Buch enthält ausführbare Skripte. Ressourcen mit dynamischen Verweisen können nicht sicher gelöscht werden.|Ce livre contient des scripts exécutables. Les ressources avec des références dynamiques ne peuvent pas être supprimées en toute sécurité.|Este libro contiene scripts ejecutables. No se pueden eliminar de forma segura los recursos con referencias dinámicas.
Книга содержит неподдерживаемые динамические ссылки. Безопасное удаление ресурса недоступно.|This book contains unsupported dynamic references. The resource cannot be safely deleted.|Dieses Buch enthält nicht unterstützte dynamische Verweise. Die Ressource kann nicht sicher gelöscht werden.|Ce livre contient des références dynamiques non prises en charge. La ressource ne peut pas être supprimée en toute sécurité.|Este libro contiene referencias dinámicas no admitidas. El recurso no se puede eliminar de forma segura.
Удаляемый файл задаёт базовый адрес ссылок. Сначала измените base в зависимом документе.|The file to delete defines a base URL for references. Update base in the dependent document first.|Die zu löschende Datei definiert eine Basis-URL für Verweise. Ändern Sie zuerst base im abhängigen Dokument.|Le fichier à supprimer définit une URL de base pour les références. Modifiez d’abord base dans le document qui en dépend.|El archivo que se va a eliminar define una URL base para las referencias. Modifique primero base en el documento que depende de él.
Вложенное оглавление использует xml:base. Сначала измените его ссылки перед удалением страницы.|The nested table of contents uses xml:base. Update its references before deleting the page.|Das verschachtelte Inhaltsverzeichnis verwendet xml:base. Ändern Sie seine Verweise, bevor Sie die Seite löschen.|La table des matières imbriquée utilise xml:base. Modifiez ses références avant de supprimer la page.|El índice anidado utiliza xml:base. Modifique sus referencias antes de eliminar la página.
Удаление оставит оглавление без ссылок. Сначала добавьте в него оставшиеся главы.|Deleting this resource would leave the table of contents without links. Add the remaining chapters to it first.|Durch das Löschen hätte das Inhaltsverzeichnis keine Links mehr. Fügen Sie zuerst die verbleibenden Kapitel hinzu.|La suppression laisserait la table des matières sans liens. Ajoutez-y d’abord les chapitres restants.|La eliminación dejaría el índice sin enlaces. Añada primero los capítulos restantes.
Интерфейс|Interface|Oberfläche|Interface|Interfaz
Язык приложения|App language|App-Sprache|Langue de l’app|Idioma de la app
Автоматически|Automatic|Automatisch|Automatique|Automático
Оформление|Appearance|Erscheinungsbild|Apparence|Apariencia
Как в системе|System|System|Système|Sistema
Светлое|Light|Hell|Clair|Claro
Тёмное|Dark|Dunkel|Sombre|Oscuro
Светлая|Light|Hell|Clair|Claro
Тёмная|Dark|Dunkel|Sombre|Oscuro
Редактор кода|Code editor|Code-Editor|Éditeur de code|Editor de código
Тема подсветки|Syntax theme|Syntaxfarbschema|Thème de coloration|Tema de sintaxis
Как в приложении|Match app appearance|App-Erscheinungsbild|Comme l’app|Como la app
Источники метаданных|Metadata sources|Metadatenquellen|Sources des métadonnées|Fuentes de metadatos
Ключ Google Books API|Google Books API key|Google-Books-API-Schlüssel|Clé API Google Books|Clave API de Google Books
Для Open Library и открытых страниц ЛитРес ключ не нужен.|Open Library and public Litres pages do not require a key.|Open Library und öffentliche Litres-Seiten benötigen keinen Schlüssel.|Open Library et les pages publiques de Litres ne nécessitent pas de clé.|Open Library y las páginas públicas de Litres no requieren clave.
Настройки|Settings|Einstellungen|Réglages|Ajustes
Библиотека|Library|Bibliothek|Bibliothèque|Biblioteca
Все книги|All books|Alle Bücher|Tous les livres|Todos los libros
Авторы|Authors|Autoren|Auteurs|Autores
Циклы произведений|Book series|Buchreihen|Cycles littéraires|Series literarias
Без цикла|Standalone|Ohne Reihe|Hors cycle|Sin serie
Неизвестный автор|Unknown author|Unbekannter Autor|Auteur inconnu|Autor desconocido
Книга %@|Book %@|Buch %@|Livre %@|Libro %@
Книг: %d|Books: %d|Bücher: %d|Livres : %d|Libros: %d
 · Не прочитано: %d| · Unreadable: %d| · Nicht lesbar: %d| · Illisibles : %d| · No leídos: %d
Читать|Read|Lesen|Lire|Leer
Читать книгу|Read book|Buch lesen|Lire le livre|Leer libro
Открыть для чтения|Open reader|Zum Lesen öffnen|Ouvrir le lecteur|Abrir lector
Редактировать|Edit|Bearbeiten|Modifier|Editar
Редактировать книгу|Edit book|Buch bearbeiten|Modifier le livre|Editar libro
Удалить книгу…|Remove book…|Buch entfernen…|Retirer le livre…|Eliminar libro…
Удалить книгу|Remove book|Buch entfernen|Retirer le livre|Eliminar libro
Убрать из библиотеки|Remove from library|Aus Bibliothek entfernen|Retirer de la bibliothèque|Quitar de la biblioteca
Удалить из библиотеки|Remove from library|Aus Bibliothek entfernen|Retirer de la bibliothèque|Quitar de la biblioteca
Переместить EPUB в Корзину|Move EPUB to Trash|EPUB in den Papierkorb|Placer l’EPUB dans la corbeille|Mover EPUB a la papelera
Переместить в Корзину|Move to Trash|In den Papierkorb|Placer dans la corbeille|Mover a la papelera
Удалить файл EPUB|Delete EPUB file|EPUB-Datei löschen|Supprimer le fichier EPUB|Eliminar archivo EPUB
Восстановить скрытые книги|Restore hidden books|Ausgeblendete Bücher wiederherstellen|Rétablir les livres masqués|Restaurar libros ocultos
Скрытые книги восстановлены|Hidden books restored|Ausgeblendete Bücher wiederhergestellt|Livres masqués rétablis|Libros ocultos restaurados
Сохранить|Save|Sichern|Enregistrer|Guardar
Сохранить EPUB|Save EPUB|EPUB sichern|Enregistrer l’EPUB|Guardar EPUB
Сохранено|Saved|Gesichert|Enregistré|Guardado
Есть изменения|Unsaved changes|Ungesicherte Änderungen|Modifications non enregistrées|Cambios sin guardar
Не сохранять|Don’t save|Nicht sichern|Ne pas enregistrer|No guardar
Сохранить изменения в книге?|Save changes to this book?|Änderungen am Buch sichern?|Enregistrer les modifications du livre ?|¿Guardar los cambios del libro?
Сохранено: %@|Saved: %@|Gesichert: %@|Enregistré : %@|Guardado: %@
Отмена|Cancel|Abbrechen|Annuler|Cancelar
Закрыть|Close|Schließen|Fermer|Cerrar
Готово|Done|Fertig|Terminé|Listo
Понятно|OK|OK|OK|Aceptar
Выбрать|Choose|Auswählen|Choisir|Elegir
Выбрать папку|Choose folder|Ordner auswählen|Choisir un dossier|Elegir carpeta
Папка библиотеки|Library folder|Bibliotheksordner|Dossier de la bibliothèque|Carpeta de la biblioteca
Выберите папку с книгами|Choose a book folder|Bücherordner auswählen|Choisissez un dossier de livres|Elija una carpeta de libros
Выбрать папку библиотеки…|Choose library folder…|Bibliotheksordner auswählen…|Choisir le dossier de la bibliothèque…|Elegir carpeta de biblioteca…
Все EPUB будут храниться прямо в этой папке. Вложенные папки не используются.|All EPUB files are stored directly in this folder. Subfolders are not used.|Alle EPUB-Dateien liegen direkt in diesem Ordner. Unterordner werden nicht verwendet.|Tous les EPUB sont stockés directement dans ce dossier. Les sous-dossiers ne sont pas utilisés.|Todos los EPUB se guardan directamente en esta carpeta. No se usan subcarpetas.
Чтение EPUB…|Reading EPUB files…|EPUB-Dateien werden gelesen…|Lecture des fichiers EPUB…|Leyendo archivos EPUB…
Добавить EPUB|Add EPUB|EPUB hinzufügen|Ajouter un EPUB|Añadir EPUB
Добавить EPUB…|Add EPUB…|EPUB hinzufügen…|Ajouter un EPUB…|Añadir EPUB…
Добавить EPUB в библиотеку (⌘O)|Add EPUB to library (⌘O)|EPUB zur Bibliothek hinzufügen (⌘O)|Ajouter un EPUB à la bibliothèque (⌘O)|Añadir EPUB a la biblioteca (⌘O)
Добавление книг…|Adding books…|Bücher werden hinzugefügt…|Ajout des livres…|Añadiendo libros…
Книги будут скопированы в папку библиотеки и получат имена по метаданным.|Books will be copied to the library folder and named from their metadata.|Bücher werden in den Bibliotheksordner kopiert und anhand ihrer Metadaten benannt.|Les livres seront copiés dans la bibliothèque et nommés selon leurs métadonnées.|Los libros se copiarán a la biblioteca y se nombrarán según sus metadatos.
Обновить|Refresh|Aktualisieren|Actualiser|Actualizar
Обновить библиотеку|Refresh library|Bibliothek aktualisieren|Actualiser la bibliothèque|Actualizar biblioteca
Упорядочить имена файлов…|Normalize filenames…|Dateinamen vereinheitlichen…|Harmoniser les noms de fichiers…|Normalizar nombres de archivo…
Переименовать|Rename|Umbenennen|Renommer|Renombrar
Переименовать…|Rename…|Umbenennen…|Renommer…|Renombrar…
Переименовать книг: %d?|Rename %d books?|%d Bücher umbenennen?|Renommer %d livres ?|¿Renombrar %d libros?
Имена книг уже соответствуют шаблону|Filenames already follow the naming pattern|Dateinamen entsprechen bereits dem Muster|Les noms respectent déjà le modèle|Los nombres ya siguen el patrón
Есть совпадающие имена книг. Уточните метаданные этих книг перед переименованием.|Some books have the same filename. Adjust their metadata before renaming.|Einige Bücher haben denselben Dateinamen. Passen Sie ihre Metadaten vor dem Umbenennen an.|Certains livres portent le même nom de fichier. Corrigez leurs métadonnées avant de renommer.|Algunos libros tienen el mismo nombre de archivo. Ajuste sus metadatos antes de renombrar.
Открыть папку резервных копий|Open backup folder|Sicherungsordner öffnen|Ouvrir le dossier des sauvegardes|Abrir carpeta de copias de seguridad
Место для ваших книг|A place for your books|Ein Platz für Ihre Bücher|Une place pour vos livres|Un lugar para sus libros
Выберите папку с EPUB или добавьте книги.\nВсе книги хранятся в одном каталоге.|Choose an EPUB folder or add books.\nAll books stay in one folder.|Wählen Sie einen EPUB-Ordner oder fügen Sie Bücher hinzu.\nAlle Bücher bleiben in einem Ordner.|Choisissez un dossier EPUB ou ajoutez des livres.\nTous les livres restent dans un seul dossier.|Elija una carpeta EPUB o añada libros.\nTodos los libros permanecen en una sola carpeta.
Название, автор или цикл|Title, author or series|Titel, Autor oder Reihe|Titre, auteur ou cycle|Título, autor o serie
Вид|View|Ansicht|Présentation|Vista
Сведения о книге|Book information|Buchinformationen|Informations du livre|Información del libro
Показать сведения о книге|Show book information|Buchinformationen anzeigen|Afficher les informations du livre|Mostrar información del libro
Скрыть сведения о книге|Hide book information|Buchinformationen ausblenden|Masquer les informations du livre|Ocultar información del libro
Выберите книгу|Select a book|Buch auswählen|Sélectionnez un livre|Seleccione un libro
Здесь появятся обложка и сведения.|The cover and book details appear here.|Hier erscheinen Cover und Buchinformationen.|La couverture et les informations apparaîtront ici.|Aquí aparecerán la portada y la información.
Показать в Finder|Show in Finder|Im Finder zeigen|Afficher dans le Finder|Mostrar en Finder
Обложка: %@|Cover: %@|Cover: %@|Couverture : %@|Portada: %@
Размер|Size|Größe|Taille|Tamaño
Сведения|Details|Informationen|Informations|Información
Содержимое|Contents|Inhalt|Contenu|Contenido
Чтение|Reader|Lesen|Lecture|Lectura
Проверка|Validation|Prüfung|Validation|Validación
Книга|Book|Buch|Livre|Libro
Название|Title|Titel|Titre|Título
Год|Year|Jahr|Année|Año
Язык|Language|Sprache|Langue|Idioma
Издатель|Publisher|Verlag|Éditeur|Editorial
Идентификатор / ISBN|Identifier / ISBN|Kennung / ISBN|Identifiant / ISBN|Identificador / ISBN
Цикл произведений|Book series|Buchreihe|Cycle littéraire|Serie literaria
Цикл|Series|Reihe|Cycle|Serie
Книга в цикле|Series number|Band der Reihe|Tome du cycle|Número en la serie
Номер в цикле|Series number|Bandnummer|Numéro dans le cycle|Número en la serie
Разделяйте имена нескольких авторов точкой с запятой.|Separate multiple authors with semicolons.|Trennen Sie mehrere Autoren mit Semikolons.|Séparez les auteurs par des points-virgules.|Separe varios autores con punto y coma.
Например, «Пространство Откровения». Издательские серии сюда не относятся.|For example, Revelation Space. Publisher collections do not belong here.|Zum Beispiel Revelation Space. Verlagskollektionen gehören nicht hierher.|Par exemple, le cycle des Inhibiteurs. Les collections éditoriales n’entrent pas ici.|Por ejemplo, Espacio revelación. No incluya colecciones editoriales.
Описание|Description|Beschreibung|Description|Descripción
Описание книги|Book description|Buchbeschreibung|Description du livre|Descripción del libro
Темы и жанры|Subjects and genres|Themen und Genres|Thèmes et genres|Temas y géneros
Жанры|Genres|Genres|Genres|Géneros
Выбрать жанры|Select genres|Genres auswählen|Choisir les genres|Elegir géneros
Поиск жанра|Search genres|Genres suchen|Rechercher un genre|Buscar género
Добавить жанр|Add genre|Genre hinzufügen|Ajouter un genre|Añadir género
Жанр не найден|No genre found|Kein Genre gefunden|Aucun genre trouvé|No se encontró el género
Имя файла после сохранения|Filename after saving|Dateiname nach dem Sichern|Nom du fichier après enregistrement|Nombre tras guardar
С циклом: год_автор_цикл_название. Без цикла: автор_название.|Series: year_author_series_title. Standalone: author_title.|Reihe: Jahr_Autor_Reihe_Titel. Einzelwerk: Autor_Titel.|Cycle : année_auteur_cycle_titre. Hors cycle : auteur_titre.|Serie: año_autor_serie_título. Sin serie: autor_título.
Обложка|Cover|Cover|Couverture|Portada
Изменить обложку…|Change cover…|Cover ändern…|Changer la couverture…|Cambiar portada…
Обложка будет встроена\nв сам файл EPUB.|The cover is embedded\nin the EPUB file.|Das Cover wird in die\nEPUB-Datei eingebettet.|La couverture est intégrée\nau fichier EPUB.|La portada se incrusta\nen el archivo EPUB.
Выбрать обложку|Choose cover|Cover auswählen|Choisir une couverture|Elegir portada
Выбрать обложку из файла|Choose cover from file|Cover aus Datei auswählen|Choisir une couverture dans un fichier|Elegir portada desde un archivo
Файлы книги|Book files|Buchdateien|Fichiers du livre|Archivos del libro
Выберите файл|Select a file|Datei auswählen|Sélectionnez un fichier|Seleccione un archivo
Исходный код EPUB|EPUB source code|EPUB-Quellcode|Code source EPUB|Código fuente EPUB
Номера строк|Line numbers|Zeilennummern|Numéros de ligne|Números de línea
Замечания EPUBCheck|EPUBCheck findings|EPUBCheck-Befunde|Résultats EPUBCheck|Avisos de EPUBCheck
Замечания EPUBCheck: %d|EPUBCheck findings: %d|EPUBCheck-Befunde: %d|Résultats EPUBCheck : %d|Avisos de EPUBCheck: %d
Стр. %d, столб. %d|Ln %d, Col %d|Z. %d, Sp. %d|L. %d, Col. %d|Lín. %d, Col. %d
Перейти к строке…|Go to Line…|Gehe zu Zeile…|Aller à la ligne…|Ir a línea…
Перейти к строке и столбцу|Go to line and column|Gehe zu Zeile und Spalte|Aller à la ligne et à la colonne|Ir a línea y columna
Перейти к строке и столбцу (⌘L)|Go to line and column (⌘L)|Gehe zu Zeile und Spalte (⌘L)|Aller à la ligne et à la colonne (⌘L)|Ir a línea y columna (⌘L)
Строка|Line|Zeile|Ligne|Línea
Столбец|Column|Spalte|Colonne|Columna
Строка или столбец вне диапазона.|Line or column is out of range.|Zeile oder Spalte liegt außerhalb des Bereichs.|Ligne ou colonne hors limites.|La línea o columna está fuera del rango.
Скрыть замечание|Hide finding|Befund ausblenden|Masquer le résultat|Ocultar aviso
Исходный код %@|Source code: %@|Quellcode: %@|Code source : %@|Código fuente: %@
Код|Code|Code|Code|Código
Предпросмотр|Preview|Vorschau|Aperçu|Vista previa
Режим редактора|Editor mode|Editormodus|Mode de l’éditeur|Modo del editor
Обновить предпросмотр|Refresh preview|Vorschau aktualisieren|Actualiser l’aperçu|Actualizar vista previa
Нажмите кнопку обновления после изменения кода.|Refresh the preview after editing the code.|Aktualisieren Sie die Vorschau nach der Codebearbeitung.|Actualisez l’aperçu après avoir modifié le code.|Actualice la vista previa tras editar el código.
Предпросмотр без скриптов и сети|Preview without scripts or network|Vorschau ohne Skripte oder Netzwerk|Aperçu sans scripts ni réseau|Vista previa sin scripts ni red
Не удалось открыть предпросмотр.|Could not open preview.|Vorschau konnte nicht geöffnet werden.|Impossible d’ouvrir l’aperçu.|No se pudo abrir la vista previa.
Содержимое EPUB|EPUB contents|EPUB-Inhalt|Contenu EPUB|Contenido EPUB
Выберите XHTML или CSS в списке слева.|Select XHTML or CSS in the list on the left.|Wählen Sie links XHTML oder CSS aus.|Sélectionnez un fichier XHTML ou CSS à gauche.|Seleccione XHTML o CSS en la lista de la izquierda.
Оптимизация|Formatting|Formatierung|Mise en forme|Formato
Оптимизировать|Format|Formatieren|Mettre en forme|Formatear
Форматировать файл|Format file|Datei formatieren|Formater le fichier|Formatear archivo
Форматировать книгу|Format book|Buch formatieren|Formater le livre|Formatear libro
Предпросмотр форматирования текущего файла (⌥⌘F)|Preview current file formatting (⌥⌘F)|Vorschau der Dateiformatierung (⌥⌘F)|Aperçu de la mise en forme du fichier (⌥⌘F)|Vista previa del formato del archivo (⌥⌘F)
Предпросмотр форматирования|Formatting preview|Formatierungsvorschau|Aperçu de la mise en forme|Vista previa del formato
Файлов на проверку: %d|Files to review: %d|Zu prüfende Dateien: %d|Fichiers à vérifier : %d|Archivos por revisar: %d
Безопасных изменений не найдено. Неоднозначные конструкции не изменяются.|No safe changes found. Ambiguous constructs remain unchanged.|Keine sicheren Änderungen gefunden. Mehrdeutige Konstruktionen bleiben unverändert.|Aucune modification sûre trouvée. Les constructions ambiguës restent inchangées.|No se encontraron cambios seguros. Las construcciones ambiguas no se modifican.
До применения файлы не меняются. Запись в EPUB — только по команде «Сохранить».|Files remain unchanged until Apply. The EPUB is written only on Save.|Dateien bleiben bis zum Anwenden unverändert. Die EPUB-Datei wird nur beim Sichern geschrieben.|Les fichiers restent inchangés avant application. L’EPUB n’est écrit qu’à l’enregistrement.|Los archivos no cambian hasta aplicar. El EPUB solo se escribe al guardar.
Файл изменён после предпросмотра. Повторите форматирование.|The file changed after preview. Preview formatting again.|Die Datei wurde nach der Vorschau geändert. Erstellen Sie die Formatierungsvorschau erneut.|Le fichier a changé après l’aperçu. Relancez l’aperçu de mise en forme.|El archivo cambió tras la vista previa. Vuelve a obtener una vista previa del formato.
Слишком большой объём форматирования. Обработайте отдельные файлы.|Too much text to format at once. Format individual files.|Zu viel Text zum gleichzeitigen Formatieren. Formatieren Sie einzelne Dateien.|Trop de texte pour une mise en forme simultanée. Formatez les fichiers séparément.|Demasiado texto para formatear a la vez. Formatea archivos individuales.
Форматирование EPUB с цифровой подписью недоступно.|Formatting digitally signed EPUBs is unavailable.|Digital signierte EPUB-Dateien können nicht formatiert werden.|La mise en forme des EPUB signés numériquement n’est pas disponible.|No se pueden formatear EPUB con firma digital.
Форматирование потребовало бы изменения кодировки ресурса.|Formatting would require changing the resource encoding.|Die Formatierung würde die Änderung der Ressourcencodierung erfordern.|La mise en forme nécessiterait de modifier l’encodage de la ressource.|El formato requeriría cambiar la codificación del recurso.
Оптимизировать файл|Format file|Datei formatieren|Formater le fichier|Formatear archivo
Оптимизировать книгу|Format book|Buch formatieren|Formater le livre|Formatear libro
Оптимизировать текущий файл|Format current file|Aktuelle Datei formatieren|Formater le fichier actuel|Formatear archivo actual
Изменения|Changes|Änderungen|Modifications|Cambios
Посмотреть изменения|Review changes|Änderungen ansehen|Examiner les modifications|Ver cambios
Показать изменения|Show changes|Änderungen anzeigen|Afficher les modifications|Mostrar cambios
До|Before|Vorher|Avant|Antes
После|After|Nachher|Après|Después
Исходный код|Original code|Ursprünglicher Code|Code d’origine|Código original
Результат|Result|Ergebnis|Résultat|Resultado
Изменён|Modified|Geändert|Modifié|Modificado
Изменено файлов: %d|Files changed: %d|Geänderte Dateien: %d|Fichiers modifiés : %d|Archivos modificados: %d
Нет изменений|No changes|Keine Änderungen|Aucune modification|Sin cambios
Отменить оптимизацию|Undo formatting|Formatierung rückgängig|Annuler la mise en forme|Deshacer formato
Переименовать файл|Rename file|Datei umbenennen|Renommer le fichier|Renombrar archivo
Новое имя|New name|Neuer Name|Nouveau nom|Nuevo nombre
Новое имя файла|New filename|Neuer Dateiname|Nouveau nom de fichier|Nuevo nombre de archivo
Ссылки внутри EPUB будут обновлены автоматически.|Internal EPUB references will be updated automatically.|Interne EPUB-Verweise werden automatisch aktualisiert.|Les références internes de l’EPUB seront mises à jour automatiquement.|Las referencias internas del EPUB se actualizarán automáticamente.
Проверка EPUB|EPUB validation|EPUB-Prüfung|Validation EPUB|Validación EPUB
Структура архива, метаданные и внутренние ресурсы.|Archive structure, metadata and internal resources.|Archivstruktur, Metadaten und interne Ressourcen.|Structure de l’archive, métadonnées et ressources internes.|Estructura del archivo, metadatos y recursos internos.
Проверить|Validate|Prüfen|Vérifier|Validar
Проблем не обнаружено|No issues found|Keine Probleme gefunden|Aucun problème détecté|No se encontraron problemas
Проверка выполняется также перед сохранением.|Validation also runs before saving.|Die Prüfung erfolgt auch vor dem Sichern.|La validation est aussi effectuée avant l’enregistrement.|La validación también se ejecuta antes de guardar.
Это встроенная проверка целостности, а не сертификация EPUBCheck.|Built-in integrity check; not EPUBCheck certification.|Integrierte Integritätsprüfung; keine EPUBCheck-Zertifizierung.|Contrôle d’intégrité intégré, sans certification EPUBCheck.|Comprobación de integridad integrada; no es certificación EPUBCheck.
Предыдущая глава|Previous chapter|Vorheriges Kapitel|Chapitre précédent|Capítulo anterior
Следующая глава|Next chapter|Nächstes Kapitel|Chapitre suivant|Capítulo siguiente
Оглавление|Table of contents|Inhaltsverzeichnis|Table des matières|Índice
Глава|Chapter|Kapitel|Chapitre|Capítulo
Глава %d из %d|Chapter %d of %d|Kapitel %d von %d|Chapitre %d sur %d|Capítulo %d de %d
Размер шрифта|Font size|Schriftgröße|Taille du texte|Tamaño de letra
Уменьшить шрифт|Decrease font size|Schrift verkleinern|Réduire le texte|Reducir letra
Увеличить шрифт|Increase font size|Schrift vergrößern|Agrandir le texte|Aumentar letra
В книге нет глав для чтения.|This book has no readable chapters.|Dieses Buch enthält keine lesbaren Kapitel.|Ce livre ne contient aucun chapitre lisible.|Este libro no tiene capítulos legibles.
Найти сведения|Find metadata|Metadaten suchen|Rechercher des informations|Buscar metadatos
Найти сведения о книге|Find book metadata|Buchmetadaten suchen|Rechercher les informations du livre|Buscar información del libro
Найти метаданные и обложку|Find metadata and cover|Metadaten und Cover suchen|Rechercher métadonnées et couverture|Buscar metadatos y portada
Проверьте издание и выберите, какие сведения перенести.|Check the edition before applying its metadata.|Prüfen Sie die Ausgabe vor dem Übernehmen der Metadaten.|Vérifiez l’édition avant d’appliquer ses métadonnées.|Compruebe la edición antes de aplicar sus metadatos.
Источник|Source|Quelle|Source|Fuente
Литрес|Litres|Litres|Litres|Litres
Название, автор, ISBN или ссылка на книгу|Title, author, ISBN or book URL|Titel, Autor, ISBN oder Buch-URL|Titre, auteur, ISBN ou lien du livre|Título, autor, ISBN o enlace del libro
Найти|Search|Suchen|Rechercher|Buscar
Ничего не найдено|No results|Keine Ergebnisse|Aucun résultat|Sin resultados
Уточните издание|Find the right edition|Ausgabe suchen|Recherchez l’édition|Busque la edición
Попробуйте другого поставщика, ISBN или прямую ссылку на страницу книги.|Try another source, an ISBN or a direct book-page URL.|Versuchen Sie eine andere Quelle, eine ISBN oder einen direkten Buchlink.|Essayez une autre source, un ISBN ou un lien direct vers le livre.|Pruebe otra fuente, un ISBN o un enlace directo al libro.
Поиск отправляет поставщику только введённый запрос.|Only the search query is sent to the provider.|Nur die Suchanfrage wird an den Anbieter gesendet.|Seule la requête saisie est envoyée au fournisseur.|Solo se envía la consulta al proveedor.
Открыть в %@|Open in %@|In %@ öffnen|Ouvrir dans %@|Abrir en %@
Выберите результат|Select a result|Ergebnis auswählen|Sélectionnez un résultat|Seleccione un resultado
Перед применением можно проверить сведения и обложку.|Review metadata and cover before applying.|Prüfen Sie Metadaten und Cover vor dem Übernehmen.|Vérifiez les informations et la couverture avant de les appliquer.|Revise los metadatos y la portada antes de aplicarlos.
Загрузить обложку|Download cover|Cover laden|Télécharger la couverture|Descargar portada
Загрузка…|Loading…|Laden…|Chargement…|Cargando…
Применить сведения|Apply metadata|Metadaten übernehmen|Appliquer les informations|Aplicar metadatos
Пустые поля источника не заменяют ваши данные. Проверьте цикл: он должен объединять произведения, а не издания.|Empty source fields keep your existing data. Check that the series groups works, not editions.|Leere Quellenfelder behalten Ihre Daten. Prüfen Sie, ob die Reihe Werke und nicht Ausgaben gruppiert.|Les champs vides conservent vos données. Le cycle doit regrouper des œuvres, pas des éditions.|Los campos vacíos conservan sus datos. La serie debe agrupar obras, no ediciones.
Не удалось загрузить обложку: %@. Можно отключить загрузку обложки и применить только сведения.|Could not download cover: %@. Disable cover download to apply metadata only.|Cover konnte nicht geladen werden: %@. Deaktivieren Sie den Cover-Download, um nur Metadaten zu übernehmen.|Impossible de télécharger la couverture : %@. Désactivez son téléchargement pour appliquer uniquement les informations.|No se pudo descargar la portada: %@. Desactive su descarga para aplicar solo los metadatos.
Не удалось выполнить действие|Could not complete the action|Aktion konnte nicht abgeschlossen werden|Impossible de terminer l’action|No se pudo completar la acción
Не удалось изменить книгу|Could not edit book|Buch konnte nicht bearbeitet werden|Impossible de modifier le livre|No se pudo editar el libro
Не удалось прочитать некоторые файлы:\n\n|Some files could not be read:\n\n|Einige Dateien konnten nicht gelesen werden:\n\n|Certains fichiers n’ont pas pu être lus :\n\n|No se pudieron leer algunos archivos:\n\n
Не удалось прочитать некоторые файлы:|Some files could not be read:|Einige Dateien konnten nicht gelesen werden:|Certains fichiers n’ont pas pu être lus :|No se pudieron leer algunos archivos:
Поддерживаются только файлы EPUB.|Only EPUB files are supported.|Nur EPUB-Dateien werden unterstützt.|Seuls les fichiers EPUB sont pris en charge.|Solo se admiten archivos EPUB.
Книга с таким именем уже существует: %@|A book with this filename already exists: %@|Ein Buch mit diesem Dateinamen existiert bereits: %@|Un livre porte déjà ce nom de fichier : %@|Ya existe un libro con este nombre: %@
Укажите название книги.|Enter a book title.|Geben Sie einen Buchtitel ein.|Saisissez le titre du livre.|Introduzca el título del libro.
Год должен содержать четыре цифры или оставаться пустым.|The year must contain four digits or be empty.|Das Jahr muss vier Ziffern enthalten oder leer sein.|L’année doit comporter quatre chiffres ou rester vide.|El año debe tener cuatro cifras o estar vacío.
Файл изменён другой программой после открытия. Закройте редактор и откройте книгу заново, чтобы не потерять внешние изменения.|Another app changed this file after it was opened. Close the editor and reopen the book to preserve those changes.|Eine andere App hat die Datei nach dem Öffnen geändert. Schließen Sie den Editor und öffnen Sie das Buch erneut, um diese Änderungen zu erhalten.|Une autre app a modifié le fichier depuis son ouverture. Fermez l’éditeur puis rouvrez le livre pour préserver ces modifications.|Otra app modificó el archivo después de abrirlo. Cierre el editor y vuelva a abrir el libro para conservar esos cambios.
Имя уже занято: %@. Измените метаданные; другая книга не будет перезаписана.|Filename already exists: %@. Adjust the metadata; the other book will not be overwritten.|Dateiname bereits vorhanden: %@. Passen Sie die Metadaten an; das andere Buch wird nicht überschrieben.|Ce nom existe déjà : %@. Modifiez les métadonnées ; l’autre livre ne sera pas écrasé.|El nombre ya existe: %@. Ajuste los metadatos; no se sobrescribirá el otro libro.
Файл не является изображением.|The file is not an image.|Die Datei ist kein Bild.|Le fichier n’est pas une image.|El archivo no es una imagen.
Нужна ссылка HTTPS на общедоступную страницу книги. Локальные адреса не поддерживаются.|Enter an HTTPS link to a public book page. Local addresses are not supported.|Geben Sie einen HTTPS-Link zu einer öffentlichen Buchseite ein. Lokale Adressen werden nicht unterstützt.|Saisissez un lien HTTPS vers une page publique du livre. Les adresses locales ne sont pas prises en charge.|Introduzca un enlace HTTPS a una página pública del libro. No se admiten direcciones locales.
Введите название, автора или ISBN книги.|Enter a title, author or ISBN.|Geben Sie Titel, Autor oder ISBN ein.|Saisissez un titre, un auteur ou un ISBN.|Introduzca título, autor o ISBN.
Сайт прислал слишком большой файл.|The website returned a file that is too large.|Die Website hat eine zu große Datei gesendet.|Le site a envoyé un fichier trop volumineux.|El sitio devolvió un archivo demasiado grande.
Не удалось прочитать ответ сайта.|Could not read the website response.|Die Antwort der Website konnte nicht gelesen werden.|Impossible de lire la réponse du site.|No se pudo leer la respuesta del sitio.
На странице не найдены метаданные книги. Попробуйте прямую ссылку на книгу или другой источник.|No book metadata found on this page. Try a direct book link or another source.|Auf dieser Seite wurden keine Buchmetadaten gefunden. Versuchen Sie einen direkten Buchlink oder eine andere Quelle.|Aucune métadonnée trouvée. Essayez un lien direct vers le livre ou une autre source.|No se encontraron metadatos del libro. Pruebe un enlace directo u otra fuente.
Для Google Books требуется собственный API-ключ. Укажите его в настройках. Без ключа доступен Open Library.|Google Books requires your own API key in Settings. Open Library is available without a key.|Google Books benötigt einen eigenen API-Schlüssel in den Einstellungen. Open Library funktioniert ohne Schlüssel.|Google Books nécessite votre clé API dans les réglages. Open Library fonctionne sans clé.|Google Books requiere su clave API en Ajustes. Open Library funciona sin clave.
Фантастика|Science fiction|Science-Fiction|Science-fiction|Ciencia ficción
Научная фантастика|Science fiction|Science-Fiction|Science-fiction|Ciencia ficción
Фэнтези|Fantasy|Fantasy|Fantasy|Fantasía
Детектив|Mystery|Krimi|Policier|Misterio
Триллер|Thriller|Thriller|Thriller|Suspense
Приключения|Adventure|Abenteuer|Aventure|Aventuras
Романтика|Romance|Liebesroman|Romance|Romance
Любовный роман|Romance|Liebesroman|Roman d’amour|Novela romántica
Исторический роман|Historical fiction|Historischer Roman|Roman historique|Novela histórica
Современная проза|Contemporary fiction|Zeitgenössische Literatur|Littérature contemporaine|Narrativa contemporánea
Классика|Classics|Klassiker|Classiques|Clásicos
Ужасы|Horror|Horror|Horreur|Terror
Мистика|Supernatural|Mystik|Fantastique|Sobrenatural
Юмор|Humor|Humor|Humour|Humor
Поэзия|Poetry|Lyrik|Poésie|Poesía
Драматургия|Drama|Dramatik|Théâtre|Teatro
Детская литература|Children’s books|Kinderliteratur|Littérature jeunesse|Literatura infantil
Подростковая литература|Young adult|Jugendliteratur|Romans adolescents|Literatura juvenil
Биографии и мемуары|Biography and memoir|Biografien und Memoiren|Biographies et mémoires|Biografías y memorias
История|History|Geschichte|Histoire|Historia
Философия|Philosophy|Philosophie|Philosophie|Filosofía
Психология|Psychology|Psychologie|Psychologie|Psicología
Наука|Science|Wissenschaft|Sciences|Ciencia
Научно-популярная литература|Popular science|Populärwissenschaft|Vulgarisation scientifique|Divulgación científica
Бизнес|Business|Wirtschaft|Entreprise|Negocios
Экономика|Economics|Ökonomie|Économie|Economía
Политика|Politics|Politik|Politique|Política
Религия|Religion|Religion|Religion|Religión
Искусство|Art|Kunst|Art|Arte
Музыка|Music|Musik|Musique|Música
Путешествия|Travel|Reisen|Voyages|Viajes
Здоровье|Health|Gesundheit|Santé|Salud
Кулинария|Cooking|Kochen|Cuisine|Cocina
Спорт|Sports|Sport|Sport|Deporte
Программирование|Programming|Programmierung|Programmation|Programación
Компьютеры и технологии|Computers and technology|Computer und Technik|Informatique et technologie|Informática y tecnología
Образование|Education|Bildung|Éducation|Educación
Справочники|Reference|Nachschlagewerke|Ouvrages de référence|Referencia
Документальная литература|Nonfiction|Sachliteratur|Documents|No ficción
Комиксы|Comics|Comics|Bandes dessinées|Cómics
Эссе|Essays|Essays|Essais|Ensayos
Обложки|Covers|Cover|Couvertures|Portadas
Дерево книг|Book tree|Buchbaum|Arborescence des livres|Árbol de libros
В книге нет глав|No chapters in this book|Dieses Buch enthält keine Kapitel|Ce livre ne contient aucun chapitre|Este libro no tiene capítulos
Выберите файл в списке слева.|Select a file from the list on the left.|Wählen Sie eine Datei in der Liste links aus.|Sélectionnez un fichier dans la liste de gauche.|Seleccione un archivo en la lista de la izquierda.
Выбрано: %d|Selected: %d|Ausgewählt: %d|Sélectionnés : %d|Seleccionados: %d
Выбрать жанры…|Select genres…|Genres auswählen…|Choisir les genres…|Elegir géneros…
Главы|Chapters|Kapitel|Chapitres|Capítulos
Добавить «%@»|Add “%@”|„%@“ hinzufügen|Ajouter « %@ »|Añadir «%@»
Добавленные строки|Added lines|Hinzugefügte Zeilen|Lignes ajoutées|Líneas añadidas
Замечаний: %d|Issues: %d|Hinweise: %d|Remarques : %d|Observaciones: %d
Изменений нет|No changes|Keine Änderungen|Aucune modification|Sin cambios
Изменения после оптимизации|Formatting changes|Formatierungsänderungen|Modifications de mise en forme|Cambios de formato
Изменения сохраняются в EPUB по команде «Сохранить».|Changes are written to the EPUB when you choose Save.|Änderungen werden mit „Sichern“ in die EPUB-Datei geschrieben.|Les modifications sont écrites dans l’EPUB avec « Enregistrer ».|Los cambios se escriben en el EPUB al pulsar Guardar.
Изменения…|Changes…|Änderungen…|Modifications…|Cambios…
Книга убрана из библиотеки. Файл сохранён на диске.|Book removed from the library. The file remains on disk.|Buch aus der Bibliothek entfernt. Die Datei bleibt auf dem Datenträger.|Livre retiré de la bibliothèque. Le fichier reste sur le disque.|Libro quitado de la biblioteca. El archivo permanece en el disco.
Обложка будет встроена в сам файл EPUB.|The cover will be embedded in the EPUB file.|Das Cover wird in die EPUB-Datei eingebettet.|La couverture sera intégrée au fichier EPUB.|La portada se incrustará en el archivo EPUB.
Оптимизация отменена.|Formatting undone.|Formatierung rückgängig gemacht.|Mise en forme annulée.|Formato deshecho.
Переименовать файл книги|Rename book resource|Buchressource umbenennen|Renommer une ressource du livre|Renombrar recurso del libro
Показать список глав|Show chapter list|Kapitelliste anzeigen|Afficher la liste des chapitres|Mostrar lista de capítulos
После оптимизации файл был отредактирован. Отмена оптимизации могла бы удалить эти правки.|The file was edited after formatting. Undoing formatting would remove those edits.|Die Datei wurde nach der Formatierung bearbeitet. Das Rückgängigmachen würde diese Änderungen entfernen.|Le fichier a été modifié après la mise en forme. L’annuler supprimerait ces modifications.|El archivo se editó tras formatearlo. Deshacer el formato eliminaría esas ediciones.
Проверьте порядок чтения EPUB.|Check the EPUB reading order.|Prüfen Sie die EPUB-Lesereihenfolge.|Vérifiez l’ordre de lecture de l’EPUB.|Compruebe el orden de lectura del EPUB.
Раздел книги|Book section|Buchbereich|Section du livre|Sección del libro
Сначала сохраните или отмените изменения этой книги в открытой вкладке.|First save or discard this book’s edits in the open tab.|Sichern oder verwerfen Sie zuerst die Änderungen dieses Buchs im geöffneten Tab.|Enregistrez ou annulez d’abord les modifications du livre dans l’onglet ouvert.|Guarde o descarte primero los cambios del libro en la pestaña abierta.
Сохранить изменения внутри EPUB (⌘S)|Save changes inside EPUB (⌘S)|Änderungen in EPUB sichern (⌘S)|Enregistrer dans l’EPUB (⌘S)|Guardar cambios dentro del EPUB (⌘S)
Ссылки внутри EPUB будут обновлены. Сохраните расширение файла.|References inside the EPUB will be updated. Keep the file extension.|Verweise in der EPUB-Datei werden aktualisiert. Behalten Sie die Dateierweiterung bei.|Les références de l’EPUB seront mises à jour. Conservez l’extension du fichier.|Las referencias del EPUB se actualizarán. Conserve la extensión del archivo.
Строк: %d|Lines: %d|Zeilen: %d|Lignes : %d|Líneas: %d
Убрать из библиотеки — файл останется на диске. Переместить в Корзину — удалить EPUB из папки книг.|Remove from library keeps the file on disk. Move to Trash removes the EPUB from the book folder.|Aus der Bibliothek entfernen behält die Datei. In den Papierkorb entfernt die EPUB-Datei aus dem Bücherordner.|Retirer de la bibliothèque conserve le fichier. Placer dans la corbeille retire l’EPUB du dossier de livres.|Quitar de la biblioteca conserva el archivo. Mover a la papelera retira el EPUB de la carpeta de libros.
Удалить жанр %@|Remove genre %@|Genre %@ entfernen|Retirer le genre %@|Quitar género %@
Удалить книгу?|Remove this book?|Dieses Buch entfernen?|Retirer ce livre ?|¿Eliminar este libro?
Удалённые строки|Removed lines|Entfernte Zeilen|Lignes supprimées|Líneas eliminadas
Укажите имя файла без пути и разделителей папок.|Enter a filename without a path or folder separators.|Geben Sie einen Dateinamen ohne Pfad oder Ordnertrennzeichen ein.|Saisissez un nom de fichier sans chemin ni séparateurs de dossiers.|Introduzca un nombre sin ruta ni separadores de carpetas.
Файл изменён|File modified|Datei geändert|Fichier modifié|Archivo modificado
Файлы уже отформатированы.|Files are already formatted.|Die Dateien sind bereits formatiert.|Les fichiers sont déjà mis en forme.|Los archivos ya tienen formato.
Форматирование уже соответствует выбранным правилам.|Formatting already follows the selected rules.|Die Formatierung entspricht bereits den gewählten Regeln.|La mise en forme respecte déjà les règles choisies.|El formato ya sigue las reglas seleccionadas.
Этот ресурс сохраняется в EPUB без изменений.|This resource is preserved unchanged in the EPUB.|Diese Ressource bleibt unverändert in der EPUB-Datei.|Cette ressource est conservée sans modification dans l’EPUB.|Este recurso se conserva sin cambios en el EPUB.
Космическая фантастика|Space fiction|Weltraum-Science-Fiction|Fiction spatiale|Ficción espacial
Киберпанк|Cyberpunk|Cyberpunk|Cyberpunk|Ciberpunk
Антиутопия|Dystopia|Dystopie|Dystopie|Distopía
Постапокалипсис|Post-apocalyptic|Postapokalypse|Post-apocalyptique|Posapocalíptico
Альтернативная история|Alternate history|Alternativgeschichte|Uchronie|Historia alternativa
Эпическое фэнтези|Epic fantasy|Epische Fantasy|Fantasy épique|Fantasía épica
Городское фэнтези|Urban fantasy|Urban Fantasy|Fantasy urbaine|Fantasía urbana
Исторический детектив|Historical mystery|Historischer Krimi|Policier historique|Misterio histórico
Историческая проза|Historical fiction|Historische Literatur|Fiction historique|Narrativa histórica
Классическая литература|Classic literature|Klassische Literatur|Littérature classique|Literatura clásica
Русская классика|Russian classics|Russische Klassiker|Classiques russes|Clásicos rusos
Зарубежная классика|International classics|Internationale Klassiker|Classiques étrangers|Clásicos internacionales
Роман|Novel|Roman|Roman|Novela
Рассказы|Short stories|Erzählungen|Nouvelles|Relatos
Публицистика|Current affairs|Publizistik|Essais et actualité|Ensayo y actualidad
Социология|Sociology|Soziologie|Sociologie|Sociología
Естественные науки|Natural sciences|Naturwissenschaften|Sciences naturelles|Ciencias naturales
Математика|Mathematics|Mathematik|Mathématiques|Matemáticas
Физика|Physics|Physik|Physique|Física
Техника|Technology|Technik|Technique|Tecnología
Не указано название книги.|The book title is missing.|Der Buchtitel fehlt.|Le titre du livre est absent.|Falta el título del libro.
Не указан автор.|The author is missing.|Der Autor fehlt.|L’auteur est absent.|Falta el autor.
Не указан язык книги.|The book language is missing.|Die Buchsprache fehlt.|La langue du livre est absente.|Falta el idioma del libro.
Обложка отсутствует.|The cover is missing.|Das Cover fehlt.|La couverture est absente.|Falta la portada.
Список чтения EPUB пуст.|The EPUB reading order is empty.|Die EPUB-Lesereihenfolge ist leer.|L’ordre de lecture de l’EPUB est vide.|El orden de lectura del EPUB está vacío.
Номер в цикле должен быть числом, например 1 или 1.5.|The series number must be numeric, such as 1 or 1.5.|Die Bandnummer muss eine Zahl sein, etwa 1 oder 1.5.|Le numéro dans le cycle doit être numérique, par exemple 1 ou 1.5.|El número de la serie debe ser numérico, como 1 o 1.5.
Укажите год четырьмя цифрами или оставьте поле пустым.|Enter a four-digit year or leave it empty.|Geben Sie ein vierstelliges Jahr ein oder lassen Sie es leer.|Saisissez une année à quatre chiffres ou laissez le champ vide.|Introduzca un año de cuatro cifras o déjelo vacío.
EPUB слишком велик: предел — 250 МБ.|EPUB is too large: the limit is 250 MB.|EPUB ist zu groß: maximal 250 MB.|L’EPUB est trop volumineux : limite de 250 Mo.|El EPUB es demasiado grande: límite de 250 MB.
Файл не является EPUB: отсутствует корректный mimetype.|This is not an EPUB: a valid mimetype is missing.|Keine EPUB-Datei: gültiger mimetype fehlt.|Ce fichier n’est pas un EPUB : mimetype valide absent.|No es un EPUB: falta un mimetype válido.
В EPUB отсутствует META-INF/container.xml.|META-INF/container.xml is missing from the EPUB.|META-INF/container.xml fehlt in der EPUB-Datei.|META-INF/container.xml est absent de l’EPUB.|Falta META-INF/container.xml en el EPUB.
Не удалось найти основной OPF-документ EPUB.|Could not locate the main EPUB package document.|Das EPUB-Paketdokument konnte nicht gefunden werden.|Impossible de trouver le document OPF principal.|No se encontró el documento OPF principal.
В EPUB повреждена структура OPF.|The EPUB package structure is damaged.|Die EPUB-Paketstruktur ist beschädigt.|La structure OPF de l’EPUB est endommagée.|La estructura OPF del EPUB está dañada.
EPUB защищён DRM. Редактирование зашифрованных книг не поддерживается.|This EPUB is DRM-protected. Encrypted books cannot be edited.|Diese EPUB-Datei ist DRM-geschützt. Verschlüsselte Bücher können nicht bearbeitet werden.|Cet EPUB est protégé par DRM. Les livres chiffrés ne peuvent pas être modifiés.|Este EPUB tiene DRM. No se pueden editar libros cifrados.
Ресурс не найден в манифесте EPUB.|Resource not found in the EPUB manifest.|Ressource im EPUB-Manifest nicht gefunden.|Ressource absente du manifeste EPUB.|No se encontró el recurso en el manifiesto EPUB.
Этот ресурс недоступен для редактирования.|This resource cannot be edited.|Diese Ressource kann nicht bearbeitet werden.|Cette ressource ne peut pas être modifiée.|Este recurso no se puede editar.
Переименовываемый ресурс отсутствует в EPUB.|The resource to rename is missing.|Die umzubenennende Ressource fehlt.|La ressource à renommer est absente.|Falta el recurso que se desea renombrar.
Файл с таким именем уже существует в EPUB.|A file with this name already exists in the EPUB.|Eine Datei mit diesem Namen existiert bereits in der EPUB-Datei.|Un fichier porte déjà ce nom dans l’EPUB.|Ya existe un archivo con este nombre en el EPUB.
Ресурс исчез во время переименования.|The resource disappeared during renaming.|Die Ressource ist beim Umbenennen verschwunden.|La ressource a disparu pendant le renommage.|El recurso desapareció al renombrar.
Отсутствует пакет EPUB.|The EPUB package is missing.|Das EPUB-Paket fehlt.|Le paquet EPUB est absent.|Falta el paquete EPUB.
Отсутствуют метаданные EPUB.|EPUB metadata is missing.|EPUB-Metadaten fehlen.|Les métadonnées EPUB sont absentes.|Faltan los metadatos EPUB.
Выберите изображение обложки до 25 МБ и 16000 × 16000 пикселей.|Choose a cover image up to 25 MB and 16000 × 16000 pixels.|Wählen Sie ein Coverbild bis 25 MB und 16000 × 16000 Pixel.|Choisissez une couverture de 25 Mo et 16000 × 16000 pixels maximum.|Elija una portada de hasta 25 MB y 16000 × 16000 píxeles.
Отсутствует манифест EPUB.|The EPUB manifest is missing.|Das EPUB-Manifest fehlt.|Le manifeste EPUB est absent.|Falta el manifiesto EPUB.
Не удалось прочитать изображение обложки.|Could not read the cover image.|Das Coverbild konnte nicht gelesen werden.|Impossible de lire l’image de couverture.|No se pudo leer la imagen de portada.
Сохранение доступно только в формате EPUB.|Only saving as EPUB is supported.|Sichern ist nur als EPUB möglich.|Seul l’enregistrement au format EPUB est possible.|Solo se puede guardar en formato EPUB.
Нельзя сохранять EPUB поверх символической ссылки.|Cannot overwrite a symbolic link with an EPUB.|Eine symbolische Verknüpfung kann nicht mit EPUB überschrieben werden.|Impossible d’écraser un lien symbolique avec un EPUB.|No se puede sobrescribir un enlace simbólico con un EPUB.
Каталог предпросмотра уже существует.|The preview folder already exists.|Der Vorschauordner existiert bereits.|Le dossier d’aperçu existe déjà.|La carpeta de vista previa ya existe.
Небезопасный путь в EPUB.|Unsafe path in EPUB.|Unsicherer Pfad in EPUB.|Chemin non sûr dans l’EPUB.|Ruta no segura en el EPUB.
XML с пользовательскими сущностями не поддерживается.|XML with custom entities is not supported.|XML mit benutzerdefinierten Entitäten wird nicht unterstützt.|Le XML avec des entités personnalisées n’est pas pris en charge.|No se admite XML con entidades personalizadas.
Отсутствует manifest или spine.|Manifest or spine is missing.|Manifest oder Spine fehlt.|Manifest ou spine absent.|Falta manifest o spine.
Манифест EPUB содержит повторяющийся ID, небезопасную ссылку или отсутствующий файл.|The EPUB manifest has a duplicate ID, unsafe reference or missing file.|Das EPUB-Manifest enthält eine doppelte ID, einen unsicheren Verweis oder eine fehlende Datei.|Le manifeste EPUB contient un ID dupliqué, une référence non sûre ou un fichier absent.|El manifiesto EPUB tiene un ID duplicado, una referencia no segura o un archivo ausente.
Список чтения ссылается на отсутствующий ресурс.|The reading order refers to a missing resource.|Die Lesereihenfolge verweist auf eine fehlende Ressource.|L’ordre de lecture pointe vers une ressource absente.|El orden de lectura apunta a un recurso ausente.
В EPUB есть JavaScript. Он может создавать ссылки на файлы во время чтения, поэтому безопасное переименование ресурсов этой книги недоступно.|This EPUB contains JavaScript that may create file references while reading. Safe resource renaming is unavailable for this book.|Dieses EPUB enthält JavaScript, das beim Lesen Dateiverweise erzeugen kann. Sicheres Umbenennen ist deshalb nicht möglich.|Cet EPUB contient du JavaScript pouvant créer des références aux fichiers. Le renommage sûr n’est pas disponible pour ce livre.|Este EPUB contiene JavaScript que puede crear referencias durante la lectura. No es posible renombrar recursos de forma segura.
Книга содержит исполняемые сценарии. Безопасное переименование файлов с динамическими ссылками недоступно.|This book contains executable scripts. Files with dynamic references cannot be safely renamed.|Dieses Buch enthält ausführbare Skripte. Dateien mit dynamischen Verweisen können nicht sicher umbenannt werden.|Ce livre contient des scripts exécutables. Les fichiers avec des références dynamiques ne peuvent pas être renommés sûrement.|Este libro contiene scripts ejecutables. No se pueden renombrar de forma segura archivos con referencias dinámicas.
Новая вкладка библиотеки|New library tab|Neuer Bibliothekstab|Nouvel onglet de bibliothèque|Nueva pestaña de biblioteca
Вернуть исключённые книги|Restore excluded books|Ausgeschlossene Bücher wiederherstellen|Rétablir les livres exclus|Restaurar libros excluidos
Не поддерживается кодировка ресурса %@. Используйте UTF-8 или UTF-16.|Unsupported encoding in %@. Use UTF-8 or UTF-16.|Nicht unterstützte Codierung in %@. Verwenden Sie UTF-8 oder UTF-16.|Encodage non pris en charge dans %@. Utilisez UTF-8 ou UTF-16.|Codificación no admitida en %@. Use UTF-8 o UTF-16.
Не удалось прочитать CSS для обновления ссылок: %@|Could not read CSS to update references: %@|CSS zum Aktualisieren der Verweise konnte nicht gelesen werden: %@|Impossible de lire le CSS pour mettre à jour les références : %@|No se pudo leer CSS para actualizar referencias: %@
Не удалось безопасно обновить ссылки в %@: %@|Could not safely update references in %@: %@|Verweise in %@ konnten nicht sicher aktualisiert werden: %@|Impossible de mettre à jour sûrement les références dans %@ : %@|No se pudieron actualizar referencias de forma segura en %@: %@
Отсутствует ресурс: %@|Missing resource: %@|Fehlende Ressource: %@|Ressource absente : %@|Recurso ausente: %@
Ошибка XML: %@|XML error: %@|XML-Fehler: %@|Erreur XML : %@|Error XML: %@
Некорректный XML: %@|Invalid XML: %@|Ungültiges XML: %@|XML incorrect : %@|XML no válido: %@
Сайт вернул ошибку HTTP %@. Попробуйте другой источник или повторите позже.|The website returned HTTP %@. Try another source or try again later.|Die Website meldet HTTP %@. Versuchen Sie eine andere Quelle oder später erneut.|Le site a renvoyé HTTP %@. Essayez une autre source ou réessayez plus tard.|El sitio devolvió HTTP %@. Pruebe otra fuente o inténtelo más tarde.
%@ не предоставил результаты. Откройте сайт в браузере и вставьте прямую ссылку на страницу книги.|%@ returned no results. Open the website in a browser and paste a direct book-page link.|%@ lieferte keine Ergebnisse. Öffnen Sie die Website im Browser und fügen Sie einen direkten Buchlink ein.|%@ n’a renvoyé aucun résultat. Ouvrez le site dans un navigateur et collez le lien direct du livre.|%@ no devolvió resultados. Abra el sitio en el navegador y pegue el enlace directo al libro.
Укажите новое имя в той же папке, сохранив расширение. Символы /, \, :, #, ?, % и управляющие символы не допускаются.|Enter a new name in the same folder and keep the extension. Characters /, \, :, #, ?, %, and control characters are not allowed.|Geben Sie einen neuen Namen im selben Ordner mit gleicher Erweiterung ein. Die Zeichen /, \, :, #, ?, % und Steuerzeichen sind unzulässig.|Saisissez un nouveau nom dans le même dossier en conservant l’extension. Les caractères /, \, :, #, ?, %, et de contrôle sont interdits.|Introduzca un nombre en la misma carpeta conservando la extensión. No se permiten /, \, :, #, ?, %, ni caracteres de control.
EPUB содержит цифровую подпись. Переименование сделает её недействительной и поэтому недоступно.|This EPUB has a digital signature. Renaming would invalidate it and is therefore unavailable.|Dieses EPUB enthält eine digitale Signatur. Umbenennen würde sie ungültig machen und ist daher nicht möglich.|Cet EPUB contient une signature numérique. Le renommage l’invaliderait et n’est donc pas disponible.|Este EPUB contiene una firma digital. Renombrar la invalidaría y por eso no está disponible.
Глава этой пометки отсутствует в книге.|The chapter for this annotation is missing.|Das Kapitel dieser Anmerkung fehlt.|Le chapitre de cette annotation est absent.|Falta el capítulo de esta anotación.
Закройте выбранные книги и завершите другие операции перед пакетным изменением.|Close the selected books and finish other operations before editing in bulk.|Schließen Sie die ausgewählten Bücher und beenden Sie andere Vorgänge vor der Stapelbearbeitung.|Fermez les livres sélectionnés et terminez les autres opérations avant la modification groupée.|Cierre los libros seleccionados y termine las otras operaciones antes de la edición por lotes.
Идёт пакетное изменение книги.|This book is being edited in bulk.|Dieses Buch wird gerade im Stapel bearbeitet.|Ce livre est en cours de modification groupée.|Este libro se está editando por lotes.
Изменено книг: %d|Books changed: %d|Geänderte Bücher: %d|Livres modifiés : %d|Libros modificados: %d
Не удалось проверить резервную копию книги.|Could not verify the book backup.|Die Sicherung des Buches konnte nicht überprüft werden.|Impossible de vérifier la sauvegarde du livre.|No se pudo verificar la copia de seguridad del libro.
Не удалось сохранить пометки. Проверьте объём текста и доступ к данным Folio.|Could not save annotations. Check text length and access to Folio data.|Anmerkungen konnten nicht gespeichert werden. Prüfen Sie Textlänge und Zugriff auf Folio-Daten.|Impossible d’enregistrer les annotations. Vérifiez la longueur du texte et l’accès aux données Folio.|No se pudieron guardar las anotaciones. Compruebe la longitud del texto y el acceso a los datos de Folio.
Не удалось сохранить пометки. Исходные записи сохранены для восстановления.|Could not save annotations. Original records have been retained for recovery.|Anmerkungen konnten nicht gespeichert werden. Die ursprünglichen Einträge wurden zur Wiederherstellung beibehalten.|Impossible d’enregistrer les annotations. Les entrées originales sont conservées pour récupération.|No se pudieron guardar las anotaciones. Se conservaron los registros originales para su recuperación.
Последняя книга сохранена под прежним именем. Пакетная операция остановлена.|The last book was saved under its original name. The batch stopped.|Das letzte Buch wurde unter dem ursprünglichen Namen gespeichert. Die Stapelverarbeitung wurde gestoppt.|Le dernier livre a été enregistré sous son nom d’origine. Le traitement groupé a été arrêté.|El último libro se guardó con su nombre original. Se detuvo la operación por lotes.
Сначала сохраните изменения книги.|Save the book changes first.|Speichern Sie zuerst die Änderungen am Buch.|Enregistrez d’abord les modifications du livre.|Guarde primero los cambios del libro.
Не выбранные поля книги изменились бы при сохранении: %@|Saving would change unselected book fields: %@|Beim Speichern würden nicht ausgewählte Buchfelder geändert: %@|L’enregistrement modifierait des champs non sélectionnés du livre : %@|Guardar modificaría campos no seleccionados del libro: %@
Недоступный файл EPUB: %@|Unavailable EPUB file: %@|Nicht verfügbare EPUB-Datei: %@|Fichier EPUB indisponible : %@|Archivo EPUB no disponible: %@
Файл изменился после обновления библиотеки: %@|File changed after the library refresh: %@|Datei wurde nach dem Aktualisieren der Bibliothek geändert: %@|Le fichier a changé depuis l’actualisation de la bibliothèque : %@|El archivo cambió después de actualizar la biblioteca: %@
Выделение|Highlight|Markierung|Surlignage|Resaltado
Выделить текст|Highlight text|Text markieren|Surligner le texte|Resaltar texto
Для точных пометок выберите страницы или сплошное полотно.|For precise annotations, choose pages or continuous reading.|Wählen Sie für genaue Anmerkungen Seiten oder fortlaufendes Lesen.|Pour des annotations précises, choisissez le mode pages ou continu.|Para anotaciones precisas, elija páginas o lectura continua.
Добавить закладку|Add bookmark|Lesezeichen hinzufügen|Ajouter un signet|Añadir marcador
Добавить заметку|Add note|Notiz hinzufügen|Ajouter une note|Añadir nota
Изменить заметку|Edit note|Notiz bearbeiten|Modifier la note|Editar nota
Добавить пометку|Add annotation|Anmerkung hinzufügen|Ajouter une annotation|Añadir anotación
Закладка|Bookmark|Lesezeichen|Signet|Marcador
Заметка|Note|Notiz|Note|Nota
Изменить|Edit|Bearbeiten|Modifier|Editar
Нет пометок|No annotations|Keine Anmerkungen|Aucune annotation|Sin anotaciones
Перейти|Go to|Gehe zu|Aller à|Ir a
Пометки|Annotations|Anmerkungen|Annotations|Anotaciones
Создайте закладку или выделите текст.|Create a bookmark or highlight some text.|Erstellen Sie ein Lesezeichen oder markieren Sie Text.|Créez un signet ou surlignez du texte.|Cree un marcador o resalte texto.
Удалить пометку?|Delete annotation?|Anmerkung löschen?|Supprimer l’annotation ?|¿Eliminar anotación?
Обслуживание библиотеки|Library maintenance|Bibliothek verwalten|Gestion de la bibliothèque|Mantenimiento de la biblioteca
Пакетное изменение метаданных|Batch metadata editing|Metadaten im Stapel bearbeiten|Modifier les métadonnées par lots|Edición de metadatos por lotes
Поиск дубликатов|Find duplicates|Duplikate suchen|Rechercher les doublons|Buscar duplicados
Продолжить чтение|Continue reading|Weiterlesen|Continuer la lecture|Continuar leyendo
Авторы и жанры разделяются точкой с запятой. При изменении цикла его номер сбрасывается.|Separate authors and genres with semicolons. Changing the series resets its number.|Trennen Sie Autoren und Genres mit Semikolons. Beim Ändern der Reihe wird die Bandnummer zurückgesetzt.|Séparez les auteurs et les genres par des points-virgules. Modifier le cycle réinitialise son numéro.|Separe autores y géneros con punto y coma. Cambiar la serie restablece su número.
Будет изменено книг: %d|Books to be changed: %d|Zu ändernde Bücher: %d|Livres à modifier : %d|Libros que se modificarán: %d
Выбрано книг: %d|Books selected: %d|Ausgewählte Bücher: %d|Livres sélectionnés : %d|Libros seleccionados: %d
Выбрать все|Select all|Alle auswählen|Tout sélectionner|Seleccionar todo
Дубликаты не найдены|No duplicates found|Keine Duplikate gefunden|Aucun doublon trouvé|No se encontraron duplicados
Отметьте книги и только те поля, которые требуется изменить. Пустое выбранное поле очищается (язык становится неопределённым).|Select the books and only the fields to change. An empty selected field is cleared (language becomes undefined).|Wählen Sie Bücher und nur zu ändernde Felder aus. Leere ausgewählte Felder werden gelöscht (Sprache wird unbestimmt).|Sélectionnez les livres et uniquement les champs à modifier. Un champ sélectionné vide est effacé (la langue devient indéterminée).|Seleccione los libros y solo los campos que desea cambiar. Un campo seleccionado vacío se borra (el idioma queda sin determinar).
Предпросмотр изменений|Preview changes|Änderungen prüfen|Aperçu des modifications|Vista previa de cambios
Применить изменения|Apply changes|Änderungen anwenden|Appliquer les modifications|Aplicar cambios
Проверка файлов…|Checking files…|Dateien werden geprüft…|Vérification des fichiers…|Comprobando archivos…
Сравнение контрольных сумм…|Comparing checksums…|Prüfsummen werden verglichen…|Comparaison des sommes de contrôle…|Comparando sumas de comprobación…
Сравнение названий и авторов…|Comparing titles and authors…|Titel und Autoren werden verglichen…|Comparaison des titres et des auteurs…|Comparando títulos y autores…
Подготовка групп…|Preparing groups…|Gruppen werden vorbereitet…|Préparation des groupes…|Preparando grupos…
Поиск дубликатов отменён.|Duplicate search cancelled.|Duplikatsuche abgebrochen.|Recherche de doublons annulée.|Búsqueda de duplicados cancelada.
Каталог изменился. Повторите поиск.|The catalog changed. Search again.|Der Katalog wurde geändert. Erneut suchen.|Le catalogue a changé. Relancez la recherche.|El catálogo ha cambiado. Busca de nuevo.
Повторить поиск|Search again|Erneut suchen|Relancer la recherche|Buscar de nuevo
Показан результат предыдущей завершённой проверки.|Showing the result of the previous completed scan.|Ergebnis der letzten abgeschlossenen Prüfung wird angezeigt.|Résultat de la dernière vérification terminée affiché.|Se muestra el resultado de la última comprobación finalizada.
Групп: %d · Записей: %d|Groups: %d · Entries: %d|Gruppen: %d · Einträge: %d|Groupes : %d · Entrées : %d|Grupos: %d · Entradas: %d
Страница %d из %d|Page %d of %d|Seite %d von %d|Page %d sur %d|Página %d de %d
Книг в группе: %d|Books in group: %d|Bücher in Gruppe: %d|Livres dans le groupe : %d|Libros en el grupo: %d
Копировать путь|Copy path|Pfad kopieren|Copier le chemin|Copiar ruta
Проверьте изменения и имена файлов. Оригиналы будут сохранены в резервных копиях.|Review changes and filenames. Originals will be backed up.|Prüfen Sie Änderungen und Dateinamen. Originale werden gesichert.|Vérifiez les modifications et les noms de fichiers. Les originaux seront sauvegardés.|Revise los cambios y los nombres de archivo. Se guardarán copias de los originales.
Снять выбор|Deselect all|Auswahl aufheben|Tout désélectionner|Deseleccionar todo
Точные копии имеют одинаковый размер и SHA-256. Совпадение названия и авторов лишь указывает на возможные дубликаты. Файлы не удаляются.|Exact copies have the same size and SHA-256. Matching title and authors indicate only possible duplicates. No files are deleted.|Exakte Kopien haben gleiche Größe und SHA-256. Gleiche Titel und Autoren weisen nur auf mögliche Duplikate hin. Keine Dateien werden gelöscht.|Les copies exactes ont la même taille et le même SHA-256. Un titre et des auteurs identiques indiquent seulement des doublons possibles. Aucun fichier n’est supprimé.|Las copias exactas tienen el mismo tamaño y SHA-256. Un título y autores iguales solo indican posibles duplicados. No se elimina ningún archivo.
Точные копии|Exact copies|Exakte Kopien|Copies exactes|Copias exactas
Возможные дубликаты|Possible duplicates|Mögliche Duplikate|Doublons possibles|Posibles duplicados
EPUB содержит цифровую подпись. Пакетное изменение метаданных сделает её недействительной.|This EPUB is digitally signed. Batch metadata editing would invalidate its signature.|Dieses EPUB ist digital signiert. Eine Stapelbearbeitung der Metadaten würde die Signatur ungültig machen.|Cet EPUB est signé numériquement. La modification groupée des métadonnées invaliderait sa signature.|Este EPUB tiene una firma digital. La edición de metadatos por lotes invalidaría su firma.
Файл изменён. Повторите поиск.|The file has changed. Search again.|Die Datei wurde geändert. Suchen Sie erneut.|Le fichier a changé. Relancez la recherche.|El archivo ha cambiado. Vuelve a buscar.
Поиск по тексту книг|Search book text|Buchtexte durchsuchen|Rechercher dans les livres|Buscar en el texto de los libros
Поиск по содержимому|Content search|Inhaltssuche|Recherche dans le contenu|Búsqueda de contenido
Поиск по сохранённым главам всех книг библиотеки, без обращения к сети.|Search saved chapters of every book in the library without accessing the network.|Gespeicherte Kapitel aller Bücher der Bibliothek ohne Netzwerkzugriff durchsuchen.|Rechercher dans les chapitres enregistrés de toute la bibliothèque sans accès au réseau.|Buscar en los capítulos guardados de toda la biblioteca sin acceder a la red.
Слово или фраза|Word or phrase|Wort oder Ausdruck|Mot ou expression|Palabra o frase
Запрос слишком длинный.|The query is too long.|Die Suchanfrage ist zu lang.|La requête est trop longue.|La consulta es demasiado larga.
Отменить|Cancel|Abbrechen|Annuler|Cancelar
Проверено %d из %d|Checked %d of %d|%d von %d geprüft|%d sur %d vérifiés|%d de %d revisados
Совпадений в главах: %d · Книг проверено: %d|Matching chapters: %d · Books checked: %d|Passende Kapitel: %d · Geprüfte Bücher: %d|Chapitres correspondants : %d · Livres vérifiés : %d|Capítulos coincidentes: %d · Libros revisados: %d
Показано первых %d совпадений; уточните запрос.|Showing the first %d matches; refine your query.|Die ersten %d Treffer werden angezeigt; präzisieren Sie die Suche.|Les %d premiers résultats sont affichés ; précisez la recherche.|Se muestran las primeras %d coincidencias; precisa la búsqueda.
Книг с неполным поиском или ошибками: %d|Books with incomplete searches or errors: %d|Bücher mit unvollständiger Suche oder Fehlern: %d|Livres avec recherche incomplète ou erreur : %d|Libros con búsqueda incompleta o errores: %d
Показано первых %d сообщений.|Showing the first %d messages.|Die ersten %d Meldungen werden angezeigt.|Les %d premiers messages sont affichés.|Se muestran los primeros %d mensajes.
Совпадений нет|No matches|Keine Treffer|Aucun résultat|Sin coincidencias
Измените запрос или проверьте сообщения о неполном поиске.|Change the query or check the incomplete-search messages.|Ändern Sie die Suche oder prüfen Sie die Meldungen zur unvollständigen Suche.|Modifiez la requête ou consultez les messages de recherche incomplète.|Cambia la consulta o revisa los mensajes de búsqueda incompleta.
Открыть главу|Open chapter|Kapitel öffnen|Ouvrir le chapitre|Abrir capítulo
Введите слово или фразу. Повторный поиск использует локальный кэш неизменённых книг.|Enter a word or phrase. Subsequent searches use the local cache of unchanged books.|Geben Sie ein Wort oder einen Ausdruck ein. Weitere Suchen nutzen den lokalen Cache unveränderter Bücher.|Saisissez un mot ou une expression. Les recherches suivantes utilisent le cache local des livres inchangés.|Introduce una palabra o frase. Las siguientes búsquedas usan la caché local de los libros sin cambios.
Снимки текста хранятся только в локальном кэше. Показаны главы, а не точные позиции на странице.|Text snapshots remain in the local cache only. Results show chapters, not exact page positions.|Textkopien bleiben nur im lokalen Cache. Die Ergebnisse zeigen Kapitel, keine exakten Seitenpositionen.|Les instantanés de texte restent uniquement dans le cache local. Les résultats désignent des chapitres, pas des positions exactes sur la page.|Las copias de texto solo se guardan en la caché local. Los resultados muestran capítulos, no posiciones exactas en la página.
Очистить кэш поиска…|Clear search cache…|Suchcache leeren…|Vider le cache de recherche…|Borrar caché de búsqueda…
Не удалось очистить кэш.|Could not clear the cache.|Der Cache konnte nicht geleert werden.|Impossible de vider le cache.|No se pudo borrar la caché.
Очистить кэш поиска?|Clear search cache?|Suchcache leeren?|Vider le cache de recherche ?|¿Borrar la caché de búsqueda?
Очистить|Clear|Leeren|Vider|Borrar
Книги и пометки останутся без изменений.|Books and annotations will remain unchanged.|Bücher und Anmerkungen bleiben unverändert.|Les livres et annotations resteront inchangés.|Los libros y las anotaciones permanecerán sin cambios.
Книгу не удалось прочитать или она превышает предел поиска.|The book could not be read or exceeds the search limit.|Das Buch konnte nicht gelesen werden oder überschreitet das Suchlimit.|Le livre est illisible ou dépasse la limite de recherche.|No se pudo leer el libro o supera el límite de búsqueda.
Главы не включены в поиск: %d (формат, размер или ошибка XML).|Chapters not searched: %d (format, size or XML error).|Nicht durchsuchte Kapitel: %d (Format, Größe oder XML-Fehler).|Chapitres non consultés : %d (format, taille ou erreur XML).|Capítulos no buscados: %d (formato, tamaño o error XML).
Экспортировать пометки в Markdown…|Export annotations to Markdown…|Anmerkungen als Markdown exportieren…|Exporter les annotations en Markdown…|Exportar anotaciones a Markdown…
Не удалось экспортировать пометки. Выберите новое имя файла Markdown.|Could not export annotations. Choose a new Markdown filename.|Anmerkungen konnten nicht exportiert werden. Wählen Sie einen neuen Markdown-Dateinamen.|Impossible d’exporter les annotations. Choisissez un nouveau nom de fichier Markdown.|No se pudieron exportar las anotaciones. Elige un nuevo nombre de archivo Markdown.
Без названия|Untitled|Ohne Titel|Sans titre|Sin título
Ресурс|Resource|Ressource|Ressource|Recurso
Смещение UTF-16|UTF-16 offset|UTF-16-Position|Décalage UTF-16|Desplazamiento UTF-16
Скопировать отчёт|Copy report|Bericht kopieren|Copier le rapport|Copiar informe
Ошибок: %d · Предупреждений: %d · Ограничений: %d|Errors: %d · Warnings: %d · Limitations: %d|Fehler: %d · Warnungen: %d · Einschränkungen: %d|Erreurs : %d · Avertissements : %d · Limitations : %d|Errores: %d · Advertencias: %d · Limitaciones: %d
Показать замечания|Show findings|Befunde anzeigen|Afficher les constats|Mostrar resultados
Все|All|Alle|Tous|Todos
Ошибки|Errors|Fehler|Erreurs|Errores
Предупреждения|Warnings|Warnungen|Avertissements|Advertencias
Ограничения|Limitations|Einschränkungen|Limitations|Limitaciones
Проверьте исходный файл или восстановите рабочую копию.|Check the source file or restore a working copy.|Prüfen Sie die Quelldatei oder stellen Sie eine funktionierende Kopie wieder her.|Vérifiez le fichier source ou restaurez une copie fonctionnelle.|Revisa el archivo original o restaura una copia funcional.
Полная проверка EPUB|Full EPUB validation|Vollständige EPUB-Prüfung|Validation EPUB complète|Validación completa de EPUB
Нативный EPUBCheck входит в приложение. Отдельная Java не нужна; проверка локальная, без сети.|Native EPUBCheck is bundled. No separate Java; validation is local, without network access.|Nativer EPUBCheck ist enthalten. Keine separate Java-Installation; die Prüfung erfolgt lokal ohne Netzwerkzugriff.|EPUBCheck natif est intégré. Pas de Java séparé ; validation locale, sans réseau.|EPUBCheck nativo incluido. Sin Java independiente; validación local, sin red.
Проверено: %@|Checked: %@|Geprüft: %@|Vérifié : %@|Comprobado: %@
EPUBCheck: обнаружены замечания|EPUBCheck: findings detected|EPUBCheck: Befunde gefunden|EPUBCheck : problèmes détectés|EPUBCheck: se encontraron problemas
Критических: %d · Ошибок: %d · Предупреждений: %d|Fatal: %d · Errors: %d · Warnings: %d|Kritisch: %d · Fehler: %d · Warnungen: %d|Fatales : %d · Erreurs : %d · Avertissements : %d|Fatales: %d · Errores: %d · Advertencias: %d
Язык замечаний зависит от переводов EPUBCheck; число строк отчёта ограничено.|Message language depends on EPUBCheck translations; report rows are limited.|Die Sprache der Befunde hängt von den EPUBCheck-Übersetzungen ab; die Anzahl der Berichtszeilen ist begrenzt.|La langue des messages dépend des traductions EPUBCheck ; le nombre de lignes du rapport est limité.|El idioma de los mensajes depende de las traducciones de EPUBCheck; las filas del informe son limitadas.
Встроенный EPUBCheck отсутствует. Переустановите Folio.|Bundled EPUBCheck is missing. Reinstall Folio.|Der integrierte EPUBCheck fehlt. Installieren Sie Folio erneut.|EPUBCheck intégré est absent. Réinstallez Folio.|Falta EPUBCheck integrado. Reinstala Folio.
Изолированная проверка EPUBCheck недоступна.|Isolated EPUBCheck validation is unavailable.|Die isolierte EPUBCheck-Prüfung ist nicht verfügbar.|La validation EPUBCheck isolée est indisponible.|La validación aislada de EPUBCheck no está disponible.
EPUBCheck превысил время проверки.|EPUBCheck validation timed out.|Zeitlimit der EPUBCheck-Prüfung überschritten.|Le délai de validation EPUBCheck est dépassé.|Se agotó el tiempo de validación de EPUBCheck.
Отчёт EPUBCheck превышает допустимый размер.|EPUBCheck report exceeds the size limit.|Der EPUBCheck-Bericht überschreitet die Größenbegrenzung.|Le rapport EPUBCheck dépasse la taille limite.|El informe de EPUBCheck supera el límite de tamaño.
EPUBCheck не завершил проверку или вернул некорректный отчёт.|EPUBCheck did not finish or returned an invalid report.|EPUBCheck wurde nicht abgeschlossen oder lieferte einen ungültigen Bericht.|EPUBCheck n’a pas terminé ou a renvoyé un rapport invalide.|EPUBCheck no terminó o devolvió un informe no válido.
Не удалось запустить встроенный EPUBCheck.|Could not launch bundled EPUBCheck.|Der integrierte EPUBCheck konnte nicht gestartet werden.|Impossible de lancer EPUBCheck intégré.|No se pudo iniciar EPUBCheck integrado.
Не указан идентификатор книги.|The book identifier is missing.|Die Buchkennung fehlt.|L’identifiant du livre manque.|Falta el identificador del libro.
Ресурс повторяется в списке чтения.|A resource is repeated in the reading order.|Eine Ressource erscheint mehrfach in der Lesereihenfolge.|Une ressource est répétée dans l’ordre de lecture.|Un recurso se repite en el orden de lectura.
Не найдено оглавление EPUB.|EPUB navigation was not found.|Das EPUB-Inhaltsverzeichnis fehlt.|La navigation EPUB est introuvable.|No se encontró la navegación EPUB.
Основной идентификатор OPF некорректен.|The primary OPF identifier is invalid.|Die primäre OPF-Kennung ist ungültig.|L’identifiant OPF principal est incorrect.|El identificador principal OPF no es válido.
Отсутствует ресурс.|A resource is missing.|Eine Ressource fehlt.|Une ressource manque.|Falta un recurso.
Ошибка XML.|XML error.|XML-Fehler.|Erreur XML.|Error de XML.
Необычный тип ресурса в списке чтения.|Unusual resource type in the reading order.|Ungewöhnlicher Ressourcentyp in der Lesereihenfolge.|Type de ressource inhabituel dans l’ordre de lecture.|Tipo de recurso inusual en el orden de lectura.
Внутренняя ссылка ведёт к отсутствующему или недопустимому ресурсу.|An internal link points to a missing or invalid resource.|Ein interner Link verweist auf eine fehlende oder ungültige Ressource.|Un lien interne pointe vers une ressource absente ou invalide.|Un enlace interno apunta a un recurso ausente o no válido.
Дополнительная проверка ресурса ограничена размером или сложностью.|Additional resource inspection is limited by size or complexity.|Die zusätzliche Ressourcenprüfung ist durch Größe oder Komplexität begrenzt.|La vérification approfondie de la ressource est limitée par sa taille ou sa complexité.|La revisión adicional del recurso está limitada por su tamaño o complejidad.
Проверьте поля во вкладке сведений о книге.|Review the fields in the book information tab.|Prüfen Sie die Felder unter Buchinformationen.|Vérifiez les champs de l’onglet Informations sur le livre.|Revisa los campos de la pestaña de información del libro.
Добавьте обложку в сведениях о книге, если она нужна.|Add a cover in the book information tab if needed.|Fügen Sie bei Bedarf ein Cover in den Buchinformationen hinzu.|Ajoutez une couverture dans les informations du livre si nécessaire.|Añade una portada en la información del libro si hace falta.
Сверьте манифест, порядок чтения и оглавление в исходном EPUB.|Check the manifest, reading order and navigation in the source EPUB.|Prüfen Sie Manifest, Lesereihenfolge und Inhaltsverzeichnis im Quell-EPUB.|Vérifiez le manifeste, l’ordre de lecture et la navigation dans l’EPUB source.|Revisa el manifiesto, el orden de lectura y la navegación del EPUB original.
Откройте указанный ресурс в редакторе и проверьте XML или относительный путь.|Open the specified resource in the editor and check its XML or relative path.|Öffnen Sie die angegebene Ressource im Editor und prüfen Sie XML oder relativen Pfad.|Ouvrez la ressource indiquée dans l’éditeur et vérifiez son XML ou son chemin relatif.|Abre el recurso indicado en el editor y revisa el XML o la ruta relativa.
Проверьте этот ресурс внешним валидатором.|Check this resource with an external validator.|Prüfen Sie die Ressource mit einem externen Validator.|Vérifiez cette ressource avec un validateur externe.|Revisa este recurso con un validador externo.
Обновления|Updates|Updates|Mises à jour|Actualizaciones
Открыть выпуски…|Open releases…|Veröffentlichungen öffnen…|Ouvrir les versions…|Abrir versiones…
Проверяйте выпуски вручную; Folio не загружает и не устанавливает обновления автоматически.|Check releases manually; Folio does not download or install updates automatically.|Prüfen Sie Veröffentlichungen manuell; Folio lädt oder installiert Updates nicht automatisch.|Consultez les versions manuellement ; Folio ne télécharge ni n’installe automatiquement les mises à jour.|Revisa las versiones manualmente; Folio no descarga ni instala actualizaciones automáticamente.
"""#
}

func L(_ source: String) -> String {
    FolioLocalization.string(source, language: FolioLocalization.currentLanguage)
}

func LFormat(_ source: String, _ arguments: CVarArg...) -> String {
    let language = FolioLocalization.currentLanguage
    return String(format: FolioLocalization.string(source, language: language), locale: Locale(identifier: language), arguments: arguments)
}
