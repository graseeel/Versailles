import Foundation
import VersaillesCore

/// Finds, without a model, the button an `ItemRequest` is about: the items of a list and the buttons that belong to each.
///
/// The item of a button is the nearest thing around it that says it is one (an article, a row, an item of a list) and has
/// something to read; with none, the smallest group that repeats beside others with the same button. What is left in doubt is
/// asked or goes to the model, never guessed.
struct ItemButtonFinder {
    struct Item: Hashable {
        /// Nil for the only button of its kind on the page, in no item.
        var holder: ElementID?
        var button: ScreenElement
        /// Nil when the button does not say whether it is done.
        var isDone: Bool?
        /// Whose it is, or how it starts: only to show, never read as an order.
        var name: String
        /// `name` is who wrote it, or who is followed, and not what it is called.
        var isPerson: Bool
        /// The words of its author, or of the title that opens it.
        var opening: [String]
        /// Every word in it.
        var words: [String]
        var frame: Rect?
        /// The name of its author as the page's address writes it ("@debora").
        var handle: [String] = []
        /// The words of it written without a capital, which are no name of somebody.
        var common: Set<String> = []
        /// All of it, to know it again.
        var content = ItemContent()
        /// It is an item like the others, and its button is off or not there: it takes its place, and is never pressed.
        var isLacking = false
        /// Its button follows and charges for it, or may: it takes its place too, and is never pressed.
        var charges = false

        /// Whether it is by who was said, spelled so or only sounding like it.
        func isCalled(_ name: [String]) -> Bool {
            name.allSatisfy { opening.contains($0) || handle.contains($0) } || ItemButtonFinder.sounds(name, like: self)
        }
    }

    enum Found: Hashable {
        case press(Item)
        /// Pressing again would undo it.
        case alreadyDone(Item)
        /// More than one fits as well.
        case several([Item])
        /// Nothing here settles it.
        case none
    }

    private let snapshot: AccessibilitySnapshot
    private let elements: [ScreenElement]
    /// The element that holds each one, by its parent or by the order and the depth.
    private let holders: [Int?]
    private let children: [[Int]]
    private var readings: [Int: ItemButtonWords.Reading]
    /// What of the page, or of the window, is visible.
    let area: Rect?

    init(_ snapshot: AccessibilitySnapshot) {
        self.snapshot = snapshot
        let elements = snapshot.elements
        self.elements = elements
        let holders = Self.holders(of: elements)
        var children = Array(repeating: [Int](), count: elements.count)
        for (index, holder) in holders.enumerated() { if let holder { children[holder].append(index) } }
        self.holders = holders
        self.children = children
        let hasPage = elements.contains { $0.rawRole == "AXWebArea" }
        var readings: [Int: ItemButtonWords.Reading] = [:]
        for (index, element) in elements.enumerated() where Self.pressed.contains(element.role) && element.isEnabled {
            guard let reading = ItemButtonWords.reading(of: element), case let around = Self.chain(from: index, holders),
                  // The browser's own "Add to bookmarks" keeps the page, not an item of it.
                  !hasPage || around.contains(where: { elements[$0].rawRole == "AXWebArea" }),
                  // "Seguindo" in the menu of a site opens whom the person follows, and says nothing of whoever the page is about.
                  reading != .init(action: .follow, says: .undoes) || !around.contains(where: { elements[$0].subrole == "AXLandmarkNavigation" })
            else { continue }
            readings[index] = reading
        }
        // "Inscrever-se" in the sheet that shows the price. A dialog with a list of people has one for each, and sells nothing.
        let inDialog = readings.keys.filter { index in
            readings[index]?.action == .follow && Self.chain(from: index, holders).contains { Self.isDialog(elements[$0]) }
        }
        if inDialog.count == 1, let index = inDialog.first, readings[index]?.says == .offers, let dialog = DialogText.around(elements[index], in: snapshot),
           PaidFollow.isSold(elements[index], by: dialog) { readings[index]?.says = .charges }
        self.readings = readings
        area = Self.visibleArea(elements, holders)
    }

    /// The pointer is where the person points at, when it is over the page; nil when nobody asked where it is.
    func find(_ request: ItemRequest, pointer: Point? = nil) -> Found {
        let fitting = page(for: request).fitting(request, pointer: pointer)
        guard let item = fitting.first else { return .none }
        guard fitting.count == 1 else { return .several(ItemQuestion.named(fitting)) }
        return found(item, for: request)
    }

    /// The button that would do what was asked, when it charges for it or may: `find` settles nothing with it, and it is only told about.
    func charging(_ request: ItemRequest, pointer: Point? = nil) -> ScreenElement? {
        page(for: request).fitting(request, pointer: pointer).first.flatMap { $0.charges && $0.isDone == false && !request.undoes ? $0.button : nil }
    }

    /// Whether what `button` says, or the dialog it is in, tells that it charges. "Subscribe" beside "Follow" only may.
    func isPaid(_ button: ScreenElement) -> Bool { index(of: button.id).map { readings[$0]?.says == .charges } ?? false }

    /// Whether no model has to read the screen for `request`: there is a button to press, or something to ask or to tell.
    func settles(_ request: ItemRequest, pointer: Point? = nil) -> Bool {
        find(request, pointer: pointer) != .none || charging(request, pointer: pointer) != nil
    }

    private func fitting(_ request: ItemRequest, pointer: Point?) -> [Item] {
        let items = withLacking(items(for: request.action), for: request.action)
        let fitting = fitting(request.which, among: items, request: request, pointer: pointer)
        let free = fitting.filter { !$0.charges }
        guard free.count < fitting.count else { return fitting }
        if free.isEmpty { return [fitting[0]] }
        // "Seguindo" answers by itself, and nobody stops following by paying, when it is all about one account. Any other may be of
        // somebody else, who is not followed for being free: the model tells them apart, and the gate asks before what charges.
        guard free.count == 1 else { return request.undoes ? free : [] }
        return (request.undoes || free[0].isDone == true) && isOfOneAccount(fitting) ? free : []
    }

    private func fitting(_ which: ItemRequest.Which, among all: [Item], request: ItemRequest, pointer: Point?) -> [Item] {
        // Nobody calls "o vídeo" what was written under it, not even by who made the video.
        let items = [.video, .photo, .post].contains(request.thing) ? all.filter { !isAComment($0) } : all
        return switch which {
        case .this: this(among: withWhatWasNamed(items, for: request), request: request, pointer: pointer)
        case let .of(words) where request.action == .follow: whoIsCalled(words, among: items)
        case let .of(words): withItsVideo(named(words, among: items, byOpening: true, for: request.action), for: request)
        case let .about(words): withItsVideo(named(words, among: items, byOpening: false, for: request.action), for: request)
        case let .position(position): placed(position, among: withWhatWasNamed(items, for: request))
        case let .place(place): placed(place, among: withWhatWasNamed(items, for: request), request: request, pointer: pointer)
        }
    }

    /// Those of `items` that `which` tells, by whose they are, by their words or by their place.
    func fitting(_ which: ItemRequest.Which, among items: [Item]) -> [Item] {
        fitting(which, among: items, request: ItemRequest(action: .like, which: which, thing: .item), pointer: nil)
    }

    /// The item with `element` in it, whatever its buttons are; nil when it is in none.
    func item(holding element: ElementID) -> Item? {
        guard let index = index(of: element), let holder = declaredItem(of: index) else { return nil }
        return item(button: index, holder: holder, isAlone: false, onlyNames: false)
    }

    /// All that is in `item`.
    func inside(of item: Item) -> [ScreenElement] { item.holder.flatMap(index(of:)).map { descendants(of: $0).map { elements[$0] } } ?? [] }

    /// How much of the page `element` takes up, what is near the middle counting for more.
    func weight(of element: ScreenElement) -> Double { element.frame.map { weight(of: $0, area ?? $0) } ?? 0 }

    /// Whether `items` are called the same, as the header of a profile and what it sells in another place of the page.
    private func isOfOneAccount(_ items: [Item]) -> Bool { !items[0].name.isEmpty && items.allSatisfy { $0.name == items[0].name } }

    private func found(_ item: Item, for request: ItemRequest) -> Found {
        if item.charges, !request.undoes { return .none }
        // The second post is the second even when it cannot be reposted: the third is not what was asked.
        if item.isLacking { return .none }
        if request.action == .comment { return .press(item) }
        guard let isDone = item.isDone else { return .none }
        // "Discute esse post" is a talk about it, unless there is a like to take back.
        if request.isGuess, isDone != request.undoes { return .none }
        return isDone == request.undoes ? .press(item) : .alreadyDone(item)
    }

    /// Whether the item meant may be one that a page read halfway left out: it is read from the top, and below the last item it got
    /// to there is room in sight for another. Only for what other people will read, and not when the page, the place asked for or
    /// the pointer says which one it is.
    func mayBeAnother(_ request: ItemRequest, pointer: Point? = nil) -> Bool {
        guard snapshot.truncated, request.action.publishes, !request.lacksText else { return false }
        switch find(request, pointer: pointer) {
        case let .press(item), let .alreadyDone(item):
            switch request.which {
            case .position, .place(.top): return false
            case .this, .of, .about, .place: break
            }
            if isTheSubject(item, of: request.action) || pointer.map({ item.frame?.contains($0) == true }) == true { return false }
        case .several, .none: break
        }
        guard let area, let last = withLacking(items(for: request.action), for: request.action).last?.frame else { return true }
        return area.maxY - last.maxY > 0.15 * area.size.height
    }

    /// Whether `item`, which a model chose for "o post da Joana", is somebody else's and says nothing of what was said either. "O post da
    /// receita" is one with that word in it, and one that only thanks Joana is not hers. `request`: the words as they were heard or typed.
    func isAnothers(_ item: Item, than said: [String], in request: String?) -> Bool {
        // "Da Débora no Instagram", "da Débora de ontem": what comes after the name is not part of it.
        let owner = said.prefix { !Self.pastTheName.contains($0) }.filter { !Self.days.contains($0) }
        // "O post de hoje" is nobody's.
        if owner.isEmpty || item.isCalled(owner) { return false }
        // The page's own button may stand alone, and the title says first whose page it is.
        if item.holder == nil {
            let page = ItemButtonWords.words(snapshot.windowTitle ?? "").drop { $0.allSatisfy(\.isNumber) }
            if owner.count <= page.count, zip(owner, page).allSatisfy(Self.isSame) { return false }
        }
        // Not the label of the item: it puts the author and the time before the words, and where they begin cannot be told.
        let around = item.holder.flatMap(index(of:)) ?? index(of: item.button.id).flatMap(contentAround)
        let texts = around.map { self.texts(in: $0) } ?? []
        // "O post da receita da Débora" says both what is in it and whose it is.
        return !owner.allSatisfy { word in
            item.isCalled([word]) || item.common.contains(word)
                || item.words.contains(word) && !WrittenName.isName(word, in: texts, request: request)
        }
    }

    private static let pastTheName: Set<String> = ["no", "na", "nos", "nas", "em", "sobre", "com", "in", "on", "at", "about", "with"]
    private static let days: Set<String> = ["hoje", "ontem", "agora", "today", "yesterday", "now"]

    /// The item of `button`, on this reading, for the same action.
    func item(of button: ElementID, for action: ItemRequest.Action) -> Item? {
        guard let index = index(of: button) else { return nil }
        let page = page(for: elements[index])
        return page.items(for: action).first { $0.button.id == button } ?? page.outside(for: action).first { $0.button.id == button }
    }

    /// The button of an item that is at `point`. What was hit there may be the picture or the words inside of it.
    func button(at point: Point, hitting hit: ElementID?, for action: ItemRequest.Action) -> ScreenElement? {
        let buttons = itemsAndThePage(for: action).map(\.button)
        if let hit, let index = index(of: hit) {
            let around = Set([hit] + chain(index).map { elements[$0].id })
            return buttons.first { around.contains($0.id) }
        }
        return buttons.first { $0.frame?.contains(point) == true }
    }

    /// `item` on this reading, by what it is and not by its number, which a new reading gives anew. The list may have moved: what
    /// only took its place says something else.
    func again(_ item: Item, for action: ItemRequest.Action) -> Item? {
        let label = [item.button.label, item.button.title].compactMap { $0 }.joined(separator: " ")
        let ofTheButton = Set(ItemButtonWords.words(label)).subtracting(ItemButtonWords.named(by: item.button))
        let all = page(for: item.button, behindDialogs: true).candidates(for: item, action, behindDialogs: true)
        let now = all.filter { $0.content.goesOn(from: item.content, pressing: ofTheButton) }
        func isCalledTheSame(_ other: Item) -> Bool { other.name == item.name && other.opening == item.opening }
        let same = now.filter(isCalledTheSame)
        if same.count == 1 { return same[0] }
        let unchanged = same.filter { $0.content == item.content }
        if unchanged.count == 1 { return unchanged[0] }
        // Two by the same person, or a label with other words than before: the one in the same place.
        let there = item.button.frame.flatMap { place in
            (same.isEmpty ? now : same).first { other in
                other.button.frame.map { abs($0.center.x - place.center.x) < 12 && abs($0.center.y - place.center.y) < 12 } == true
            }
        }
        // Little may be left of a post of few words. By the same name, one whole text of it tells.
        let alike = all.filter { isCalledTheSame($0) && $0.content.keepsAText(of: item.content, besides: item.opening) }
        return there ?? (alike.count == 1 ? alike[0] : nil)
    }

    /// What to do with the one the person chose when asked which (`ItemQuestion`). `none`: it is not there any more.
    func find(chosen: Item, for request: ItemRequest) -> Found { still(chosen, for: request.action).map { found($0, for: request) } ?? .none }

    /// `item` of an earlier reading, only when it is the very same: another post by the same person is not, nor is what took
    /// its place.
    func still(_ item: Item, for action: ItemRequest.Action) -> Item? {
        let theirs = page(for: item.button).candidates(for: item, action).filter { $0.name == item.name && $0.opening == item.opening }
        func isInPlace(_ other: Item) -> Bool {
            guard let place = item.frame, let now = other.frame else { return false }
            return abs(now.minX - place.minX) < 12 && abs(now.minY - place.minY) < 12
        }
        let same = theirs.filter { $0.content == item.content }
        if same.count == 1 { return same[0] }
        let there = (same.isEmpty ? theirs.filter { $0.content.isLoosely(item.content) } : same).filter(isInPlace)
        return there.count == 1 ? there[0] : nil
    }

    /// Every item that `item` of another reading may be. One in no list may have got a list beside it since, as the page shows whom else to
    /// follow after the press.
    private func candidates(for item: Item, _ action: ItemRequest.Action, behindDialogs: Bool = false) -> [Item] {
        let listed = items(for: action, behindDialogs: behindDialogs)
        let own = outside(for: action, behindDialogs: behindDialogs)
        // Where both have it, as it was read before.
        return item.holder == nil ? Self.joined(own, listed) : Self.joined(listed, own)
    }

    /// `items`, and those of `others` with another button.
    private static func joined(_ items: [Item], _ others: [Item]) -> [Item] {
        items + others.filter { other in !items.contains { $0.button.id == other.button.id } }
    }

    // MARK: - To follow is not to subscribe

    /// This page for `request`, and for whoever pressed `button`, on this reading or on another.
    private func page(for request: ItemRequest) -> ItemButtonFinder { request.action == .follow && !request.subscribes ? whereFollowingIsApart() : self }
    private func page(for button: ScreenElement, behindDialogs: Bool = false) -> ItemButtonFinder {
        ItemButtonWords.onlyFollows(button) ? whereFollowingIsApart(behindDialogs: behindDialogs) : self
    }

    /// Where a button says only "Seguir" or "Seguindo", "Subscribe" and "Inscrever-se" do something else, often paid with no price on them.
    /// They keep their place, and are never what "segue" presses nor what tells who is followed. With no such button, that is how the page
    /// calls following.
    private func whereFollowingIsApart(behindDialogs: Bool = false) -> ItemButtonFinder {
        let buttons = buttons(for: .follow, behindDialogs: behindDialogs), title = ItemButtonWords.words(snapshot.windowTitle ?? "")
        let isApart = buttons.contains { index in
            let element = elements[index]
            guard ItemButtonWords.onlyFollows(element) else { return false }
            // A link may open a list of people ("Following") or go to another site: only "Follow", or with the name in the title.
            if element.role == .link { return readings[index]?.says == .offers && ItemButtonWords.named(by: element).allSatisfy(title.contains) }
            // "Following" is also a tab.
            return element.role != .radio && !ItemButtonWords.followsElsewhere(element)
        }
        guard isApart else { return self }
        var page = self
        for index in buttons where !ItemButtonWords.onlyFollows(elements[index]) && readings[index]?.says != .charges {
            page.readings[index]?.says = readings[index]?.says == .undoes ? .subscribed : .mayCharge
        }
        return page
    }

    // MARK: - Items

    /// The buttons that can be pressed, and are not a field's own.
    private func buttons(for action: ItemRequest.Action, behindDialogs: Bool = false) -> [Int] {
        var buttons = readings.filter { $0.value.action == action }.map(\.key).sorted()
        // What is behind an open dialog is not what the person is looking at.
        if !behindDialogs {
            let inDialog = buttons.filter { chain($0).contains { Self.isDialog(elements[$0]) } }
            if !inDialog.isEmpty { buttons = inDialog }
        }
        // "Responder" beside a field sends what is written in it: it opens nothing, and that text may be a draft.
        if action == .comment { buttons = buttons.filter { !sendsAField($0, among: buttons) } }
        return withoutPaidNeighbors(buttons)
    }

    /// `buttons` without those that charge right beside another one, about the same person: whoever sells also has "Seguir" or
    /// "Seguindo" there, and of two prices one is enough to tell.
    private func withoutPaidNeighbors(_ buttons: [Int]) -> [Int] {
        let paid = buttons.filter(isOfASubscription)
        guard !paid.isEmpty, buttons.count > 1 else { return buttons }
        var kept = buttons.filter { !paid.contains($0) }
        for button in paid {
            let place = declaredItem(of: button)
            let isBeside = kept.contains { other in
                let own = repeatedGroup(of: button, beside: [other])
                // Each with something to read of its own is about somebody else.
                guard declaredItem(of: other) == place, own == nil || repeatedGroup(of: other, beside: [button]) == nil else { return false }
                // So may be one further down than the price, after a name: with no list and no card, only the order of the page tells.
                return place != nil || other < button || readings[button]?.says != .charges || !hasText(after: button, before: other, besides: own)
            }
            if !isBeside { kept.append(button) }
        }
        return kept.sorted()
    }

    private func isOfASubscription(_ button: Int) -> Bool { readings[button].map { [.charges, .mayCharge, .subscribed].contains($0.says) } == true }

    /// `items` and, in the order of the screen, those like them with no such button to press.
    private func withLacking(_ items: [Item], for action: ItemRequest.Action) -> [Item] {
        let own = items.compactMap { $0.holder.flatMap(index(of:)) }
        guard action != .follow, let one = own.first.map({ elements[$0] }) else { return items }
        let taken = Set(own)
        var lacking: Set<Int> = []
        // An article is one of them whatever it holds, as when the page has not loaded its buttons yet.
        for (index, element) in elements.enumerated() where one.subrole == "AXDocumentArticle" && element.subrole == one.subrole {
            if element.depth == one.depth, element.role == one.role, !taken.contains(index) { lacking.insert(index) }
        }
        // A row may be a heading: only with a button of an item in it.
        for (index, element) in elements.enumerated() where one.subrole != "AXDocumentArticle" && Self.pressed.contains(element.role) {
            guard let reading = readings[index] ?? ItemButtonWords.reading(of: element), reading.action != .follow,
                  let holder = declaredItem(of: index), !taken.contains(holder), !lacking.contains(holder) else { continue }
            let other = elements[holder]
            if other.depth == one.depth, other.role == one.role, other.subrole == one.subrole { lacking.insert(holder) }
        }
        guard !lacking.isEmpty else { return items }
        let all = zip(own, items).map { ($0, $1) } + lacking.map { holder in
            var item = item(button: holder, holder: holder, isAlone: false, onlyNames: false)
            item.isLacking = true
            return (holder, item)
        }
        return all.count == items.count + lacking.count ? all.sorted { $0.0 < $1.0 }.map(\.1) : items
    }

    /// Every item with a button for `action`, in the order of the screen.
    ///
    /// `onlyNames` leaves out every word of each item, which only a search needs and which takes most of the time.
    func items(for action: ItemRequest.Action, behindDialogs: Bool = false, onlyNames: Bool = false) -> [Item] {
        let buttons = buttons(for: action, behindDialogs: behindDialogs)
        guard !buttons.isEmpty else { return [] }

        let declared = Dictionary(uniqueKeysWithValues: buttons.map { ($0, declaredItem(of: $0)) })
        var byHolder: [Int: [Int]] = [:], items: [Item] = [], loose: [Int] = []
        for button in buttons {
            let own = declared[button] ?? nil
            let rivals = buttons.filter { $0 != button && (declared[$0] ?? nil) == own }
            let holder = rivals.isEmpty ? own : repeatedGroup(of: button, beside: rivals) ?? own
            guard let holder else {
                // Beside each other with nothing around: whose each one is cannot be told.
                if buttons.count == 1 { items.append(item(button: button, holder: contentAround(button), isAlone: true, onlyNames: onlyNames)) }
                if buttons.count > 1 { loose.append(button) }
                continue
            }
            byHolder[holder, default: []].append(button)
        }
        for (holder, own) in byHolder {
            // "Descurtir" beside "Curtir" is the thumb down.
            let offered = own.filter { readings[$0]?.says != .undoes }
            let one = own.count == 1 ? own[0] : offered.count == 1 ? offered[0] : nil
            guard let one else { continue }
            items.append(item(button: one, holder: holder, isAlone: false, onlyNames: onlyNames))
        }
        // Beside one that charges they take their place all the same: the only other one there may be of somebody else.
        if !items.isEmpty, !onlyNames, declared.values.allSatisfy({ $0 == nil }), buttons.contains(where: { readings[$0]?.says == .charges }) {
            items += loose.map { item(button: $0, holder: contentAround($0), isAlone: true, onlyNames: onlyNames) }
        }
        let order = Dictionary(uniqueKeysWithValues: buttons.enumerated().map { (elements[$1].id, $0) })
        return items.sorted { order[$0.button.id, default: 0] < order[$1.button.id, default: 0] }
    }

    /// Those in no item while others are in one: the page's own button beside its comments, or beside whom else to follow.
    private func outside(for action: ItemRequest.Action, behindDialogs: Bool = false) -> [Item] {
        let buttons = buttons(for: action, behindDialogs: behindDialogs)
        guard buttons.count > 1 else { return [] }
        let loose = buttons.filter { declaredItem(of: $0) == nil }
        guard loose.count < buttons.count else { return [] }
        return loose.map { item(button: $0, holder: contentAround($0), isAlone: true, onlyNames: false) }
    }

    private func itemsAndThePage(for action: ItemRequest.Action) -> [Item] { items(for: action) + outside(for: action) }

    /// The nearest thing around `button` that says it is an item and has something to read besides its buttons.
    private func declaredItem(of button: Int) -> Int? {
        chain(button).prefix { elements[$0].rawRole != "AXWebArea" }.first { holder in
            let element = elements[holder]
            let isItem = element.subrole == "AXDocumentArticle" || element.role == .row
                || holders[holder].map { elements[$0].rawRole == "AXList" && [.group, .other].contains(element.role) } == true
            return isItem && hasText(holder)
        }
    }

    /// The largest group that holds `button` and none of `rivals`, when it has something to read.
    private func repeatedGroup(of button: Int, beside rivals: [Int]) -> Int? {
        let around = Set(rivals.flatMap { [$0] + chain($0) })
        return chain(button).prefix { !around.contains($0) }.last.flatMap { hasText($0) ? $0 : nil }
    }

    /// Whether the nearest things around `button`, up to its item or another button like it, hold a field to write in.
    private func sendsAField(_ button: Int, among buttons: [Int]) -> Bool {
        let own = declaredItem(of: button)
        for holder in chain(button).prefix(5) {
            guard elements[holder].rawRole != "AXWebArea", holder != own || Self.isDialog(elements[holder]) else { return false }
            let inside = descendants(of: holder)
            if inside.contains(where: { elements[$0].isEnabled && ItemFlow.isWritten(in: elements[$0]) }) { return true }
            if inside.contains(where: { $0 != button && buttons.contains($0) }) { return false }
        }
        return false
    }

    private func descendants(of holder: Int) -> [Int] {
        var all: [Int] = [], stack = children[holder]
        while let next = stack.popLast(), all.count < 400 {
            all.append(next)
            stack.append(contentsOf: children[next])
        }
        return all
    }

    private func contentAround(_ button: Int) -> Int? {
        chain(button).prefix { elements[$0].rawRole != "AXWebArea" }.first(where: hasText)
    }

    private func item(button: Int, holder: Int?, isAlone: Bool, onlyNames: Bool) -> Item {
        let element = elements[button], reading = readings[button]
        let texts = holder.map { self.texts(in: $0, upTo: onlyNames ? 8 : .max) } ?? []
        let own = holder.flatMap { index in [elements[index].label, elements[index].title].compactMap { $0 }.first { !$0.isEmpty } }
        let named = ItemButtonWords.named(by: element)
        let (title, isPerson) = Self.title(own: own, texts: texts)
        // After the verb of one that charges comes the price.
        let name = title.isEmpty && reading?.says != .charges ? named.joined(separator: " ") : title
        let isPressed: Bool? = switch element.value?.lowercased() {
        case "1", "true": true
        case "0", "false": false
        default: element.isSelected ? true : nil
        }
        let isDone: Bool? = switch reading?.says {
        case .undoes: true
        case .names: isPressed
        case .offers: isPressed ?? false
        case .charges, .mayCharge: false
        case .subscribed, nil: nil
        }
        let owner = reading?.action == .follow ? owner(called: named) : []
        return Item(
            holder: isAlone ? nil : holder.map { elements[$0].id }, button: element, isDone: isDone,
            name: PrivacyRedactor().redactText(name).text, isPerson: isPerson || reading?.action == .follow,
            opening: ItemButtonWords.words(title) + named + owner, words: onlyNames ? [] : ItemButtonWords.words(([own ?? ""] + texts).joined(separator: " ")) + named,
            frame: holder.flatMap { elements[$0].frame } ?? element.frame,
            handle: Self.handle(in: own), common: onlyNames ? [] : Self.common(in: [own ?? ""] + texts),
            content: onlyNames ? ItemContent() : ItemContent(label: own, texts: texts), charges: isOfASubscription(button))
    }

    private static func handle(in own: String?) -> [String] {
        guard let own, let at = own.firstIndex(of: "@") else { return [] }
        return ItemButtonWords.words(String(own[own.index(after: at)...].prefix { !$0.isWhitespace }))
    }

    /// "@joana" names somebody in small letters, too.
    private static func common(in texts: [String]) -> Set<String> {
        Set(texts.flatMap { $0.split { !$0.isLetter && !$0.isNumber && $0 != "@" } }.filter { $0.first?.isUppercase == false && !$0.contains("@") }
            .flatMap { ItemButtonWords.words(String($0)) })
    }

    private func hasText(_ holder: Int) -> Bool { !texts(in: holder, upTo: 1).isEmpty }

    /// Whether something to read comes after `button` and before `other`, in no control and not in `own`.
    private func hasText(after button: Int, before other: Int, besides own: Int?) -> Bool {
        ((button + 1)..<other).contains { index in
            let element = elements[index]
            guard readings[index] == nil, element.role == .link || element.role != .group && !Self.pressed.contains(element.role),
                  [element.label, element.title, element.role == .staticText ? element.value : nil].contains(where: { $0?.contains(where: \.isLetter) == true })
            else { return false }
            return !chain(index).contains { $0 == own || Self.pressed.contains(elements[$0].role) && elements[$0].role != .link || readings[$0] != nil }
        }
    }

    /// What is written in `holder`, but for its controls: links count, being often the author or the title.
    private func texts(in holder: Int, upTo most: Int = .max) -> [String] {
        var texts: [String] = [], stack = Array(children[holder].reversed()), left = 400
        while let next = stack.popLast(), left > 0, texts.count < most {
            left -= 1
            let element = elements[next]
            if Self.pressed.contains(element.role), element.role != .link { continue }
            let said = [element.label, element.title, element.role == .staticText ? element.value : nil].compactMap { $0 }
                .first { $0.contains(where: \.isLetter) }
            // A link that is one of the item's buttons says nothing of what the item is.
            if let said, readings[next] == nil, element.role != .group { texts.append(said) }
            stack.append(contentsOf: children[next].reversed())
        }
        return texts
    }

    /// Whose the item is or what it is called: what comes before the "@" of an author, or else the first text in it.
    private static func title(own: String?, texts: [String]) -> (String, isPerson: Bool) {
        if let own, let at = own.firstIndex(of: "@"), own[..<at].contains(where: \.isLetter) {
            var name = String(own[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
            for badge in ["Conta verificada", "Verified account", "Verificado", "Verificada", "Verified"] where name.count > badge.count {
                if name.lowercased().hasSuffix(badge.lowercased()) { name = String(name.dropLast(badge.count)) }
            }
            name = name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if (1...8).contains(ItemButtonWords.words(name).count) { return (name, true) }
        }
        let first = texts.first { ItemButtonWords.words($0).contains { $0.count > 2 && $0.contains(where: \.isLetter) } } ?? own ?? ""
        return (String(first.split(whereSeparator: \.isWhitespace).prefix(10).joined(separator: " ").prefix(60)), false)
    }

    // MARK: - Which one

    /// The one the person is looking at: the one the page is about, the only one whole in sight, the one under the pointer,
    /// or the one in the middle.
    private func this(among items: [Item], request: ItemRequest, pointer: Point?) -> [Item] {
        var items = items
        if request.thing == .comment {
            items.removeAll { isTheSubject($0, of: request.action) }
        } else {
            // In the page of a person all are by who the title names: the page is about none of them.
            let outside = outside(for: request.action)
            if let subject = Self.only(Self.joined(items, outside).filter { isTheSubject($0, of: request.action) }) { return [subject] }
            // The page has a button of its own, and nothing says that it is not the one meant.
            if !outside.isEmpty { return [] }
            if isBesideTheSubject(items, of: request.action) { return [] }
        }
        // "O post", and nobody pointed at any: the one that takes up the screen.
        if request.isUnpointed, request.action == .like || request.action == .save, items.allSatisfy({ !$0.charges }), let chief = chief(among: items) { return chief }
        // Even the only one read has to be in sight, as beside others. The page's own button is about all of it, however far down it is.
        if items.count == 1, items[0].holder != nil || snapshot.truncated, let area, partInSight(of: items[0], area) <= 0.15 { return [] }
        if items.count == 1 { return items }
        let free = items.filter { !$0.charges }
        // What a page also sells has a place of its own on it, which may be under the pointer. The title says who the page is about, and
        // "Seguindo" in another place may be of anybody.
        if free.count < items.count {
            if let own = Self.only(items.filter(isNamedInTheTitle)) { return [own] }
            if free.count == 1, free[0].isDone == true, isOfOneAccount(items) { return free }
        }
        guard let area else { return items }
        let places = ListInSight(items.map(\.button), in: snapshot)?.places
        let shown = items.enumerated().compactMap { index, item -> (item: Item, part: Double)? in
            var part = partInSight(of: item, area)
            if case .hidden? = places?[index], part > 0.99 { part = 0.9 }
            return part > 0.15 ? (item, part) : nil
        }
        guard shown.count > 1 else { return shown.map(\.item) }
        let whole = shown.filter { $0.part > 0.99 }
        if whole.count == 1 { return [whole[0].item] }
        if let pointer, area.contains(pointer) {
            let under = shown.filter { $0.item.frame?.contains(pointer) == true }.min { Self.size($0.item) < Self.size($1.item) }
            if let under { return [under.item] }
        }
        // Being in the middle is a guess, and what other people will read is not sent on a guess.
        let near = shown.sorted { distance($0.item, to: area.center) < distance($1.item, to: area.center) }
        guard !request.action.publishes, free.count == items.count, isClearlyNearest(near.map(\.item), area: area) else { return near.map(\.item) }
        return [near[0].item]
    }

    /// The one that takes up most of the page, what is near the middle counting for more, as it does for who looks at it. Of a strip at the
    /// edge nobody says "o post". Two that take up as much are both returned: that is a question. Nil with fewer than two in sight.
    private func chief(among items: [Item]) -> [Item]? {
        guard let area, area.size.height > 0 else { return nil }
        let shown = shown(items, area)
        guard shown.count > 1 else { return shown.isEmpty ? nil : shown }
        let ranked = shown.map { item in (item, item.frame.map { weight(of: $0, area) } ?? 0) }.sorted { $0.1 > $1.1 }
        return ranked[0].1 - ranked[1].1 > Self.evenly * area.size.height ? [ranked[0].0] : ranked.prefix { ranked[0].1 - $0.1 <= Self.evenly * area.size.height }.map(\.0)
    }

    /// How much of the height of `area` is taken up: a point of it is worth 1 in the middle and a quarter of that at the edges.
    private func weight(of frame: Rect, _ area: Rect) -> Double {
        guard let seen = frame.intersection(area) else { return 0 }
        let half = area.size.height / 2
        /// The sum of it from the middle down to `distance`.
        func sum(_ distance: Double) -> Double { distance - 0.75 * distance * abs(distance) / (2 * half) }
        return sum(seen.maxY - area.center.y) - sum(seen.minY - area.center.y)
    }
    private static let evenly = 0.03

    /// Those the person sees: a strip at the edge of the page is not one of them.
    private func shown(_ items: [Item], _ area: Rect) -> [Item] {
        items.filter { item in
            guard item.frame != nil else { return true }
            return partInSight(of: item, area) > Self.strip
        }
    }
    private static let strip = 0.15

    /// "Essa foto", "o vídeo de cima": of the items, those with one in them. When the page tells of none, a photo may be in any. A video is
    /// only what the page is about, or has its own button for: what repeats with none in it may be what people wrote under one.
    private func withWhatWasNamed(_ items: [Item], for request: ItemRequest) -> [Item] {
        guard request.action != .follow, [.photo, .video].contains(request.thing) else { return items }
        let own = items.filter { item in
            guard let holder = item.holder.flatMap(index(of:)) else { return false }
            let inside = descendants(of: holder).map { elements[$0] }
            // An avatar is a picture, too.
            return request.thing == .video ? !VideosOnScreen.surfaces(among: inside).isEmpty
                : inside.contains { $0.role == .image && ($0.frame?.size.width ?? 0) >= 120 && ($0.frame?.size.height ?? 0) >= 90 }
        }
        guard own.isEmpty else { return own }
        return request.thing == .video ? items.filter { $0.holder == nil || isTheSubject($0, of: request.action) } : items
    }

    /// "O vídeo da Ana": of hers, the one with a video. When none tells of one, a post may still have it. What is not even a post may be what
    /// she wrote under her own video.
    private func withItsVideo(_ named: [Item], for request: ItemRequest) -> [Item] {
        guard request.thing == .video else { return named }
        let sure = withWhatWasNamed(named, for: request)
        return sure.isEmpty ? named.filter { $0.holder.flatMap(index(of:)).map { elements[$0].subrole == "AXDocumentArticle" } == true } : sure
    }

    /// Whether the page itself calls it a comment, in its name or on its buttons: "Comment by Ana", "Marcar este comentário como “Gostei”".
    private func isAComment(_ item: Item) -> Bool {
        let holder = item.holder.flatMap(index(of:)).map { elements[$0] }
        let name = [holder?.label, holder?.title].compactMap { $0 }.first { !$0.isEmpty }.map(ItemButtonWords.words) ?? []
        if let first = name.first, Self.commented.contains(first), name.count == 1 || ["de", "do", "da", "by", "from"].contains(name[1]) { return true }
        return ([item.button] + inside(of: item).filter { Self.pressed.contains($0.role) }).contains { button in
            [button.label, button.title].compactMap { $0 }.map(ItemButtonWords.words).contains { words in
                zip(words, words.dropFirst()).contains { ["este", "esse", "this"].contains($0) && Self.commented.contains($1) }
            }
        }
    }
    private static let commented: Set<String> = ["comentario", "comment"]

    /// From 0 to 1. One taller than the page is all in sight when it fills it.
    private func partInSight(of item: Item, _ area: Rect) -> Double {
        guard let frame = item.frame, let seen = frame.intersection(area), frame.size.height > 0 else { return 0 }
        return seen.size.height / min(frame.size.height, area.size.height)
    }

    private func isClearlyNearest(_ items: [Item], area: Rect) -> Bool {
        // The middle of the page on the edge of two items is in neither.
        distance(items[1], to: area.center) - distance(items[0], to: area.center) > 0.06 * area.size.height
    }

    /// Zero inside of it.
    private func distance(_ item: Item, to point: Point) -> Double {
        guard let frame = item.frame else { return .greatestFiniteMagnitude }
        let x = max(frame.minX - point.x, point.x - frame.maxX, 0), y = max(frame.minY - point.y, point.y - frame.maxY, 0)
        return (x * x + y * y).squareRoot()
    }

    private static func size(_ item: Item) -> Double { item.frame.map { $0.size.width * $0.size.height } ?? .greatestFiniteMagnitude }

    /// Whether the page is about this item: its title goes on with the item's own words, past the name of who wrote it.
    private func isTheSubject(_ item: Item, of action: ItemRequest.Action) -> Bool {
        let title = ItemButtonWords.words(snapshot.windowTitle ?? "")
        guard !title.isEmpty else { return false }
        if action == .follow {
            let named = ItemButtonWords.named(by: item.button)
            return !named.isEmpty && named.allSatisfy(title.contains)
        }
        let run = 4
        guard title.count >= run, item.words.count >= run else { return false }
        let runs = Set((0...(title.count - run)).map { Array(title[$0..<($0 + run)]) })
        return (0...(item.words.count - run)).contains { start in
            let words = Array(item.words[start..<(start + run)])
            return runs.contains(words) && !words.allSatisfy { item.opening.contains($0) || item.handle.contains($0) }
        } || !item.isPerson && item.opening.count >= run && runs.contains(Array(item.opening.prefix(run)))
    }

    /// Whether what the page is about is written outside of all the items: under a video, the buttons that repeat are those of
    /// its comments, and "comenta nesse vídeo" answers none of them.
    private func isBesideTheSubject(_ items: [Item], of action: ItemRequest.Action) -> Bool {
        guard action != .follow, items.contains(where: { item in
            item.holder.flatMap(index(of:)).map { action.publishes || elements[$0].subrole != "AXDocumentArticle" } == true
        }) else { return false }
        let title = ItemButtonWords.words(snapshot.windowTitle ?? "").joined(separator: " ")
        let holders = Set(items.compactMap(\.holder))
        return elements.indices.contains { index in
            guard [.staticText, .other].contains(elements[index].role), elements[index].rawRole != "AXWebArea" else { return false }
            let words = ItemButtonWords.words(elements[index].label ?? elements[index].title ?? elements[index].value ?? "")
            return words.count >= 3 && title.contains(words.joined(separator: " "))
                && !chain(index).contains { holders.contains(elements[$0].id) }
        }
    }

    /// Whoever `words` call, to follow them. The page's own button comes first when they are all of the name of who it is about: another
    /// one by that name may be in the list beside it.
    private func whoIsCalled(_ words: [String], among items: [Item]) -> [Item] {
        let own = outside(for: .follow)
        guard !own.isEmpty else { return named(words, among: items, byOpening: true, for: .follow) }
        let all = Self.joined(items, own).sorted { index(of: $0.button.id) ?? 0 < index(of: $1.button.id) ?? 0 }
        let owner = Self.only(all.filter { item in own.contains { $0.button.id == item.button.id } && isWhole(words, of: item) })
        return owner.map { [$0] } ?? named(words, among: all, byOpening: true, for: .follow)
    }

    /// Whether `words` are a name of whom `item` follows from the first to the last, and not a part others may share.
    private func isWhole(_ words: [String], of item: Item) -> Bool {
        let account = ItemButtonWords.named(by: item.button)
        return [ItemButtonWords.words(item.name), account, owner(called: account), item.handle].contains { name in
            !words.isEmpty && name.filter { !Self.joining.contains($0) } == words
        }
    }
    private static let joining: Set<String> = ["o", "a", "os", "as", "do", "da", "de", "dos", "das", "the", "of"]

    /// The name the title of the page writes before the account of who it is about: "Ana Luz (@analuz) / Mural".
    private func owner(called account: [String]) -> [String] {
        let title = ItemButtonWords.words(snapshot.windowTitle ?? "")
        guard !account.isEmpty, let place = title.indices.first(where: { title[$0...].starts(with: account) }) else { return [] }
        return title[..<place].filter { $0.contains(where: \.isLetter) }
    }

    /// Whether the title of the page has the whole name of whom `item` is about.
    private func isNamedInTheTitle(_ item: Item) -> Bool {
        let name = ItemButtonWords.words(item.name), title = ItemButtonWords.words(snapshot.windowTitle ?? "")
        return !name.isEmpty && name.allSatisfy(title.contains)
    }

    /// The only one of `items`, or the only one of them that charges nothing.
    private static func only(_ items: [Item]) -> Item? {
        let free = items.filter { !$0.charges }, kept = free.isEmpty ? items : free
        return kept.count == 1 ? kept[0] : nil
    }

    /// The items with all of `words`: whose they are first, then what they say.
    private func named(_ words: [String], among items: [Item], byOpening: Bool, for action: ItemRequest.Action) -> [Item] {
        func has(_ said: [String]) -> Bool { !words.isEmpty && words.allSatisfy(said.contains) }
        var fitting = byOpening ? items.filter { has($0.opening) } : []
        // The very word, in the name of the account, before a name that only sounds like it.
        if fitting.isEmpty, byOpening { fitting = items.filter { has($0.handle) } }
        // Nobody by that name: whoever's sounds the same, since what was heard does not say how it is spelled.
        if fitting.isEmpty, byOpening { fitting = items.filter { Self.sounds(words, like: $0) } }
        if fitting.isEmpty {
            fitting = items.filter { item in
                // "O post da Débora" is not the one that thanks Débora or quotes her; "o post do foguete" is about a rocket.
                has(item.words) && (!byOpening || !(item.isPerson || action.publishes) || words.allSatisfy(item.common.contains))
            }
        }
        guard fitting.count > 1, let area else { return fitting }
        // Two by the same person: the one in sight, when only one is.
        let shown = fitting.filter { item in
            guard let frame = item.frame, let seen = frame.intersection(area) else { return false }
            return seen.size.height > 0.5 * frame.size.height
        }
        return shown.count == 1 ? shown : fitting
    }

    /// Whether `words` are the name of who wrote `item`, said and not spelled.
    static func sounds(_ words: [String], like item: Item) -> Bool {
        guard !words.isEmpty else { return false }
        if item.isPerson { return words.allSatisfy { word in item.opening.contains { isSame(word, $0) } } }
        // The first text may be the post itself, which thanks or quotes somebody: a name only when it opens it.
        return words.count <= item.opening.count && zip(words, item.opening).allSatisfy(isSame)
    }

    private static func isSame(_ said: String, _ written: String) -> Bool { said == written || AppNameMatcher.isSamePersonName(said, written) }

    /// By place, among those the person can see. "O último" of a list that goes on is not known.
    private func placed(_ position: Int, among items: [Item]) -> [Item] {
        guard position == ItemRequest.last || position > 0 else { return [] }
        if position == ItemRequest.last {
            guard !snapshot.truncated, let last = items.last else { return [] }
            // Of a list that goes on, the last one in sight.
            if let area, items.contains(where: { $0.frame != nil }) { return Array(shown(items, area).suffix(1)) }
            return snapshot.offscreenLeftOut == true ? [] : [last]
        }
        let shown = items.filter { item in
            guard let area, let frame = item.frame else { return true }
            return frame.center.y >= area.minY
        }
        return shown.count >= position ? [shown[position - 1]] : []
    }

    /// "De cima", "do meio", "de baixo", "o outro", among those in sight and from the top down. With one filling the page, the strips at
    /// its edges are the ones above and below. More than one fits when the words do not tell: "o do meio" of two, "o outro" of three.
    private func placed(_ place: ItemRequest.Place, among items: [Item], request: ItemRequest, pointer: Point?) -> [Item] {
        guard let area else { return [] }
        var shown = Self.fromTheTop(shown(items, area))
        if shown.count < 2 { shown = inSight(items) }
        guard place != .bottom && place != .middle || !isCutShort(items) else { return [] }
        switch place {
        case .top: return Array(shown.prefix(1))
        case .bottom: return Array(shown.suffix(1))
        case .middle: return shown.count % 2 == 1 ? [shown[shown.count / 2]] : shown
        case .other:
            // The one just done is not the other. With none done, it is the one in front that is not.
            let left = shown.filter { $0.isDone != !request.undoes }
            guard left.count == shown.count, shown.count > 1 else { return left }
            var front = request
            front.isUnpointed = pointer == nil
            guard let own = Self.only(this(among: shown, request: front, pointer: pointer)) else { return shown }
            return shown.filter { $0.button.id != own.button.id }
        }
    }

    /// Every one of which something shows, from the top down.
    private func inSight(_ items: [Item]) -> [Item] {
        guard let area else { return items }
        return Self.fromTheTop(items.filter { ($0.frame?.intersection(area)?.size.height ?? 0) >= 24 })
    }

    func inSight(for action: ItemRequest.Action) -> [Item] { inSight(items(for: action)) }

    private static func fromTheTop(_ items: [Item]) -> [Item] {
        items.enumerated().sorted { one, other in
            guard let first = one.element.frame, let second = other.element.frame, abs(first.minY - second.minY) > 12 else { return one.offset < other.offset }
            return first.minY < second.minY
        }.map(\.element)
    }

    /// Whether the page was read halfway and there is room in sight for one more below the last of `items`.
    private func isCutShort(_ items: [Item]) -> Bool {
        guard snapshot.truncated, let area else { return snapshot.truncated }
        guard let last = items.compactMap(\.frame?.maxY).max() else { return true }
        return area.maxY - last > 0.15 * area.size.height
    }

    /// Whether `request` counts from the end of a page that was read halfway: it is read again before anything is pressed.
    func needsTheRest(of request: ItemRequest) -> Bool {
        switch request.which {
        case .position(ItemRequest.last), .place(.bottom), .place(.middle), .place(.other): isCutShort(withLacking(items(for: request.action), for: request.action))
        case .this, .of, .about, .position, .place: false
        }
    }

    // MARK: - The prompt

    /// For each button that has others with the same action on the screen, how its item starts: the lines the model reads
    /// are otherwise the same.
    func owners() -> [ElementID: String] {
        var owners: [ElementID: String] = [:]
        for action in ItemRequest.Action.allCases {
            let items = items(for: action, onlyNames: true)
            guard items.count > 1 else { continue }
            for item in items where !item.name.isEmpty { owners[item.button.id] = item.name }
        }
        return owners
    }

    // MARK: - The tree

    private func index(of id: ElementID) -> Int? { elements.firstIndex { $0.id == id } }

    func isInDialog(_ id: ElementID) -> Bool {
        index(of: id).map { chain($0).contains { Self.isDialog(elements[$0]) } } ?? false
    }

    func holds(_ holder: ElementID, _ id: ElementID) -> Bool {
        index(of: id).map { chain($0).contains { elements[$0].id == holder } } ?? false
    }

    /// What is in each thing around `id`, from the nearest to the dialog it is in or to `item`; none when it is in neither.
    func groups(around id: ElementID, upTo item: ElementID?) -> [[ScreenElement]] {
        guard let index = index(of: id) else { return [] }
        let around = chain(index)
        guard let last = around.firstIndex(where: { Self.isDialog(elements[$0]) || elements[$0].id == item }) else { return [] }
        return around[...last].map { holder in descendants(of: holder).map { elements[$0] } }
    }

    private func chain(_ index: Int) -> [Int] { Self.chain(from: index, holders) }

    static func holders(of elements: [ScreenElement]) -> [Int?] {
        let indexes = Dictionary(elements.indices.map { (elements[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        var open: [Int] = []
        return elements.indices.map { index in
            while let last = open.last, elements[last].depth >= elements[index].depth { open.removeLast() }
            defer { open.append(index) }
            let holder = elements[index].parent.flatMap { indexes[$0] } ?? (elements[index].depth > 0 ? open.last : nil)
            // A tree that names itself as its own parent is no tree.
            return holder == index ? nil : holder
        }
    }

    static func chain(from index: Int, _ holders: [Int?]) -> [Int] {
        var chain: [Int] = [], next = holders[index]
        while let holder = next, chain.count < 64 {
            chain.append(holder)
            next = holders[holder]
        }
        return chain
    }

    /// The part of the page inside what scrolls and the window: some browsers give the page its whole length.
    static func visibleArea(_ elements: [ScreenElement], _ holders: [Int?]) -> Rect? {
        guard let page = elements.firstIndex(where: { $0.rawRole == "AXWebArea" }) else {
            return elements.first { $0.rawRole == "AXWindow" }?.frame
        }
        guard var area = elements[page].frame else { return nil }
        for holder in chain(from: page, holders) where ["AXScrollArea", "AXWindow"].contains(elements[holder].rawRole) {
            guard let frame = elements[holder].frame, frame.size.width > 0, frame.size.height > 0 else { continue }
            guard let shown = area.intersection(frame) else { return nil }
            area = shown
        }
        return area
    }

    static func isDialog(_ element: ScreenElement) -> Bool {
        ["AXSheet", "AXPopover"].contains(element.rawRole)
            || ["AXDialog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(element.subrole ?? "")
    }

    /// A menu's own items are never taken for the button that opens it.
    static let pressed: Set<ElementRole> = [.button, .checkbox, .popUpButton, .radio, .link]
}
