import SwiftUI
import AppKit

// MARK: - Custom TextKit 2 Attributes

private extension NSAttributedString.Key {
    static let craftBubbleStyle = NSAttributedString.Key("CraftBubbleStyle")
    static let craftAttachmentCopyText = NSAttributedString.Key("CraftAttachmentCopyText")
    static let craftMediaEntryId = NSAttributedString.Key("CraftMediaEntryId")
    static let craftSkipCopy = NSAttributedString.Key("CraftSkipCopy")
}

private enum CraftBubbleKind: Equatable {
    case datePill
    case incoming(highlighted: Bool)
    case outgoing(highlighted: Bool)
}

private final class CraftBubbleStyleAttr: NSObject {
    let kind: CraftBubbleKind
    init(_ kind: CraftBubbleKind) {
        self.kind = kind
    }
}

// MARK: - TextKit 2 Bubble Fragment

private final class CraftBubbleLayoutFragment: NSTextLayoutFragment {
    private let kind: CraftBubbleKind

    init(textElement: NSTextElement, range rangeInElement: NSTextRange?, kind: CraftBubbleKind) {
        self.kind = kind
        super.init(textElement: textElement, range: rangeInElement)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.insetBy(dx: -24, dy: -14)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let lineBounds = textLineFragments
            .map { $0.typographicBounds }
            .filter { !$0.isEmpty }

        if let first = lineBounds.first {
            let union = lineBounds.dropFirst().reduce(first) { $0.union($1) }
            let box = union.offsetBy(dx: point.x, dy: point.y)

            context.saveGState()
            switch kind {
            case .datePill:
                let pillRect = box.insetBy(dx: -12, dy: -4)
                let path = CGPath(
                    roundedRect: pillRect,
                    cornerWidth: pillRect.height / 2,
                    cornerHeight: pillRect.height / 2,
                    transform: nil
                )
                context.setFillColor(NSColor(CraftTheme.surfaceMuted).cgColor)
                context.addPath(path)
                context.fillPath()
                context.setStrokeColor(NSColor(CraftTheme.border).cgColor)
                context.setLineWidth(1)
                context.addPath(path)
                context.strokePath()

            case .incoming(let highlighted):
                let bubbleRect = box.insetBy(dx: -12, dy: -8)
                let path = CGPath(roundedRect: bubbleRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
                context.setFillColor(NSColor(CraftTheme.bubbleIn).cgColor)
                context.addPath(path)
                context.fillPath()
                let strokeColor = highlighted ? NSColor(Color(hex: 0xF59E0B)) : NSColor(CraftTheme.bubbleInBorder)
                context.setStrokeColor(strokeColor.cgColor)
                context.setLineWidth(highlighted ? 2 : 1)
                context.addPath(path)
                context.strokePath()

            case .outgoing(let highlighted):
                let bubbleRect = box.insetBy(dx: -12, dy: -8)
                let path = CGPath(roundedRect: bubbleRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
                context.setFillColor(NSColor(CraftTheme.bubbleOut).cgColor)
                context.addPath(path)
                context.fillPath()
                let strokeColor = highlighted ? NSColor(Color(hex: 0xF59E0B)) : NSColor(CraftTheme.bubbleOutBorder)
                context.setStrokeColor(strokeColor.cgColor)
                context.setLineWidth(highlighted ? 2 : 1)
                context.addPath(path)
                context.strokePath()
            }
            context.restoreGState()
        }

        super.draw(at: point, in: context)
    }
}

// MARK: - Selectable Multi-Bubble NSTextView

private final class CraftBubbleNSTextView: NSTextView {
    /// 첨부(사진·파일) 클릭 처리. 메뉴가 필요하면 asMenu=true 로 부른다
    var onMedia: ((String, Bool) -> NSMenu?)?
    /// 선택이 바뀔 때마다 (드래그 중 포함) 부른다
    var onSelectionChange: (() -> Void)?

    // 시스템 알림(textViewDidChangeSelection)은 마우스를 놓을 때만 온다 → 드래그 중에도 커서를 따라 칠하려고 여기서 직접 부른다
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        onSelectionChange?()
    }

    /// 클릭 지점이 첨부 그림 위면 그 메시지 ID
    private func mediaId(at event: NSEvent) -> String? {
        guard let storage = textStorage, storage.length > 0, let window else { return nil }
        let local = convert(event.locationInWindow, from: nil)
        let idx = characterIndexForInsertion(at: local)
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        for i in [idx, idx - 1] where i >= 0 && i < storage.length {
            guard let id = storage.attribute(.craftMediaEntryId, at: i, effectiveRange: nil) as? String else { continue }
            var actual = NSRange()
            let rect = firstRect(forCharacterRange: NSRange(location: i, length: 1), actualRange: &actual)
            if rect.insetBy(dx: -2, dy: -2).contains(screenPoint) { return id }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let id = mediaId(at: event) {
            _ = onMedia?(id, false)
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let id = mediaId(at: event), let menu = onMedia?(id, true) { return menu }
        return super.menu(for: event)
    }

    override func copy(_ sender: Any?) {
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else {
            super.copy(sender)
            return
        }
        let full = attributedString()
        var parts: [String] = []

        for range in ranges {
            guard range.location + range.length <= full.length else { continue }
            let sub = full.attributedSubstring(from: range)
            var out = ""
            let raw = sub.string as NSString
            var idx = 0
            while idx < raw.length {
                let code = raw.character(at: idx)
                if sub.attribute(.craftSkipCopy, at: idx, effectiveRange: nil) != nil {
                    // 첨부 아래 버튼 줄(열기·폴더·경로복사)은 복사 글에 넣지 않는다
                } else if code == 0xFFFC {
                    if let fallback = sub.attribute(.craftAttachmentCopyText, at: idx, effectiveRange: nil) as? String,
                       !fallback.isEmpty {
                        out += fallback
                    }
                } else if code == 0x2028 {
                    out += "\n"
                } else {
                    out += raw.substring(with: NSRange(location: idx, length: 1))
                }
                idx += 1
            }
            let normalized = out
                .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty {
                parts.append(normalized)
            }
        }

        let finalString = parts.joined(separator: "\n\n")
        guard !finalString.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(finalString, forType: .string)
    }
}

// MARK: - SwiftUI Bridge

struct BubbleFeedView: NSViewRepresentable {
    @ObservedObject var inbox: InboxStore
    let room: Room
    let entries: [Entry]
    let highlightedId: String?
    let jumpNonce: Int
    let scrollToBottomNonce: Int
    let onJumpToMessage: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(CraftTheme.chatBg)
        scroll.borderType = .noBorder

        let textView = CraftBubbleNSTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.onMedia = { [weak coordinator = context.coordinator] id, asMenu in
            coordinator?.handleMedia(id: id, asMenu: asMenu)
        }
        textView.onSelectionChange = { [weak coordinator = context.coordinator] in
            MainActor.assumeIsolated { coordinator?.refreshSelectionHighlight() }
        }
        textView.textLayoutManager?.delegate = context.coordinator
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = true
        textView.backgroundColor = NSColor(CraftTheme.chatBg)
        textView.textContainerInset = NSSize(width: 8, height: 14)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.linkTextAttributes = [
            .foregroundColor: NSColor(CraftTheme.accent),
            .cursor: NSCursor.pointingHand
        ]
        // 시스템 선택 표시는 말풍선 밑에 깔려 줄 끝 여백만 블록처럼 보인다 → 숨기고 글자 단위로 직접 칠한다
        textView.selectedTextAttributes = [.backgroundColor: NSColor.clear]

        scroll.documentView = textView
        context.coordinator.scrollView = scroll
        context.coordinator.textView = textView
        context.coordinator.observeResize(scroll: scroll)
        context.coordinator.observeScroll(scroll: scroll)
        context.coordinator.observeMedia()
        context.coordinator.syncContent(parent: self, forceLayout: true)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncContent(parent: self, forceLayout: false)
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextLayoutManagerDelegate {
        var parent: BubbleFeedView
        weak var scrollView: NSScrollView?
        fileprivate weak var textView: CraftBubbleNSTextView?

        private var lastFingerprint = ""
        private var lastRoomId = ""
        private var lastLastEntryId = ""
        private var lastWidth: CGFloat = 0
        private var lastJumpNonce = -1
        private var lastScrollBottomNonce = 0
        private var messageRanges: [String: NSRange] = [:]
        private var resizeObserver: NSObjectProtocol?
        private var scrollObserver: NSObjectProtocol?
        private var pinnedToBottom = true
        private var isProgrammaticScroll = false

        init(_ parent: BubbleFeedView) {
            self.parent = parent
        }

        private var mediaObserver: NSObjectProtocol?
        private var mediaRefresh: DispatchWorkItem?

        deinit {
            if let resizeObserver {
                NotificationCenter.default.removeObserver(resizeObserver)
            }
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
            }
            if let mediaObserver {
                NotificationCenter.default.removeObserver(mediaObserver)
            }
        }

        func observeScroll(scroll: NSScrollView) {
            scroll.contentView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView,
                queue: .main
            ) { [weak self, weak scroll] _ in
                guard let self, let scroll, !self.isProgrammaticScroll else { return }
                self.pinnedToBottom = self.isNearBottom(scroll)
            }
        }

        /// 사진 썸네일이 백그라운드에서 다 읽히면 말풍선을 다시 그린다 (여러 장이면 한 번에 모아서)
        func observeMedia() {
            mediaObserver = NotificationCenter.default.addObserver(
                forName: MediaRenderer.renderedNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.mediaRefresh?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.syncContent(parent: self.parent, forceLayout: true)
                    }
                }
                self.mediaRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            }
        }

        func observeResize(scroll: NSScrollView) {
            scroll.postsFrameChangedNotifications = true
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scroll,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                let w = scroll.contentSize.width
                if abs(w - self.lastWidth) > 8 {
                    self.lastWidth = w
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.syncContent(parent: self.parent, forceLayout: true)
                    }
                }
            }
        }

        @MainActor
        func handleMedia(id: String, asMenu: Bool) -> NSMenu? {
            guard let entry = parent.entries.first(where: { $0.id == id }) else { return nil }
            if asMenu { return MediaActions.menu(inbox: parent.inbox, room: parent.room, entry: entry) }
            MediaActions.perform(.primary, inbox: parent.inbox, room: parent.room, entry: entry)
            return nil
        }

        // TextKit 2 custom bubble fragment provider
        func textLayoutManager(
            _ textLayoutManager: NSTextLayoutManager,
            textLayoutFragmentFor location: any NSTextLocation,
            in textElement: NSTextElement
        ) -> NSTextLayoutFragment {
            if let para = textElement as? NSTextParagraph,
               para.attributedString.length > 0,
               let attr = para.attributedString.attribute(.craftBubbleStyle, at: 0, effectiveRange: nil) as? CraftBubbleStyleAttr {
                return CraftBubbleLayoutFragment(
                    textElement: textElement,
                    range: textElement.elementRange,
                    kind: attr.kind
                )
            }
            return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }

        // Clickable reply-quote jump
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url: URL?
            if let u = link as? URL {
                url = u
            } else if let s = link as? String {
                url = URL(string: s)
            } else {
                url = nil
            }
            // kakao-media 링크는 메시지를 못 찾아도 여기서 끝낸다 (시스템이 URL 을 열려고 하지 않게)
            if let url, url.scheme == "kakao-media" {
                guard let entryId = url.pathComponents.dropFirst().first,
                      let entry = parent.entries.first(where: { $0.id == entryId }) else { return true }
                let kind: MediaActions.Kind? = {
                    switch url.host {
                    case "open": return .open
                    case "reveal": return .reveal
                    case "copypath": return .copyPath
                    case "copyimage": return .copyImage
                    case "download": return .download
                    default: return nil
                    }
                }()
                if let kind {
                    Task { @MainActor in
                        MediaActions.perform(kind, inbox: parent.inbox, room: parent.room, entry: entry)
                    }
                }
                return true
            }
            if let url, url.scheme == "kakao-quote" {
                let targetId = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !targetId.isEmpty {
                    parent.onJumpToMessage(targetId)
                    return true
                }
            }
            return false
        }

        // MARK: 선택 표시 (웹처럼 글자 줄 단위)

        private var highlightedSelection: [NSRange] = []

        func textViewDidChangeSelection(_ notification: Notification) {
            MainActor.assumeIsolated { refreshSelectionHighlight() }
        }

        /// 선택 범위에 렌더링 배경색을 단다. 말풍선을 칠한 뒤 글자를 그릴 때 함께 그려져 말풍선 위·글자 밑에 보인다
        @MainActor func refreshSelectionHighlight() {
            guard let textView, let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager else { return }
            let length = textView.textStorage?.length ?? 0
            let current = textView.selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= length }
            guard current != highlightedSelection else { return }

            func textRange(_ r: NSRange) -> NSTextRange? {
                guard let start = tcm.location(tcm.documentRange.location, offsetBy: r.location),
                      let end = tcm.location(start, offsetBy: r.length) else { return nil }
                return NSTextRange(location: start, end: end)
            }
            // 드래그 중에는 선택이 몇 글자씩만 바뀐다 → 바뀐 글자만 지우고 칠해서 다시 그리는 범위를 최소로 한다
            var oldSet = IndexSet()
            for r in highlightedSelection where NSMaxRange(r) <= length { oldSet.insert(integersIn: r.location..<NSMaxRange(r)) }
            var newSet = IndexSet()
            for r in current { newSet.insert(integersIn: r.location..<NSMaxRange(r)) }

            for run in oldSet.subtracting(newSet).rangeView {
                if let tr = textRange(NSRange(location: run.lowerBound, length: run.count)) {
                    tlm.removeRenderingAttribute(.backgroundColor, for: tr)
                }
            }
            for run in newSet.subtracting(oldSet).rangeView {
                if let tr = textRange(NSRange(location: run.lowerBound, length: run.count)) {
                    tlm.addRenderingAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, for: tr)
                }
            }
            highlightedSelection = current
        }

        @MainActor private func ensureFullLayout(scrollView: NSScrollView, textView: CraftBubbleNSTextView) {
            if let tlm = textView.textLayoutManager {
                tlm.ensureLayout(for: tlm.documentRange)
                let usage = tlm.usageBoundsForTextContainer
                let targetHeight = max(
                    scrollView.contentSize.height,
                    ceil(usage.maxY) + textView.textContainerInset.height * 2
                )
                let targetWidth = max(scrollView.contentSize.width, 1)
                if abs(textView.frame.height - targetHeight) > 1 || abs(textView.frame.width - targetWidth) > 1 {
                    textView.setFrameSize(NSSize(width: targetWidth, height: targetHeight))
                }
            }
            textView.layoutSubtreeIfNeeded()
        }

        @MainActor private func scrollToBottomNow() {
            guard let textView, let scrollView else { return }
            isProgrammaticScroll = true
            defer { isProgrammaticScroll = false }
            ensureFullLayout(scrollView: scrollView, textView: textView)
            let maxY = max(0, textView.bounds.height - scrollView.contentSize.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        @MainActor func syncContent(parent: BubbleFeedView, forceLayout: Bool) {
            guard let textView, let scrollView else { return }
            let availableWidth = max(460, scrollView.contentSize.width - 16)
            if lastWidth == 0 { lastWidth = availableWidth }

            let fingerprint = makeFingerprint(entries: parent.entries, highlightedId: parent.highlightedId, width: Int(availableWidth / 8))
            let roomChanged = lastRoomId != parent.room.id
            let newLastId = parent.entries.last?.id ?? ""
            let latestChanged = lastLastEntryId != newLastId

            if roomChanged {
                pinnedToBottom = parent.highlightedId == nil
            }

            if forceLayout || fingerprint != lastFingerprint {
                let shouldPinBottom = (roomChanged && parent.highlightedId == nil)
                    || (pinnedToBottom && parent.highlightedId == nil)
                    || (latestChanged && isNearBottom(scrollView) && parent.highlightedId == nil)
                let savedOrigin = scrollView.contentView.bounds.origin
                let savedHeight = textView.bounds.height

                let (attrStr, ranges) = buildAttributedTranscript(
                    inbox: parent.inbox,
                    room: parent.room,
                    entries: parent.entries,
                    highlightedId: parent.highlightedId,
                    availableWidth: availableWidth
                )
                self.messageRanges = ranges
                textView.textStorage?.setAttributedString(attrStr)
                lastFingerprint = fingerprint
                highlightedSelection = []
                refreshSelectionHighlight()

                if shouldPinBottom {
                    pinnedToBottom = true
                    scrollToBottomNow()
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.pinnedToBottom else { return }
                        self.scrollToBottomNow()
                    }
                } else {
                    isProgrammaticScroll = true
                    ensureFullLayout(scrollView: scrollView, textView: textView)
                    let heightDelta = max(0, textView.bounds.height - savedHeight)
                    let targetY = savedOrigin.y + (latestChanged ? 0 : heightDelta)
                    let clampedY = min(max(0, targetY), max(0, textView.bounds.height - scrollView.contentSize.height))
                    scrollView.contentView.scroll(to: NSPoint(x: savedOrigin.x, y: clampedY))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    isProgrammaticScroll = false
                }
            }

            if parent.jumpNonce != lastJumpNonce, let targetId = parent.highlightedId, let range = messageRanges[targetId] {
                lastJumpNonce = parent.jumpNonce
                pinnedToBottom = false
                isProgrammaticScroll = true
                ensureFullLayout(scrollView: scrollView, textView: textView)
                textView.scrollRangeToVisible(range)
                isProgrammaticScroll = false
            } else {
                lastJumpNonce = parent.jumpNonce
            }

            if parent.scrollToBottomNonce != lastScrollBottomNonce {
                lastScrollBottomNonce = parent.scrollToBottomNonce
                pinnedToBottom = true
                scrollToBottomNow()
            }

            lastRoomId = parent.room.id
            lastLastEntryId = newLastId
        }

        private func isNearBottom(_ scroll: NSScrollView) -> Bool {
            guard let doc = scroll.documentView else { return true }
            let visibleBottom = scroll.contentView.bounds.maxY
            return doc.bounds.height - visibleBottom < 120
        }

        private func makeFingerprint(entries: [Entry], highlightedId: String?, width: Int) -> String {
            var h = "\(parent.room.id)|\(width)|\(highlightedId ?? "")|\(entries.count)"
            if let last = entries.last {
                h += "|\(last.id)|\(last.localFilePath ?? "")"
            }
            for e in entries where e.hasMedia || e.is_deleted == true || e.is_edited == true {
                h += "|\(e.id):\(e.localFilePath ?? ""):\(e.is_deleted == true ? 1 : 0):\(e.is_edited == true ? 1 : 0)"
            }
            return h
        }
    }
}

// MARK: - Attributed Transcript Builder

@MainActor
private func buildAttributedTranscript(
    inbox: InboxStore,
    room: Room,
    entries: [Entry],
    highlightedId: String?,
    availableWidth: CGFloat
) -> (NSAttributedString, [String: NSRange]) {
    let result = NSMutableAttributedString()
    var messageRanges: [String: NSRange] = [:]

    let maxBubbleWidth = max(240, min(availableWidth * 0.68, 660))
    let bodyFont = NSFont.systemFont(ofSize: 13)
    let senderFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    let metaFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    let quoteFont = NSFont.systemFont(ofSize: 11.5)
    let dateFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    let sysFont = NSFont.systemFont(ofSize: 11)

    for (index, entry) in entries.enumerated() {
        let prev = index > 0 ? entries[index - 1] : nil
        let showDate = prev == nil || prev?.dateKey != entry.dateKey
        let showSender = !entry.is_from_me && entry.type != "system" &&
            (prev == nil || prev?.senderDisplay != entry.senderDisplay || prev?.is_from_me != entry.is_from_me || showDate)

        if showDate {
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            p.paragraphSpacingBefore = index == 0 ? 6 : 14
            p.paragraphSpacing = 12
            let pill = NSAttributedString(
                string: "\(entry.displayDateLabel)\n",
                attributes: [
                    .font: dateFont,
                    .foregroundColor: NSColor(CraftTheme.textSecondary),
                    .paragraphStyle: p,
                    .craftBubbleStyle: CraftBubbleStyleAttr(.datePill)
                ]
            )
            result.append(pill)
        }

        if entry.type == "system" {
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            p.paragraphSpacingBefore = 4
            p.paragraphSpacing = 6
            let text = entry.text.isEmpty ? "[\(entry.type)]" : entry.text
            let sysStr = NSAttributedString(
                string: "\(text)\n",
                attributes: [
                    .font: sysFont,
                    .foregroundColor: NSColor(CraftTheme.textMuted),
                    .paragraphStyle: p
                ]
            )
            let start = result.length
            result.append(sysStr)
            messageRanges[entry.id] = NSRange(location: start, length: sysStr.length)
            continue
        }

        if showSender {
            let p = NSMutableParagraphStyle()
            p.alignment = .left
            p.firstLineHeadIndent = 20
            p.headIndent = 20
            p.paragraphSpacingBefore = 6
            p.paragraphSpacing = 4
            result.append(NSAttributedString(
                string: "\(entry.senderDisplay)\n",
                attributes: [
                    .font: senderFont,
                    .foregroundColor: NSColor(CraftTheme.textSecondary),
                    .paragraphStyle: p
                ]
            ))
        }

        // Build single bubble paragraph using \u{2028} for internal line breaks
        let bubbleContent = NSMutableAttributedString()
        let textColor = entry.is_from_me ? NSColor(CraftTheme.bubbleOutText) : NSColor(CraftTheme.textPrimary)

        if let quote = entry.reply {
            let quoteURL = URL(string: "kakao-quote://\(quote.messageId)")!
            let qSender = quote.senderName ?? "원문"
            let qText = quote.text.components(separatedBy: .newlines).joined(separator: " ")
            let clippedQuote = qText.count > 90 ? String(qText.prefix(89)) + "…" : qText
            bubbleContent.append(NSAttributedString(
                string: "↪ \(qSender): \(clippedQuote)\u{2028}",
                attributes: [
                    .font: quoteFont,
                    .foregroundColor: NSColor(CraftTheme.textSecondary),
                    .link: quoteURL
                ]
            ))
        }

        if entry.is_deleted == true {
            bubbleContent.append(NSAttributedString(
                string: "삭제됨 · 원문 보존\u{2028}",
                attributes: [
                    .font: metaFont,
                    .foregroundColor: NSColor(CraftTheme.badgeRed)
                ]
            ))
        }
        if entry.is_edited == true {
            bubbleContent.append(NSAttributedString(
                string: "수정됨\u{2028}",
                attributes: [
                    .font: metaFont,
                    .foregroundColor: NSColor(CraftTheme.textMuted)
                ]
            ))
        }

        // 사진 말풍선의 "사진" 같은 자리표시 글자는 그림과 겹치므로 뺀다
        let isPlaceholderText = entry.hasMedia && (entry.text == entry.mediaLabel || entry.text == entry.mediaTitle
            || entry.text == "사진" || entry.text.hasPrefix("사진 ") && entry.text.hasSuffix("장"))
        let bodyText = (entry.text.isEmpty && !entry.hasMedia) ? "[\(entry.mediaLabel)]"
            : (isPlaceholderText ? "" : entry.text)
        if !bodyText.isEmpty {
            // 문단 나눔 문자(\r 단독·\u{2029} 등)가 남으면 줄마다 말풍선이 따로 그려져 겹친다 → 전부 말풍선 안 줄바꿈으로
            let normalized = bodyText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines)
                .joined(separator: "\u{2028}")
            bubbleContent.append(NSAttributedString(
                string: normalized,
                attributes: [
                    .font: bodyFont,
                    .foregroundColor: textColor
                ]
            ))
        }

        if entry.hasMedia {
            if bubbleContent.length > 0 {
                bubbleContent.append(NSAttributedString(
                    string: "\u{2028}",
                    attributes: [.font: bodyFont, .foregroundColor: textColor]
                ))
            }
            let att = NSTextAttachment()
            let mediaImage = MediaRenderer.image(for: entry)
            att.image = mediaImage
            att.bounds = CGRect(origin: CGPoint(x: 0, y: -4), size: mediaImage.size)
            let attCopyNote: String = {
                if let path = entry.localFilePath, !path.isEmpty {
                    return "[\(entry.mediaTitle) - \(path)]"
                }
                return "[\(entry.mediaTitle)]"
            }()
            let attStr = NSMutableAttributedString(attachment: att)
            attStr.addAttributes([
                .craftAttachmentCopyText: attCopyNote,
                .craftMediaEntryId: entry.id,
                .font: bodyFont
            ], range: NSRange(location: 0, length: attStr.length))
            bubbleContent.append(attStr)
            bubbleContent.append(mediaActionLine(entry: entry, textColor: textColor))
        }

        // Measure natural single-line width so outgoing bubbles wrap tightly to the right edge
        let measured = bubbleContent.boundingRect(
            with: NSSize(width: maxBubbleWidth, height: 10_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let minMediaWidth: CGFloat = entry.hasMedia ? 300 : 0
        // 폭 여유: 사진·파일 말풍선만 +8 (버튼 줄 줄바꿈 방지), 글 말풍선은 원래대로 +4
        let widthSlack: CGFloat = entry.hasMedia ? 8 : 4
        let contentWidth = min(maxBubbleWidth, max(max(ceil(measured.width) + widthSlack, minMediaWidth), 36))

        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        p.paragraphSpacingBefore = showSender ? 3 : 6
        p.paragraphSpacing = 3
        if entry.is_from_me {
            let leftMargin = max(64, availableWidth - contentWidth - 26)
            p.firstLineHeadIndent = leftMargin
            p.headIndent = leftMargin
            p.tailIndent = -26
            p.alignment = .left
        } else {
            p.firstLineHeadIndent = 24
            p.headIndent = 24
            p.tailIndent = -max(64, availableWidth - contentWidth - 24)
            p.alignment = .left
        }

        let isHighlighted = highlightedId == entry.id
        let bubbleKind: CraftBubbleKind = entry.is_from_me
            ? .outgoing(highlighted: isHighlighted)
            : .incoming(highlighted: isHighlighted)

        bubbleContent.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont]))
        bubbleContent.addAttributes([
            .paragraphStyle: p,
            .craftBubbleStyle: CraftBubbleStyleAttr(bubbleKind)
        ], range: NSRange(location: 0, length: bubbleContent.length))

        let startLoc = result.length
        result.append(bubbleContent)

        // Subtle timestamp line right below the bubble
        let tp = NSMutableParagraphStyle()
        tp.paragraphSpacingBefore = 3
        tp.paragraphSpacing = 10
        if entry.is_from_me {
            tp.alignment = .right
            tp.tailIndent = -14
        } else {
            tp.alignment = .left
            tp.firstLineHeadIndent = 14
            tp.headIndent = 14
        }
        result.append(NSAttributedString(
            string: "\(entry.displayTime)\n",
            attributes: [
                .font: timeFont,
                .foregroundColor: NSColor(CraftTheme.textMuted),
                .paragraphStyle: tp
            ]
        ))

        messageRanges[entry.id] = NSRange(location: startLoc, length: result.length - startLoc)
    }

    return (result, messageRanges)
}


// MARK: - 첨부 아래 버튼 줄 (웹 버전과 같은 구성: 상태 · 열기 · 폴더 · 경로복사 / 다운로드)

@MainActor
private func mediaActionLine(entry: Entry, textColor: NSColor) -> NSAttributedString {
    let line = NSMutableAttributedString()
    let small = NSFont.systemFont(ofSize: 11, weight: .semibold)
    let meta = NSFont.systemFont(ofSize: 10.5)
    let downloaded = !(entry.localFilePath ?? "").isEmpty
    let muted = NSColor(CraftTheme.textMuted)

    func text(_ s: String, _ font: NSFont, _ color: NSColor) {
        line.append(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
    }
    func button(_ title: String, _ action: String) {
        guard let url = URL(string: "kakao-media://\(action)/\(entry.id)") else { return }
        line.append(NSAttributedString(string: title, attributes: [
            .font: small,
            .link: url,
            .foregroundColor: NSColor(CraftTheme.accent),
            .cursor: NSCursor.pointingHand
        ]))
    }
    let gap = "   "

    text("\u{2028}", meta, textColor)
    if downloaded {
        text("● 다운로드됨", meta, NSColor(CraftTheme.badgeGreenText))
        text(gap, meta, muted)
        button("열기", "open"); text(gap, meta, muted)
        button("폴더", "reveal"); text(gap, meta, muted)
        button("경로복사", "copypath")
        if entry.isPhoto { text(gap, meta, muted); button("사진복사", "copyimage") }
        // 문자 첨부는 수집기 사본으로 보이는 중 → 카톡처럼 다운로드 폴더에 받을 수 있게
        if entry.smsNeedsDownload { text(gap, meta, muted); button("다운로드", "download") }
        if let path = entry.localFilePath {
            text("\u{2028}" + URL(fileURLWithPath: path).lastPathComponent, meta, muted)
        }
    } else if entry.hasDownloadUrl {
        text("● 미다운로드", meta, NSColor(CraftTheme.badgeAmberText))
        text(gap, meta, muted)
        button("다운로드", "download")
    } else {
        text("● 원본없음", meta, muted)
        text(gap + "(URL 만료/없음)", meta, muted)
    }
    line.addAttribute(.craftSkipCopy, value: true, range: NSRange(location: 0, length: line.length))
    return line
}
