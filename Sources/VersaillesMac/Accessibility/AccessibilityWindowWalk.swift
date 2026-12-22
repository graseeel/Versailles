import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Reads the elements of one window, depth first, and hands them out in the order of the tree.
///
/// The window is walked element by element, as any application answers. A web page is not: when it answers a search
/// (`WebPageSearch`), what it shows is asked for in one request, so a long page no longer uses up the time before the
/// part the person is looking at. The rest of the page comes after everything else, while there is time
/// (`offscreenDeadline`). The result is the same tree, less what was left out.
///
/// A reading that wants everything, seen or not, looks for hidden texts (`PageInstructionScanning`): it asks for the whole
/// page, its texts first, and does not put the hierarchy back together. The order is still the page's.
struct AccessibilityWindowWalk {
    struct Entry {
        var handle: AXUIElement
        var draft: AccessibilityDraftElement
        /// Index of the parent in `entries`, always smaller than the entry's own.
        var parent: Int?
        /// Place in the page among the elements of the same parent; the order of reading settles a tie.
        var place = 0
    }

    private struct Page {
        var root: Int
        var visible: Set<AccessibilityHandle>
    }

    let query: AccessibilityQuery
    let attributes: AXAttributeReader
    let maximumNodes: Int
    /// From the start of the reading: what is outside the visible part of a page, or in it past `maxElements`, is read
    /// only until then.
    static let offscreenDeadline: UInt64 = 100_000_000

    private(set) var entries: [Entry] = []
    private(set) var pageFingerprint: UInt64?
    private(set) var report = AccessibilityReadingReport()
    /// Something in the window, or in what a page shows, was not read.
    private(set) var truncated = false
    /// Something of a page, outside what it shows, was not read.
    private(set) var offscreenLeftOut = false
    private var known: [AccessibilityHandle: Int] = [:]
    private var pages: [Page] = []
    private var matching = 0
    private var metPage = false
    private var searchIsMissing = false
    /// The parents of the elements read from pages, whether they were read or not.
    private var holders: Set<AccessibilityHandle> = []
    /// Elements the walk may gather; raised once a page answers what it shows.
    private var elementLimit: Int

    init(query: AccessibilityQuery, attributes: AXAttributeReader, maximumNodes: Int) {
        self.query = query
        self.attributes = attributes
        self.maximumNodes = maximumNodes
        elementLimit = max(0, query.maxElements)
    }

    /// Everything is asked for, to look for hidden texts.
    private var wantsHidden: Bool { query.includeOffscreen }

    private var isOutOfTime: Bool { attributes.timeBudget?.isExhausted() ?? false }

    // MARK: The window

    mutating func read(from root: AXUIElement) {
        var stack: [(element: AXUIElement, parent: Int?)] = [(root, nil)]
        while let item = stack.popLast() {
            if isOutOfTime { return cut(.time) }
            if report.nodes >= maximumNodes { return cut(.limit) }
            report.nodes += 1
            var read = attributes.draftRead(
                element: item.element, id: ElementID(rawValue: ""), parent: nil,
                depth: item.parent.map { entries[$0].draft.depth + 1 } ?? 0,
                actionPolicy: AccessibilityActionReadPolicy(for: query)
            )
            if query.record != .nothing { attributes.addSliderRange(to: &read.draft, of: item.element) }
            let index = append(item.element, read.draft, parent: item.parent)
            if read.incomplete { return cut(.time) }

            // One more request, on the first page of the window only: the ones inside it are its frames.
            let isPage = read.draft.rawRole == "AXWebArea"
            if isPage, !metPage {
                metPage = true
                pageFingerprint = attributes.url(item.element, "AXURL").map(PageAddress.fingerprint)
            }
            if matching >= elementLimit { return cut(.limit) }
            guard read.draft.depth < query.maxDepth else { continue }
            if isOutOfTime { return cut(.time) }
            if isPage, readVisible(of: index) {
                if truncated { return }
                continue
            }
            let children: [AXUIElement]
            if let batched = read.batchedChildren {
                children = batched
            } else {
                children = attributes.children(of: item.element)
                if isOutOfTime { return cut(.time) }
            }
            for child in children.reversed() { stack.append((child, index)) }
        }
        readOffscreen()
    }

    private mutating func cut(_ reason: AccessibilityReadingReport.Reason) {
        truncated = true
        report.reason = reason
    }

    @discardableResult
    private mutating func append(_ handle: AXUIElement, _ draft: AccessibilityDraftElement, parent: Int?) -> Int {
        entries.append(Entry(handle: handle, draft: draft, parent: parent))
        known[AccessibilityHandle(handle)] = entries.count - 1
        if AccessibilityTreePruner.includes(draft, in: query) { matching += 1 }
        return entries.count - 1
    }

    // MARK: A page

    /// Reads what the page at `root` shows, or all of it (`wantsHidden`). False when it does not answer the search: its
    /// tree is walked, as before.
    private mutating func readVisible(of root: Int) -> Bool {
        guard !searchIsMissing else { return false }
        let limit = maximumNodes - report.nodes
        // The controls of a page and its links: a "next" is often a link drawn as a button.
        // For hidden texts, the texts and then whatever else may hold one: a name, a description, a placeholder.
        let kinds: [WebPageSearch.Kind] = query.controlsOnly ? [.controls, .links] : wantsHidden ? [.everything, .texts] : [.everything]
        var answer: (found: [AXUIElement]?, error: AXError) = ([], .success)
        var inOrder: [AXUIElement] = []
        for kind in kinds {
            let next = attributes.search(
                entries[root].handle, WebPageSearch(kind: kind, visibleOnly: !wantsHidden, limit: limit))
            if kind == .everything { inOrder = next.found ?? [] }
            guard let more = next.found else {
                // A page that answers the first question and not this one still has its first answer.
                if !wantsHidden || inOrder.isEmpty { answer = next }
                break
            }
            answer.found = kind == .texts ? more + (answer.found ?? []) : (answer.found ?? []) + more
        }
        guard let found = answer.found, !found.isEmpty else {
            let isMissing = [.parameterizedAttributeUnsupported, .attributeUnsupported, .notImplemented].contains(answer.error)
            // The frames of a page answer as the page does.
            if isMissing { searchIsMissing = true }
            if report.path == .tree {
                report.reason = isMissing ? .noSearch : answer.found == nil ? .searchFailed : .searchEmpty
            }
            return false
        }
        report.path = query.controlsOnly ? .controls : .search
        report.reason = nil
        let before = entries.count
        let isWhole = read(found, under: root)
        if wantsHidden {
            sort(pageAt: root, by: inOrder.map(AccessibilityHandle.init))
        } else {
            report.visible += entries.count - before
        }
        if isWhole, found.count >= limit { cut(.limit) }
        if query.controlsOnly { offscreenLeftOut = true }
        guard !truncated, !query.controlsOnly else { return true }
        if !wantsHidden { pages.append(Page(root: root, visible: Set(found.map(AccessibilityHandle.init)))) }
        readFrames(from: before)
        return true
    }

    /// Elements read between two looks at the time.
    private static let batch = 64

    /// Reads `found` in its order. False when it was cut.
    private mutating func read(_ found: [AXUIElement], under root: Int, isOffscreen: Bool = false) -> Bool {
        // The answers of two searches hold some elements twice.
        var asked: Set<AccessibilityHandle> = []
        let wanted = found.filter { known[AccessibilityHandle($0)] == nil && asked.insert(AccessibilityHandle($0)).inserted }
        let policy = AccessibilityActionReadPolicy(for: query)
        for start in stride(from: 0, to: wanted.count, by: Self.batch) {
            if isOffscreen, isPastOffscreenDeadline { return false }
            if isOutOfTime { return stop(.time, isOffscreen) }
            if matching >= max(0, query.maxElements) {
                guard !isOffscreen, matching < query.maxShownInPage ?? 0, !isPastOffscreenDeadline else {
                    return stop(.limit, isOffscreen)
                }
            }
            let handles = Array(wanted[start ..< min(start + Self.batch, wanted.count)])
            let answers = attributes.pageElements(handles, actions: policy) { [known, entries] parent in
                known[AccessibilityHandle(parent)].map { entries[$0].draft.actions.contains("AXPress") } ?? false
            }
            for (handle, answer) in zip(handles, answers) where known[AccessibilityHandle(handle)] == nil {
                if report.nodes >= maximumNodes { return stop(.limit, isOffscreen) }
                switch answer.element {
                case .gone:
                    // It left the page while it was being read: nothing is missing.
                    continue
                case .unanswered:
                    if isOutOfTime { return stop(.time, isOffscreen) }
                    if isOffscreen { offscreenLeftOut = true } else { cut(.unanswered) }
                case let .read(values):
                    report.nodes += 1
                    if let parent = values.parent { holders.insert(AccessibilityHandle(parent)) }
                    // What holds an element is not looked for when only the controls, or only the texts, are wanted.
                    guard let parent = query.controlsOnly || wantsHidden ? root : place(of: values.parent, under: root)
                    else { return stop(.time, isOffscreen) }
                    guard add(handle, values, parent: parent, actions: answer.actions) != nil else { continue }
                    if matching >= shownLimit(isOffscreen) { return stop(.limit, isOffscreen) }
                }
            }
        }
        return true
    }

    private mutating func shownLimit(_ isOffscreen: Bool) -> Int {
        guard !isOffscreen else { return max(0, query.maxElements) }
        elementLimit = max(0, query.maxElements, query.maxShownInPage ?? 0)
        return elementLimit
    }

    private mutating func stop(_ reason: AccessibilityReadingReport.Reason, _ isOffscreen: Bool) -> Bool {
        if !isOffscreen { cut(reason) }
        return false
    }

    /// Nil when the element is deeper than the reading goes.
    private mutating func add(
        _ handle: AXUIElement, _ values: AXPageElementValues, parent: Int, actions known: [String]? = nil
    ) -> Int? {
        let depth = entries[parent].draft.depth + 1
        guard depth <= query.maxDepth else { return nil }
        // The text of a button or a link: the press belongs to what holds it.
        let isTextOfAControl = values.rawRole == "AXStaticText" && entries[parent].draft.actions.contains("AXPress")
        let hasNone = isTextOfAControl || !AccessibilityActionReadPolicy(for: query).shouldReadActions(rawRole: values.rawRole)
        var draft = values.draft(depth: depth, actions: hasNone ? [] : known ?? attributes.actionNames(handle))
        if query.record != .nothing { attributes.addSliderRange(to: &draft, of: handle) }
        return append(handle, draft, parent: parent)
    }

    /// The entry of the parent. One the search left out is read and added with whatever leads to it, so the hierarchy
    /// is the tree's; a chain that never gets to the page hangs from the page itself. Nil when the time ran out on the way.
    private mutating func place(of parent: AXUIElement?, under root: Int) -> Int? {
        var chain: [(handle: AXUIElement, values: AXPageElementValues)] = []
        var next = parent
        while let handle = next, chain.count < AccessibilityAncestry.maximumDepth {
            if let index = known[AccessibilityHandle(handle)] {
                return chain.reversed().reduce(index) { above, link in
                    report.nodes += 1
                    return add(link.handle, link.values, parent: above) ?? above
                }
            }
            guard !isOutOfTime else { return nil }
            guard case let .read(values) = attributes.pageElement(handle) else { break }
            chain.append((handle, values))
            if let above = values.parent { holders.insert(AccessibilityHandle(above)) }
            next = values.parent
        }
        return root
    }

    // MARK: Frames

    /// Boxes looked into for a page of their own, largest first, and the least size of one.
    private static let framesLookedInto = 12
    private static let leastFrameSide = 40.0
    private static let frameRoles: Set<String> = ["AXGroup", "AXScrollArea", "AXUnknown"]

    /// A page inside the page that the search from outside did not go into: a frame with nothing found in it is asked
    /// for what it shows. When the search does go into frames, none is empty and nothing is asked.
    private mutating func readFrames(from first: Int) {
        let empty = entries.indices.dropFirst(first).filter { !holders.contains(AccessibilityHandle(entries[$0].handle)) }
        for index in empty where entries[index].draft.rawRole == "AXWebArea" {
            _ = readVisible(of: index)
            if truncated { return }
        }
        let boxes = empty.filter { index in
            let draft = entries[index].draft
            guard Self.frameRoles.contains(draft.rawRole) else { return false }
            // Instructions hide in a frame of no size as well.
            if wantsHidden { return true }
            guard let size = draft.frame?.size else { return false }
            return size.width >= Self.leastFrameSide && size.height >= Self.leastFrameSide
        }.sorted { area($0) > area($1) }
        for index in boxes.prefix(wantsHidden ? boxes.count : Self.framesLookedInto) {
            guard let child = attributes.children(of: entries[index].handle).first,
                  known[AccessibilityHandle(child)] == nil,
                  case let .read(values) = attributes.pageElement(child), values.rawRole == "AXWebArea",
                  let page = add(child, values, parent: index) else {
                if isOutOfTime { return cut(.time) }
                continue
            }
            report.nodes += 1
            _ = readVisible(of: page)
            if truncated { return }
        }
    }

    private func area(_ index: Int) -> Double {
        entries[index].draft.frame.map { $0.size.width * $0.size.height } ?? 0
    }

    // MARK: What a page does not show

    private var isPastOffscreenDeadline: Bool {
        attributes.timeBudget.map { $0.elapsedNanoseconds() >= Self.offscreenDeadline } ?? false
    }

    /// The rest of each page, from the end of what it shows on and then what is before it.
    private mutating func readOffscreen() {
        for page in pages {
            guard !isPastOffscreenDeadline, report.nodes < maximumNodes,
                  let all = attributes.search(
                      entries[page.root].handle, WebPageSearch(visibleOnly: false, limit: maximumNodes)).found
            else {
                offscreenLeftOut = true
                continue
            }
            let handles = all.map(AccessibilityHandle.init)
            let last = handles.lastIndex(where: page.visible.contains) ?? -1
            let rest = (Array(all[(last + 1)...]) + all[..<(last + 1)]).filter { !page.visible.contains(AccessibilityHandle($0)) }
            if !read(rest, under: page.root, isOffscreen: true) || all.count >= maximumNodes { offscreenLeftOut = true }
            sort(pageAt: page.root, by: handles)
        }
        if offscreenLeftOut { report.reason = .offscreen }
    }

    /// Gives each element of the page its place in it; a holder the search does not know goes where its first element is.
    private mutating func sort(pageAt root: Int, by order: [AccessibilityHandle]) {
        let places = Dictionary(order.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: { first, _ in first })
        var inside: Set<Int> = []
        for index in entries.indices.dropFirst(root + 1) {
            if let parent = entries[index].parent, parent == root || inside.contains(parent) { inside.insert(index) }
        }
        var own: [Int: Int] = [:]
        for index in inside.sorted(by: >) {
            guard let place = places[AccessibilityHandle(entries[index].handle)] ?? own[index] else {
                // A text past the end of the answer that gives the order.
                if wantsHidden { entries[index].place = .max }
                continue
            }
            entries[index].place = place
            if let parent = entries[index].parent { own[parent] = min(own[parent] ?? .max, place) }
        }
    }

    // MARK: The result

    /// The elements in the order of the tree, each after its parent, numbered in that order (`e1`, `e2`…).
    func numbered() -> [(draft: AccessibilityDraftElement, handle: AXUIElement)] {
        var children: [Int: [Int]] = [:]
        var stack: [Int] = []
        for (index, entry) in entries.enumerated() {
            if let parent = entry.parent { children[parent, default: []].append(index) } else { stack.append(index) }
        }
        var ids: [Int: ElementID] = [:]
        var result: [(draft: AccessibilityDraftElement, handle: AXUIElement)] = []
        result.reserveCapacity(entries.count)
        while let index = stack.popLast() {
            var draft = entries[index].draft
            draft.id = ElementID(rawValue: "e\(result.count + 1)")
            draft.parent = entries[index].parent.flatMap { ids[$0] }
            ids[index] = draft.id
            result.append((draft, entries[index].handle))
            let below = (children[index] ?? []).sorted { (entries[$0].place, $0) < (entries[$1].place, $1) }
            stack.append(contentsOf: below.reversed())
        }
        return result
    }
}
