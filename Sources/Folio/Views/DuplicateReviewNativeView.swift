import AppKit
import Combine
import Foundation
import FolioCore

/// Native NSViewController and NSTableView: the empty/result/progress controls
/// are permanent instances, updated in place. The SwiftUI sheet only hosts one
/// AppKit controller and does not observe the scanner's publisher.
@MainActor final class DuplicateReviewController:NSViewController,NSTableViewDataSource,NSTableViewDelegate,NSMenuDelegate {
    private var books:[BookItem]
    private var reveal:(BookItem)->Void
    private var onClose:()->Void
    private var generation:Int
    private var catalogStillCurrent:(Int)->Bool
    private let model:DuplicateReviewModel
    private var subscriptions=Set<AnyCancellable>()
    private var renderPending=false,rowsDirty=true,ended=false,appeared=false
    private var rows:[DuplicateReviewIndex.Row]=[]
    private var actionsCurrent=false

    private let heading=NSTextField(labelWithString:L("Поиск дубликатов"))
    private let explanation=NSTextField(wrappingLabelWithString:L("Точные копии имеют одинаковый размер и SHA-256. Совпадение названия и авторов лишь указывает на возможные дубликаты. Файлы не удаляются."))
    private let phase=NSTextField(labelWithString:"")
    private let progressCount=NSTextField(labelWithString:"")
    private let progress=NSProgressIndicator()
    private let report=NSTextField(wrappingLabelWithString:"")
    private let stale=NSTextField(labelWithString:L("Показан результат предыдущей завершённой проверки."))
    private let emptyIcon=NSImageView(image:NSImage(systemSymbolName:"checkmark.circle",accessibilityDescription:nil) ?? NSImage())
    private let emptyLabel=NSTextField(labelWithString:"")
    private let groupCount=NSTextField(labelWithString:"")
    private let pageLabel=NSTextField(labelWithString:"")
    private let retryButton=NSButton(title:L("Повторить поиск"),target:nil,action:nil)
    private let cancelButton=NSButton(title:L("Отменить"),target:nil,action:nil)
    private let closeButton=NSButton(title:L("Закрыть"),target:nil,action:nil)
    private let previousButton=NSButton(title:"‹",target:nil,action:nil)
    private let nextButton=NSButton(title:"›",target:nil,action:nil)
    private let table=NSTableView()
    private let scroll=NSScrollView()
    private let progressRow=NSStackView()
    private let resultBar=NSStackView()
    private let resultArea=NSView()
    private let emptyState=NSStackView()
    private let copyMenu=NSMenu()
    private let copyItem=NSMenuItem(title:L("Копировать путь"),action:nil,keyEquivalent:"")

    init(books:[BookItem],reveal:@escaping (BookItem)->Void,onClose:@escaping ()->Void,
         model:DuplicateReviewModel,catalogGeneration:Int,catalogStillCurrent:@escaping (Int)->Bool) {
        self.books=books;self.reveal=reveal;self.onClose=onClose;self.model=model
        self.generation=catalogGeneration;self.catalogStillCurrent=catalogStillCurrent
        super.init(nibName:nil,bundle:nil)
        preferredContentSize=NSSize(width:790,height:580)
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}

    override func loadView() {
        let root=NSView(frame:NSRect(x:0,y:0,width:790,height:580))
        let stack=NSStackView()
        stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=12
        stack.translatesAutoresizingMaskIntoConstraints=false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:root.leadingAnchor,constant:22),
            stack.trailingAnchor.constraint(equalTo:root.trailingAnchor,constant:-22),
            stack.topAnchor.constraint(equalTo:root.topAnchor,constant:22),
            stack.bottomAnchor.constraint(equalTo:root.bottomAnchor,constant:-22)
        ])
        func add(_ v:NSView,wide:Bool=true){
            stack.addArrangedSubview(v)
            if wide {v.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true}
        }
        heading.font=NSFont.systemFont(ofSize:20,weight:.semibold)
        explanation.textColor = .secondaryLabelColor
        explanation.maximumNumberOfLines=4
        add(heading);add(explanation)
        progressRow.orientation = .vertical;progressRow.alignment = .leading;progressRow.spacing=4
        let progressTitle=NSStackView(views:[phase,NSView(),progressCount]);progressTitle.orientation = .horizontal
        progressTitle.distribution = .fill;progressTitle.alignment = .firstBaseline
        phase.textColor = .secondaryLabelColor;progressCount.textColor = .secondaryLabelColor
        progressCount.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
        progress.style = .bar;progress.isIndeterminate=false
        progress.setAccessibilityIdentifier("duplicate-scan-progress")
        progressRow.addArrangedSubview(progressTitle);progressRow.addArrangedSubview(progress)
        progressTitle.widthAnchor.constraint(equalTo:progressRow.widthAnchor).isActive=true
        progress.widthAnchor.constraint(equalTo:progressRow.widthAnchor).isActive=true
        add(progressRow)
        report.textColor = .secondaryLabelColor;report.maximumNumberOfLines=4;add(report)
        stale.textColor = .secondaryLabelColor;stale.font = .systemFont(ofSize:NSFont.smallSystemFontSize);add(stale)

        previousButton.target=self;previousButton.action=#selector(previousPage)
        nextButton.target=self;nextButton.action=#selector(nextPage)
        previousButton.setAccessibilityLabel(L("Предыдущая страница"));nextButton.setAccessibilityLabel(L("Следующая страница"))
        previousButton.toolTip=L("Предыдущая страница");nextButton.toolTip=L("Следующая страница")
        pageLabel.font = .monospacedDigitSystemFont(ofSize:NSFont.smallSystemFontSize,weight:.regular)
        groupCount.font = .systemFont(ofSize:NSFont.systemFontSize,weight:.semibold)
        resultBar.orientation = .horizontal;resultBar.alignment = .firstBaseline;resultBar.distribution = .fill;resultBar.spacing=8
        [groupCount,NSView(),previousButton,pageLabel,nextButton].forEach{resultBar.addArrangedSubview($0)}
        add(resultBar)
        let column=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("duplicate-row"))
        column.width=710;column.minWidth=400;column.resizingMask = .autoresizingMask
        table.addTableColumn(column);table.headerView=nil;table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource=self;table.delegate=self;table.usesAlternatingRowBackgroundColors=true
        table.selectionHighlightStyle = .none;table.allowsEmptySelection=true
        table.setAccessibilityIdentifier("duplicate-review-page")
        copyItem.target=self;copyItem.action=#selector(copyPath)
        copyMenu.autoenablesItems=false;copyMenu.delegate=self;copyMenu.addItem(copyItem);table.menu=copyMenu
        scroll.documentView=table;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints=false
        resultArea.addSubview(scroll)
        NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo:resultArea.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:resultArea.trailingAnchor),scroll.topAnchor.constraint(equalTo:resultArea.topAnchor),
            scroll.bottomAnchor.constraint(equalTo:resultArea.bottomAnchor)])
        emptyIcon.symbolConfiguration=NSImage.SymbolConfiguration(pointSize:38,weight:.regular)
        emptyIcon.contentTintColor = .secondaryLabelColor
        emptyIcon.setAccessibilityElement(false)
        emptyLabel.font = .systemFont(ofSize:16,weight:.semibold)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.setAccessibilityIdentifier("duplicate-empty-status")
        emptyState.orientation = .vertical;emptyState.alignment = .centerX;emptyState.spacing=10
        emptyState.addArrangedSubview(emptyIcon);emptyState.addArrangedSubview(emptyLabel)
        emptyState.translatesAutoresizingMaskIntoConstraints=false;resultArea.addSubview(emptyState)
        NSLayoutConstraint.activate([emptyState.centerXAnchor.constraint(equalTo:resultArea.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo:resultArea.centerYAnchor),
            emptyState.leadingAnchor.constraint(greaterThanOrEqualTo:resultArea.leadingAnchor,constant:8),
            emptyState.trailingAnchor.constraint(lessThanOrEqualTo:resultArea.trailingAnchor,constant:-8)])
        resultArea.setContentHuggingPriority(.defaultLow,for:.vertical)
        resultArea.heightAnchor.constraint(greaterThanOrEqualToConstant:100).isActive=true
        add(resultArea)

        retryButton.target=self;retryButton.action=#selector(retrySearch)
        cancelButton.target=self;cancelButton.action=#selector(cancelSearch)
        closeButton.target=self;closeButton.action=#selector(closeReview)
        retryButton.setAccessibilityIdentifier("duplicate-scan-retry")
        cancelButton.setAccessibilityIdentifier("duplicate-scan-cancel")
        closeButton.setAccessibilityIdentifier("duplicate-scan-close")
        closeButton.keyEquivalent="\u{1b}"
        [retryButton,cancelButton,closeButton,previousButton,nextButton].forEach{$0.bezelStyle = .rounded}
        let footer=NSStackView(views:[retryButton,cancelButton,NSView(),closeButton])
        footer.orientation = .horizontal;footer.alignment = .centerY;footer.distribution = .fill;footer.spacing=8
        add(footer)
        view=root
        bindModel()
        render()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !appeared,!ended else{return}
        appeared=true
        if catalogStillCurrent(generation) {model.startIfNeeded(books:books,catalogGeneration:generation)}
        else{model.invalidateCatalog()}
        scheduleRender()
    }
    override func viewWillDisappear() {super.viewWillDisappear();endReview()}

    func updateInput(books:[BookItem],reveal:@escaping(BookItem)->Void,onClose:@escaping()->Void,
                     generation:Int,isCurrent:@escaping(Int)->Bool) {
        let changed=self.generation != generation
        self.books=books;self.reveal=reveal;self.onClose=onClose;self.generation=generation;catalogStillCurrent=isCurrent
        if changed && !ended {model.invalidateCatalog()}
        if isViewLoaded && !ended {scheduleRender()}
    }

    private func bindModel() {
        model.objectWillChange.sink {[weak self] _ in self?.scheduleRender()}.store(in:&subscriptions)
        model.$result.dropFirst().sink {[weak self] _ in self?.rowsDirty=true;self?.scheduleRender()}.store(in:&subscriptions)
        model.$pageIndex.dropFirst().sink {[weak self] _ in self?.rowsDirty=true;self?.scheduleRender()}.store(in:&subscriptions)
    }
    private func scheduleRender() {
        guard !renderPending,!ended else{return}
        renderPending=true
        DispatchQueue.main.async {[weak self] in
            guard let self,!self.ended else{return}
            self.renderPending=false;self.render()
        }
    }

    private func render() {
        let current=model.isCurrent && model.catalogGeneration==generation && catalogStillCurrent(model.catalogGeneration)
        let scanning=model.isScanning
        retryButton.isHidden=scanning;retryButton.isEnabled = !scanning && catalogStillCurrent(generation)
        cancelButton.isHidden = !scanning;cancelButton.isEnabled=scanning
        progressRow.isHidden = !(scanning && model.progress != nil)
        if let p=model.progress {
            phase.stringValue=phaseTitle(p.phase)
            progressCount.stringValue=LFormat("Проверено %d из %d",p.completed,p.total)
            progress.maxValue=Double(max(1,p.total));progress.doubleValue=Double(p.completed)
        }
        report.stringValue=model.report ?? "";report.isHidden=model.report==nil;report.toolTip=model.report
        stale.isHidden = model.result==nil || current
        let hasRows=(model.result?.totalRows ?? 0)>0
        resultBar.isHidden = !hasRows;scroll.isHidden = !hasRows;emptyState.isHidden=hasRows
        emptyIcon.isHidden=model.result==nil
        emptyLabel.stringValue=model.result==nil ? (scanning ? L("Проверка файлов…") : "") : L("Дубликаты не найдены")
        if let result=model.result {
            groupCount.stringValue=LFormat("Групп: %d · Записей: %d",result.groups.count,result.totalRows)
            let page=min(max(0,model.pageIndex),result.pageCount-1)
            pageLabel.stringValue=LFormat("Страница %d из %d",page+1,result.pageCount)
            previousButton.isEnabled=page>0;nextButton.isEnabled=page+1<result.pageCount
        }
        if rowsDirty || current != actionsCurrent {
            rowsDirty=false;actionsCurrent=current
            rows=model.result?.page(model.pageIndex).rows ?? []
            table.reloadData()
        }
    }
    private func phaseTitle(_ phase:DuplicateScanProgress.Phase)->String {
        switch phase {
        case .validating:return L("Проверка файлов…")
        case .hashing:return L("Сравнение контрольных сумм…")
        case .metadata:return L("Сравнение названий и авторов…")
        case .grouping:return L("Подготовка групп…")
        }
    }

    @objc private func retrySearch(){
        guard !ended,!model.isScanning,catalogStillCurrent(generation) else{return}
        // Defer model mutations until the native button's event finishes.
        retryButton.isEnabled=false
        DispatchQueue.main.async {[weak self] in
            guard let self,!self.ended,!self.model.isScanning else{return}
            if self.catalogStillCurrent(self.generation) {self.model.start(books:self.books,catalogGeneration:self.generation)}
            else{self.model.invalidateCatalog()}
        }
    }
    @objc private func cancelSearch(){model.cancel()}
    @objc private func closeReview(){endReview();onClose()}
    @objc private func previousPage(){model.showPage(model.pageIndex-1)}
    @objc private func nextPage(){model.showPage(model.pageIndex+1)}

    func endReview(){
        guard !ended else{return}
        ended=true;subscriptions.removeAll();model.stop()
    }
    private func canAct()->Bool {
        guard !ended,model.isCurrent,model.catalogGeneration==generation,catalogStillCurrent(model.catalogGeneration) else {
            if !ended && !catalogStillCurrent(generation) {model.invalidateCatalog()}
            return false
        }
        return true
    }

    func numberOfRows(in tableView:NSTableView)->Int{rows.count}
    func tableView(_ tableView:NSTableView,heightOfRow row:Int)->CGFloat {
        guard rows.indices.contains(row) else{return 36}
        if case .heading=rows[row].content{return 32}
        return 54
    }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        guard rows.indices.contains(row) else{return nil}
        let rowView=NSTableCellView()
        let content:NSStackView
        switch rows[row].content {
        case .heading(let kind,let count):
            let title=NSTextField(labelWithString:L(kind == .exact ? "Точные копии" : "Возможные дубликаты"))
            title.font = .systemFont(ofSize:NSFont.systemFontSize,weight:.semibold);title.textColor = .secondaryLabelColor
            let countLabel=NSTextField(labelWithString:LFormat("Книг в группе: %d",count))
            countLabel.font = .systemFont(ofSize:NSFont.smallSystemFontSize);countLabel.textColor = .secondaryLabelColor
            content=NSStackView(views:[title,NSView(),countLabel]);content.orientation = .horizontal;content.alignment = .centerY
        case .book(let book):
            let title=NSTextField(labelWithString:book.metadata.title);title.font = .systemFont(ofSize:NSFont.systemFontSize,weight:.medium)
            title.lineBreakMode = .byTruncatingTail
            let path=NSTextField(labelWithString:book.id.path)
            path.font = .systemFont(ofSize:NSFont.smallSystemFontSize);path.textColor = .secondaryLabelColor
            path.lineBreakMode = .byTruncatingMiddle;path.toolTip=book.id.path
            title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            path.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            let labels=NSStackView(views:[title,path]);labels.orientation = .vertical;labels.alignment = .leading;labels.spacing=3
            labels.setContentHuggingPriority(.defaultLow,for:.horizontal)
            let size=NSTextField(labelWithString:ByteCountFormatter.string(fromByteCount:book.fileSize,countStyle:.file))
            size.font = .systemFont(ofSize:NSFont.smallSystemFontSize);size.textColor = .secondaryLabelColor
            size.setContentCompressionResistancePriority(.required,for:.horizontal)
            let action=DuplicateRowButton(title:L("Показать в Finder")){
                [weak self] in if let self,self.canAct(){self.reveal(book)}
            }
            action.isEnabled=actionsCurrent
            content=NSStackView(views:[labels,NSView(),size,action])
            content.orientation = .horizontal;content.alignment = .centerY;content.spacing=10
        }
        content.distribution = .fill;content.translatesAutoresizingMaskIntoConstraints=false
        rowView.addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo:rowView.leadingAnchor,constant:8),
            content.trailingAnchor.constraint(equalTo:rowView.trailingAnchor,constant:-8),
            content.topAnchor.constraint(equalTo:rowView.topAnchor,constant:3),
            content.bottomAnchor.constraint(equalTo:rowView.bottomAnchor,constant:-3)])
        return rowView
    }
#if FOLIO_NATIVE_DUPLICATE_QA
    // Compiled exclusively into the existing layout regression binary. The
    // release never exposes a fixture result or an imperative test action.
    func loadFixturePage(_ index:DuplicateReviewIndex,page requested:Int) {
        _=view
        endReview()
        let page=index.page(requested)
        rows=page.rows;actionsCurrent=false
        groupCount.stringValue=LFormat("Групп: %d · Записей: %d",index.groups.count,index.totalRows)
        pageLabel.stringValue=LFormat("Страница %d из %d",page.index+1,index.pageCount)
        resultBar.isHidden=false;scroll.isHidden=false;emptyState.isHidden=true
        progressRow.isHidden=true;stale.isHidden=true;report.isHidden=true
        previousButton.isEnabled=page.index>0;nextButton.isEnabled=page.index+1<index.pageCount
        table.reloadData()
    }
    var fixtureNativeRowCount:Int {table.numberOfRows}
#endif
    func menuNeedsUpdate(_ menu:NSMenu){
        let index=table.clickedRow
        if rows.indices.contains(index),case .book=rows[index].content {copyItem.isEnabled=actionsCurrent}
        else {copyItem.isEnabled=false}
    }
    @objc private func copyPath(){
        let index=table.clickedRow
        guard rows.indices.contains(index),case .book(let book)=rows[index].content,canAct() else{return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(book.id.path,forType:.string)
    }
}

@MainActor private final class DuplicateRowButton:NSButton {
    private let callback:()->Void
    init(title:String,callback:@escaping()->Void) {
        self.callback=callback;super.init(frame:.zero);self.title=title;target=self;action=#selector(pressed)
        bezelStyle = .rounded
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    @objc private func pressed(){callback()}
}
