import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Reads every element of a window, seen or not, to look for hidden instructions (`PageInstructionScanning`).
///
/// It follows the tree in its order, one request for an element and its children, so it goes wherever the tree goes: a frame
/// of any kind, a group a search leaves out. Beside it, the texts of a page come from a search, in batches of their own: a
/// long page can neither push its texts out of reach nor use its texts to push everything else out.
///
/// A reading ends when its time or its nodes do. What was read and what is left stay here, and the next one goes on.
struct HiddenTextSweep {
    private struct Entry {
        var values: AXPageElementValues
        var children: [AccessibilityHandle]
    }

    private static let batch = 64
    /// Batches of texts for each one of the tree.
    private static let textBatches = 3
    /// Pages asked for their texts; the search of a page often answers for the frames inside it too.
    private static let searchesMade = 12

    private let root: AccessibilityHandle
    private var entries: [AccessibilityHandle: Entry] = [:]
    /// Asked for, whatever the answer.
    private var asked: Set<AccessibilityHandle> = []
    /// The rest of the tree, the next one last.
    private var tree: [AccessibilityHandle]
    private var texts: [AccessibilityHandle] = []
    private var nextText = 0
    private var turn = 0
    private var searches = 0
    private var searchIsMissing = false
    /// Did not answer; asked once more when nothing else is left.
    private var silent: [AccessibilityHandle] = []
    private var askedAgain = false

    private(set) var pageFingerprint: UInt64?
    private(set) var report = AccessibilityReadingReport()

    init(root: AXUIElement) {
        self.root = AccessibilityHandle(root)
        tree = [self.root]
    }

    /// Nothing is left to read. An element that never answers leaves it false.
    var isWhole: Bool { isOver && silent.isEmpty }
    private var isOver: Bool { tree.isEmpty && nextText >= texts.count }

    /// Reads on until the time or `maximumNodes` run out, or `stops` says that somebody else needs the application.
    mutating func read(with attributes: AXAttributeReader, maximumNodes: Int, stops: () -> Bool) {
        report = AccessibilityReadingReport()
        report.reason = nil
        while true {
            if isOver {
                guard !silent.isEmpty, !askedAgain else { break }
                askedAgain = true
                tree = silent.reversed()
                asked.subtract(silent)
                silent = []
            }
            if attributes.timeBudget?.isExhausted() ?? false { return report.reason = .time }
            guard report.nodes < maximumNodes else { return report.reason = .limit }
            guard !stops() else { return report.reason = .time }
            let wanted = next(min(Self.batch, maximumNodes - report.nodes))
            let answers = attributes.sweepElements(wanted.map(\.element))
            let isOutOfTime = attributes.timeBudget?.isExhausted() ?? false
            var left: [AccessibilityHandle] = []
            var below: [AccessibilityHandle] = []
            for (handle, answer) in zip(wanted, answers) {
                switch answer {
                case .gone: continue
                case .unanswered:
                    if isOutOfTime { left.append(handle) } else { silent.append(handle) }
                case let .read(values):
                    report.nodes += 1
                    let children = (values.children ?? []).map(AccessibilityHandle.init)
                    entries[handle] = Entry(values: values, children: children)
                    below += children
                    if values.rawRole == "AXWebArea" { lookForTexts(in: handle, attributes, limit: maximumNodes) }
                }
            }
            // First what the time did not let be read, then what is inside what was.
            asked.subtract(left)
            tree += (left + below).reversed()
        }
        if !silent.isEmpty { report.reason = .unanswered }
    }

    private mutating func next(_ count: Int) -> [AccessibilityHandle] {
        defer { turn += 1 }
        var found: [AccessibilityHandle] = []
        if turn % (Self.textBatches + 1) != 0 {
            while found.count < count, nextText < texts.count {
                if asked.insert(texts[nextText]).inserted { found.append(texts[nextText]) }
                nextText += 1
            }
        }
        // What a text left of the batch goes to the tree.
        while found.count < count, let handle = tree.popLast() {
            if asked.insert(handle).inserted { found.append(handle) }
        }
        return found
    }

    private mutating func lookForTexts(in page: AccessibilityHandle, _ attributes: AXAttributeReader, limit: Int) {
        if pageFingerprint == nil { pageFingerprint = attributes.url(page.element, "AXURL").map(PageAddress.fingerprint) }
        guard !searchIsMissing, searches < Self.searchesMade else { return }
        searches += 1
        let answer = attributes.search(page.element, WebPageSearch(kind: .texts, visibleOnly: false, limit: limit))
        searchIsMissing = [.parameterizedAttributeUnsupported, .attributeUnsupported, .notImplemented].contains(answer.error)
        if let found = answer.found, !found.isEmpty { report.path = .search }
        texts += (answer.found ?? []).map(AccessibilityHandle.init)
    }

    /// Everything read so far in the order of the tree, each after its parent. The texts whose place was not reached yet
    /// come last. `deepest`: no element is said to be deeper, so none is left out for it.
    func numbered(deepest: Int) -> [(draft: AccessibilityDraftElement, handle: AXUIElement)] {
        var result: [(draft: AccessibilityDraftElement, handle: AXUIElement)] = []
        result.reserveCapacity(entries.count)
        var placed: Set<AccessibilityHandle> = []
        func place(_ first: AccessibilityHandle) {
            var stack: [(handle: AccessibilityHandle, parent: ElementID?, depth: Int)] = [(first, nil, 0)]
            while let item = stack.popLast() {
                guard let entry = entries[item.handle], placed.insert(item.handle).inserted else { continue }
                var draft = entry.values.draft(depth: min(item.depth, deepest), actions: [])
                draft.id = ElementID(rawValue: "e\(result.count + 1)")
                draft.parent = item.parent
                result.append((draft, item.handle.element))
                for child in entry.children.reversed() { stack.append((child, draft.id, item.depth + 1)) }
            }
        }
        place(root)
        for text in texts[..<nextText] { place(text) }
        return result
    }
}
