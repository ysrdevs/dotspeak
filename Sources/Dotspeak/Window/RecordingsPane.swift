import AppKit

/// The strip at the top of the recordings page: how many are kept, who writes them down, and the way to
/// choose a file. While one is being written its button stops it.
@MainActor
final class DropHead: FlippedView {
    /// What the page says and offers, as things stand.
    struct Face: Equatable {
        var title: String
        var detail: String
        var button: String
        var warns = false
        /// How much is written, when something is being.
        var share: Double?
        var working = false
    }

    enum Move { case choose, stop, settings }

    static let invitation = "Drop a recording or a video here"

    let kept = Readout()
    let detail = Make.label(size: 12, color: Look.tertiary)
    /// The button when it is what the page is for, and when it is not.
    let choose = LitButton("Choose a File…")
    let other = QuietButton("Stop")
    private(set) var face = Face(title: "", detail: "", button: "")
    private(set) var move = Move.choose
    /// Debug: the model a picture says writes recordings down, where none is on the made-up Mac.
    static var pretendedWriter: Engine?

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [kept, detail, choose, other] as [NSView] { addSubview(view) }
        choose.action = { [weak self] in self?.press() }
        other.action = { [weak self] in self?.press() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What the page says: of the one being written, of what went wrong, or how to begin.
    static func face(work: Recordings.Work?, waiting: Int, problem: String?, writer: Engine?, language: String?) -> (face: Face, move: Move) {
        if let work {
            let more = waiting > 0 ? " · \(Words.count(waiting, "more waits", "more wait"))" : ""
            if work.stopping { return (Face(title: work.name, detail: "Stopping", button: "Stop", working: true), .stop) }
            guard let share = work.share else {
                return (Face(title: work.name, detail: "Reading the file" + more, button: "Stop", share: 0, working: true), .stop)
            }
            return (Face(title: work.name, detail: "Writing it down: \(Int((share * 100).rounded())) %" + more, button: "Stop", share: share, working: true), .stop)
        }
        guard let writer else {
            return (Face(title: Self.invitation, detail: Recordings.words(for: "no_model", name: ""), button: "Open Settings", warns: true), .settings)
        }
        if let problem { return (Face(title: Self.invitation, detail: problem, button: "Choose a File…", warns: true), .choose) }
        let tongue = language.map { ", in \(Listener.languageName($0))" } ?? ""
        return (Face(title: Self.invitation, detail: "\(writer.title) writes down what is said, on this Mac\(tongue).", button: "Choose a File…"), .choose)
    }

    /// What the strip says of how many are kept: a number and its words, or words alone.
    static func kept(_ count: Int, keeps: Bool) -> (number: String, words: String) {
        if !keeps { return ("", count == 0 ? "Nothing is kept. Settings can change that." : "Here until Dotspeak is quit: nothing is kept") }
        return count == 0 ? ("", "The words are kept here, and the file is left as it is.") : ("\(count)", "kept, on this Mac only")
    }

    func refresh() {
        let recordings = Recordings.shared
        let stays = Self.kept(recordings.entries.count, keeps: Preferences.shared.historyLimit > 0)
        kept.set(stays.number, stays.words)
        let writer = Self.pretendedWriter ?? Desk.here().first
        let next = Self.face(work: recordings.work, waiting: recordings.waiting.count, problem: recordings.problem, writer: writer,
                             language: writer.flatMap { Recordings.language(for: $0) })
        move = next.move
        other.isEnabled = !(recordings.work?.stopping ?? false)
        needsLayout = true
        guard next.face != face else { return }
        face = next.face
        // While one is written its row says how it stands: the strip keeps to who writes, or what went wrong.
        detail.stringValue = face.working ? "" : face.detail
        detail.textColor = (face.warns ? Look.red : Look.tertiary).ns()
        detail.toolTip = face.detail
        choose.title = face.button
        other.title = face.button
        choose.isHidden = move == .stop
        other.isHidden = move != .stop
        setAccessibilityLabel("\(face.title). \(face.detail)")
    }

    func press() {
        switch move {
        case .choose: Recordings.shared.choose()
        case .stop: Recordings.shared.stop()
        case .settings:
            MainWindow.shared.show(.settings)
            MainWindow.shared.root.settings.go(to: .models)
        }
    }

    override func layout() {
        super.layout()
        let y = ((bounds.height - LitButton.height) / 2).rounded()
        choose.frame = CGRect(x: bounds.width - choose.fitting, y: y, width: choose.fitting, height: LitButton.height)
        let wide = max(other.fitting, 64)
        other.frame = CGRect(x: bounds.width - wide, y: y, width: wide, height: QuietButton.height)
        let end = (move == .stop ? other.frame.minX : choose.frame.minX) - 16
        let keptWide = min(kept.fitting, max(end, 0))
        kept.frame = CGRect(x: 0, y: ((bounds.height - Readout.height) / 2).rounded(), width: keptWide, height: Readout.height)
        let from = keptWide + 24
        // Where the two say the same thing in a narrow window, the count gives way to nothing: the words are cut short.
        detail.frame = CGRect(x: from, y: kept.frame.minY + 4.5, width: max(end - from, 0), height: 16)
        detail.isHidden = end - from < 60
    }
}

/// The recording that is being written down, at the head of the list: its name, how it stands, and how far.
@MainActor
final class WorkRow: FlippedView {
    let name = Make.label(size: 14, color: Look.secondary)
    let detail = Make.label(size: 12, color: Look.tertiary)
    let bar = DotBar()
    private let percent = DotDisplayLayer()
    private let lamp = CALayer.plain()
    private let rule = Make.rule()

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        percent.unlit = nil
        percent.align = .right
        percent.columns = DotFont.columns("100%")
        percent.pitch = 3
        lamp.cornerRadius = 3
        for sub in [rule, lamp, percent] as [CALayer] { layer?.addSublayer(sub) }
        for view in [name, detail, bar] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ face: DropHead.Face) {
        name.stringValue = face.title
        detail.stringValue = face.detail
        bar.share = face.share ?? 0
        withoutAnimation {
            percent.lit = Look.accent
            percent.set(face.share.map { ModelIntroRow.percent($0) } ?? "")
            lamp.backgroundColor = Look.accent.cg()
        }
        // The lamp breathes for as long as the work goes on.
        if Motion.on, lamp.animation(forKey: "breathe") == nil {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.3
            breathe.duration = 0.8
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            lamp.add(breathe, forKey: "breathe")
        }
        setAccessibilityLabel("\(face.title). \(face.detail)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let right = bounds.width - Look.edge
        let middle = (bounds.height - 1) / 2
        withoutAnimation {
            percent.contentsScale = dotScale
            percent.frame = CGRect(x: right - percent.size.width, y: (middle - percent.size.height / 2).rounded(), width: percent.size.width, height: percent.size.height)
            lamp.frame = CGRect(x: Look.edge, y: 17, width: 6, height: 6)
            rule.frame = CGRect(x: Look.column, y: bounds.height - 1, width: max(right - Look.column, 0), height: 1)
        }
        bar.frame = CGRect(origin: CGPoint(x: percent.frame.minX - 8 - DotBar.size.width, y: (middle - DotBar.size.height / 2).rounded()), size: DotBar.size)
        let end = bar.frame.minX - 16
        let nameWide = min(ceil(name.attributedStringValue.size().width) + 6, max((end - Look.column) * 0.6, 60))
        name.frame = CGRect(x: Look.column, y: 11, width: nameWide, height: 18)
        let from = Look.column + nameWide + 12
        detail.frame = CGRect(x: from, y: 13, width: max(end - from, 0), height: 15)
    }
}

/// The day it is, as the Mac counts days: what "Today", "Yesterday" and a time in words are said from.
struct Today: Equatable {
    let start: Date
    let calendar = Calendar.current

    init(_ now: Date) { start = calendar.startOfDay(for: now) }
}

/// One recording in the list: when, how it begins, and which file it was.
@MainActor
final class RecordingRow: HoverView {
    static let height: CGFloat = 41

    let time = Make.label(size: 12, color: Look.tertiary)
    let text = Make.label(size: 14, color: Look.text)
    let meta = Make.label(size: 12, color: Look.tertiary)
    let copy = RoundButton(symbol: "doc.on.doc", help: "Copy")
    let save = RoundButton(symbol: "square.and.arrow.down", help: "Save As…")
    let delete = RoundButton(symbol: "trash", help: "Delete")
    private let rule = Make.rule()
    private(set) var recording: Recording?
    private var today: Today?
    /// How many were made in this run. For checks.
    private(set) static var made = 0
    /// Whether nothing of what was done with it is left on it: no pointer, no tick, nothing on its way. Only then
    /// may it show another recording.
    var isAtRest: Bool { !hovering && [copy, save, delete].allSatisfy(\.isAtRest) && layer?.isStill != false }
    var onOpen: (Recording) -> Void = { _ in }
    var onMenu: (Recording, NSEvent, NSView) -> Void = { _, _, _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        Self.made += 1
        wantsLayer = true
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        meta.alignment = .right
        meta.lineBreakMode = .byTruncatingMiddle
        meta.wantsLayer = true
        layer?.addSublayer(rule)
        for view in [time, text, meta, copy, save, delete] as [NSView] { addSubview(view) }
        for button in [copy, save, delete] { button.isHidden = true }
        copy.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Typist.copy(recording.text)
            self.copy.confirm()
        }
        save.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Make.popUp(Recordings.shared.saveItems(for: recording) { [weak self] in self?.window }, under: self.save)
        }
        delete.action = { [weak self] in
            if let recording = self?.recording { Recordings.shared.remove(recording.id) }
        }
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Everything about a recording in one line: when, which file, how much and how long.
    static func facts(for recording: Recording, now: Date = Date()) -> String {
        [Words.when(recording.date, now: now), recording.name, Words.count(recording.words, "word", "words"), Words.length(recording.seconds)].joined(separator: " · ")
    }

    /// What its row says at the end: which file, and how long it runs.
    static func meta(for recording: Recording) -> String {
        "\(recording.name) · \(Words.length(recording.seconds))"
    }

    func set(_ recording: Recording, today: Today) {
        guard recording != self.recording || today != self.today else { return }
        (self.recording, self.today) = (recording, today)
        time.stringValue = Words.time(recording.date)
        // Its beginning is enough to know it by.
        text.stringValue = String(recording.text.prefix(400)).replacingOccurrences(of: "\n\n", with: " ¶ ")
        meta.stringValue = Self.meta(for: recording)
        let facts = Self.facts(for: recording, now: today.start)
        toolTip = facts
        setAccessibilityLabel("\(recording.name). \(facts)")
        needsLayout = true
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func hoverChanged() {
        for button in [copy, save, delete] { Motion.fade(button, shown: hovering) }
        Motion.fade(meta, shown: !hovering)
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let recording else { return }
        onOpen(recording)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let recording { onMenu(recording, event, self) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let recording else { return false }
        onOpen(recording)
        return true
    }

    override func layout() {
        super.layout()
        let right = bounds.width - Look.edge
        let middle = ((bounds.height - 1 - 22) / 2).rounded()
        for (index, button) in [delete, save, copy].enumerated() {
            button.frame = CGRect(x: right - 22 - CGFloat(index) * 28, y: middle, width: 22, height: 22)
        }
        let wide = min(ceil(meta.attributedStringValue.size().width) + 4, max((right - Look.column) * 0.42, 80))
        meta.frame = CGRect(x: right - wide, y: 13, width: wide, height: 15)
        time.frame = CGRect(x: Look.edge, y: 13, width: Look.column - Look.edge - 4, height: 15)
        text.frame = CGRect(x: Look.column, y: 11, width: max(right - wide - 16 - Look.column, 60), height: 18)
        withoutAnimation { rule.frame = CGRect(x: Look.column, y: bounds.height - 1, width: max(right - Look.column, 0), height: 1) }
    }
}

/// The list of the recordings page. The Mac asks for more of it than is seen while there is time, so that a scroll
/// finds it there, and is told how much of that there is.
final class RecordingList: FlippedView {
    var onPrepare: (CGRect) -> CGRect = { $0 }
    /// Called when an assistive app asks what is in the list.
    var onAsk: () -> Void = {}

    override func prepareContent(in rect: NSRect) {
        super.prepareContent(in: onPrepare(rect))
    }

    /// From top to bottom, whatever order the rows were made in.
    override func accessibilityChildren() -> [Any]? {
        onAsk()
        return NSAccessibility.unignoredChildren(from: subviews.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY })
    }
}

/// The recordings page: a place to drop a sound file or a film, and every one that was written down, a day
/// at a time.
@MainActor
final class RecordingsPane: Page {
    let card = DropHead()
    /// How many are kept, as the strip says it.
    var facts: Readout { card.kept }
    let clear = TextButton("Clear")
    private let scroll: NSScrollView
    private let list = RecordingList()
    let working = WorkRow()
    let none = Make.label("Nothing written down yet", size: 20, weight: .semibold, color: Look.text)
    let how = Make.label("Drop a sound file or a video anywhere on this window.", size: 13, color: Look.secondary)
    /// Up to this many, every row stays once it is made, so that a scroll finds them all there. With more, keeping
    /// them costs a scroll more than using a few again.
    static let few = 200
    /// Only the rows that can be seen are made at once, by where in the list they are: a long one costs nothing to
    /// open. Those next to them follow while nothing else goes on.
    private(set) var live: [Int: RecordingRow] = [:]
    /// The headings that can be seen, by which day they are.
    private(set) var heads: [Int: NSTextField] = [:]
    /// Where each recording and each day's heading goes, under `lead`.
    private(set) var plan = HistoryPane.Plan()
    /// The room above the first heading, with the row of the one being written in it.
    private var lead = HistoryPane.Plan.lead
    /// The rows of a moment ago, by the recording they show, while the list is made again.
    private var spare: [String: RecordingRow] = [:]
    /// Rows that went out of sight, for the recordings that come into it: making one takes far longer than having
    /// it show something else.
    private var idle: [RecordingRow] = []
    /// Set once an assistive app has asked: from then on every row exists, so that it is told of the whole list.
    private var whole = false

    /// All that the list says, and whether one being written heads it.
    private struct Listed: Equatable {
        var entries: [Recording]
        var busy: Bool
        var today: Today
    }
    private var listed: Listed?

    override var word: String { "DROP A FILE" }

    override init(frame: CGRect) {
        scroll = Page.scroller(list)
        super.init(frame: frame)
        scroll.contentView.postsBoundsChangedNotifications = true
        none.alignment = .center
        how.alignment = .center
        for view in [card, scroll, none, how] as [NSView] { addSubview(view) }
        list.addSubview(working)
        list.addSubview(clear)
        list.onPrepare = { [weak self] in self?.prepare($0) ?? $0 }
        list.onAsk = { [weak self] in
            guard let self, !self.whole else { return }
            self.whole = true
            self.place()
        }
        clear.action = { [weak self] in self?.confirmClear() }
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
        for name in [Recordings.changed, Models.changed] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isHidden == false { self?.refresh() } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        let recordings = Recordings.shared
        card.refresh()
        let entries = recordings.entries
        let empty = entries.isEmpty
        let busy = card.face.working
        if busy { working.set(card.face) }
        // Told of every step of one being written, which changes the strip and its row and nothing else: the list
        // is made again only when it has something else to say.
        let now = Listed(entries: entries, busy: busy, today: Today(HistoryPane.now()))
        guard now != listed else { return }
        let (old, oldPlan, oldLead) = (listed?.entries ?? [], plan, lead)
        listed = now
        working.isHidden = !busy
        clear.isHidden = empty
        scroll.isHidden = empty && !busy
        none.isHidden = !empty || busy
        how.isHidden = !empty || busy
        plan = HistoryPane.Plan(dates: entries.map(\.date), row: RecordingRow.height, now: HistoryPane.now())
        // The one being written is at the head of the list, above the days.
        lead = HistoryPane.Plan.lead + (busy ? RecordingRow.height : 0)
        heads.values.forEach { $0.removeFromSuperview() }
        heads = [:]

        // A recording that is still there keeps its row, so that it can travel to its new place.
        let moving = Motion.on && window != nil
        var was: [String: CGRect] = [:]
        for row in live.values {
            guard let id = row.recording?.id else { continue }
            spare.updateValue(row, forKey: id)?.removeFromSuperview()
            was[id] = row.frame
        }
        live = [:]
        needsLayout = true
        layoutSubtreeIfNeeded()
        for (id, row) in spare {
            if moving, !entries.contains(where: { $0.id == id }) { Motion.remove(row) } else { row.removeFromSuperview() }
        }
        spare = [:]
        // Nothing that was deleted is kept on a row nobody sees.
        idle.forEach { $0.removeFromSuperview() }
        idle = []
        guard moving, !old.isEmpty || entries.count == 1 else { return }
        // A list that has become shorter can show a place that was out of sight: what was there is seen to go.
        let seen = scroll.isHidden ? .zero : scroll.contentView.bounds
        for (index, y) in oldPlan.rows.enumerated() where oldLead + y < seen.maxY && oldLead + y + RecordingRow.height > seen.minY {
            let gone = old[index]
            guard was[gone.id] == nil, !entries.contains(where: { $0.id == gone.id }) else { continue }
            let row = make()
            row.set(gone, today: now.today)
            row.frame = CGRect(x: 0, y: oldLead + y, width: list.bounds.width, height: RecordingRow.height)
            row.layoutSubtreeIfNeeded()
            Motion.remove(row)
        }
        for row in live.values {
            guard let id = row.recording?.id else { continue }
            if let old = was[id] {
                Motion.travel(row, from: old)
            } else if let index = old.firstIndex(where: { $0.id == id }) {
                // It was in the list, too far off to be seen.
                Motion.travel(row, from: row.frame.offsetBy(dx: 0, dy: oldLead + oldPlan.rows[index] - row.frame.minY))
            } else {
                Motion.enter(row, from: -8, after: 0.1)
            }
        }
    }

    /// How far above and below what is seen rows are kept, and made while nothing else goes on.
    private var reach: CGFloat { plan.rows.count <= Self.few ? list.bounds.height : scroll.contentView.bounds.height }

    /// Makes ready some of what the Mac asks for: a few rows at a time, which nobody notices.
    private func prepare(_ wanted: CGRect) -> CGRect {
        let seen = scroll.contentView.bounds
        let ready = list.preparedContentRect.intersects(seen) ? list.preparedContentRect.union(seen) : seen
        let next = wanted.intersection(ready.insetBy(dx: 0, dy: -4 * RecordingRow.height)).intersection(seen.insetBy(dx: 0, dy: -reach)).union(seen)
        place(in: next)
        return next
    }

    /// Makes the rows that can be seen, or are about to be, and lets go of the ones far from there.
    private func place(in coming: CGRect? = nil) {
        guard let listed else { return }
        let tall = RecordingRow.height
        // A little more than can be seen, and all that was made ready round it.
        var area = scroll.contentView.bounds.insetBy(dx: 0, dy: -2 * tall)
        let near = area.insetBy(dx: 0, dy: -reach)
        let ready = coming ?? list.preparedContentRect
        if ready.intersects(area) { area = area.union(ready) }
        func lies(_ y: CGFloat, _ height: CGFloat, in area: CGRect) -> Bool { whole || y + lead + height > area.minY && y + lead < area.maxY }
        for (index, day) in plan.days.enumerated() {
            guard lies(day.y, HistoryPane.Plan.heading, in: near.union(area)) else {
                heads.removeValue(forKey: index)?.removeFromSuperview()
                continue
            }
            guard heads[index] != nil || lies(day.y, HistoryPane.Plan.heading, in: area) else { continue }
            head(index)
        }
        for index in Array(live.keys) where !lies(plan.rows[index], tall, in: near.union(area)) {
            guard let row = live.removeValue(forKey: index) else { continue }
            if row.isAtRest { idle.append(row) } else { row.removeFromSuperview() }
        }
        for (index, y) in plan.rows.enumerated() where lies(y, tall, in: near.union(area)) {
            let kept = live[index] ?? spare.removeValue(forKey: listed.entries[index].id)
            guard kept != nil || lies(y, tall, in: area) else { continue }
            show(index, on: kept ?? idle.popLast() ?? farthest(from: area) ?? make())
        }
        for row in idle where !row.isHidden { row.isHidden = true }
        makeRest(after: 0)
    }

    /// The row farthest from what is seen, when it is out of `area` and nothing is left on it: a scroll that comes
    /// before every row is made takes it, and it is made again later.
    private func farthest(from area: CGRect) -> RecordingRow? {
        func distance(_ index: Int) -> CGFloat { abs(plan.rows[index] + lead + RecordingRow.height / 2 - area.midY) }
        guard !whole, let index = live.keys.max(by: { distance($0) < distance($1) }), let row = live[index],
              !row.frame.intersects(area), row.isAtRest else { return nil }
        live[index] = nil
        return row
    }

    private func scrolled() {
        // With every row there and staying, there is nothing to do.
        guard plan.rows.count > Self.few || live.count < plan.rows.count || heads.count < plan.days.count else { return }
        place()
        makeRest(after: 0.1)
    }

    /// Puts a recording on a row, and the row in its place.
    private func show(_ index: Int, on row: RecordingRow) {
        guard let listed else { return }
        live[index] = row
        row.frame = CGRect(x: 0, y: lead + plan.rows[index], width: list.bounds.width, height: RecordingRow.height)
        row.set(listed.entries[index], today: listed.today)
        if row.isHidden { row.isHidden = false }
    }

    private func head(_ index: Int) {
        let head = heads[index] ?? Make.heading(plan.days[index].title)
        head.frame = CGRect(x: Look.edge, y: lead + plan.days[index].y + 8, width: list.bounds.width - Look.edge * 2 - 80, height: 14)
        guard heads[index] == nil else { return }
        heads[index] = head
        list.addSubview(head)
    }

    /// Goes on with the rows that are still to be made. While the list is scrolled they wait until it is left alone.
    private func makeRest(after seconds: TimeInterval) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(makeNext), object: nil)
        perform(#selector(makeNext), with: nil, afterDelay: seconds, inModes: [.default])
    }

    /// Makes one of the rows next to the ones that are there, the nearest first, and then the next: one at a time, so
    /// that whatever else comes up does not wait.
    @objc private func makeNext() {
        guard !isHidden, window != nil else { return }
        let seen = scroll.contentView.bounds
        let (top, end) = (seen.minY - reach - lead, seen.maxY + reach - lead)
        let missing = plan.rows.indices.filter { live[$0] == nil && plan.rows[$0] + RecordingRow.height > top && plan.rows[$0] < end }
        let middle = seen.midY - lead
        guard let next = missing.min(by: { abs(plan.rows[$0] - middle) < abs(plan.rows[$1] - middle) }) else {
            for (index, day) in plan.days.enumerated() where heads[index] == nil && day.y + HistoryPane.Plan.heading > top && day.y < end { head(index) }
            return
        }
        let row = idle.popLast() ?? make()
        show(next, on: row)
        // Drawn now, and not when it comes into sight.
        row.layoutSubtreeIfNeeded()
        row.displayIfNeeded()
        makeRest(after: 0)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        makeRest(after: 0)
    }

    private func make() -> RecordingRow {
        let row = RecordingRow()
        row.onOpen = { RecordingWindow.shared.open($0) }
        row.onMenu = { [weak self] recording, event, view in
            guard let self else { return }
            NSMenu.popUpContextMenu(self.menu(for: recording), with: event, for: view)
        }
        list.addSubview(row)
        return row
    }

    func menu(for recording: Recording) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem("Open") { RecordingWindow.shared.open(recording) })
        menu.addItem(ActionItem("Copy") { Typist.copy(recording.text) })
        menu.addItem(.separator())
        let save = NSMenuItem(title: "Save As", action: nil, keyEquivalent: "")
        let kinds = NSMenu()
        kinds.autoenablesItems = false
        Recordings.shared.saveItems(for: recording) { [weak self] in self?.window }.forEach { kinds.addItem($0) }
        save.submenu = kinds
        menu.addItem(save)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Delete") { Recordings.shared.remove(recording.id) })
        return menu
    }

    /// Asks before every recording's words go.
    func confirmClear() {
        guard App.scratchHome == nil else {
            Recordings.shared.clear()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Clear the recordings?"
        alert.informativeText = "The words Dotspeak wrote down from them go. The recordings themselves stay where they are."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let finish: (NSApplication.ModalResponse) -> Void = { answer in
            if answer == .alertFirstButtonReturn { Recordings.shared.clear() }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    override func layout() {
        super.layout()
        placeHead()
        card.frame = CGRect(x: Look.edge, y: stripTop, width: bounds.width - Look.edge * 2, height: strip)
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        working.frame = CGRect(x: 0, y: 10, width: bounds.width, height: RecordingRow.height)
        clear.frame = CGRect(x: bounds.width - Look.edge - clear.fitting, y: lead + 7, width: clear.fitting, height: TextButton.height)
        list.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(lead + plan.height + 16, scroll.frame.height))
        place()
        let y = max(((bounds.height - top - 60) / 2).rounded(), 12) + top
        none.frame = CGRect(x: 0, y: y, width: bounds.width, height: 26)
        how.frame = CGRect(x: 16, y: y + 32, width: bounds.width - 32, height: 18)
    }
}

/// The words of a recording as they are read: a paragraph at a time, with the time it begins beside it and a
/// hairline under it. The times are drawn beside the text and are no part of it, so what is selected and
/// copied is the words alone.
final class StampedText: NSTextView {
    /// When each paragraph begins, as it is written. Empty when that is not known.
    var stamps: [String] = [] { didSet { needsDisplay = true } }
    /// How much room the times have before the words.
    var gutter: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        if let layoutManager, textContainer != nil {
            let text = string as NSString
            let origin = textContainerOrigin
            let ink: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: Look.tertiary.ns()]
            var index = 0
            var ranges: [NSRange] = []
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { piece, range, _, _ in
                if piece?.trimmingCharacters(in: .whitespaces).isEmpty == false { ranges.append(range) }
            }
            for range in ranges {
                defer { index += 1 }
                let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                guard glyphs.length > 0 else { continue }
                let first = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let last = layoutManager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
                guard origin.y + last.maxY + 14 >= dirtyRect.minY, origin.y + first.minY <= dirtyRect.maxY else { continue }
                if index < stamps.count {
                    (stamps[index] as NSString).draw(at: CGPoint(x: origin.x, y: origin.y + first.minY + 2), withAttributes: ink)
                }
                guard index < ranges.count - 1 else { continue }
                Look.line.ns().setFill()
                CGRect(x: origin.x + gutter, y: (origin.y + last.maxY + 9).rounded(), width: max(bounds.width - origin.x * 2 - gutter, 0), height: 1).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

/// A recording's words in a window of their own, to read, copy and save.
@MainActor
final class RecordingWindow: NSObject, NSWindowDelegate {
    static let shared = RecordingWindow()

    static let size = CGSize(width: 620, height: 560)

    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
    }

    /// The window's content, laid out by hand as the window is resized.
    final class Root: FlippedView {
        var onLayout: () -> Void = {}
        override func layout() {
            super.layout()
            onLayout()
        }
    }

    private let panel: Panel
    let root = Root()
    /// The window's display: how many words, and how long the recording runs.
    let board = Board(pitch: 4, rows: 11)
    let title = Make.label(size: 16, weight: .semibold, color: Look.text)
    let facts = Make.label(size: 12, color: Look.tertiary)
    private let scroll = NSScrollView()
    let words = StampedText()
    let save = QuietButton("Save As…", symbol: "chevron.down")
    let copy = LitButton("Copy")
    private let rules = [Make.rule(), Make.rule()]
    private(set) var recording: Recording?

    private override init() {
        panel = Panel(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.title = "Recording"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = Look.card.ns()
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.minSize = CGSize(width: 420, height: 320)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = root
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.close() }
        root.wantsLayer = true
        root.layer?.backgroundColor = Look.card.cg()
        rules.forEach { root.layer?.addSublayer($0) }
        // The words begin clear of the window's close button.
        board.inset = 11

        words.isEditable = false
        words.isSelectable = true
        words.drawsBackground = false
        words.textContainerInset = NSSize(width: 24, height: 12)
        words.isVerticallyResizable = true
        words.isHorizontallyResizable = false
        words.autoresizingMask = [.width]
        words.textContainer?.widthTracksTextView = true
        words.textContainer?.lineFragmentPadding = 0
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = words
        for view in [board, title, facts, scroll, save, copy] as [NSView] { root.addSubview(view) }
        root.onLayout = { [weak self] in self?.layOut() }
        copy.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Typist.copy(recording.text)
            self.copy.title = "Copied"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                MainActor.assumeIsolated { self?.copy.title = "Copy" }
            }
        }
        save.action = { [weak self] in
            guard let self, let recording = self.recording else { return }
            Make.popUp(self.saveItems(for: recording), under: self.save)
        }
    }

    var isOpen: Bool { panel.isVisible }

    func saveItems(for recording: Recording) -> [NSMenuItem] {
        Recordings.shared.saveItems(for: recording) { [weak self] in self?.panel }
    }

    /// The words as they are shown: easy to read at length, and set in from the edge when their times are beside them.
    static func styled(_ text: String, gutter: CGFloat = 0) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.firstLineHeadIndent = gutter
        style.headIndent = gutter
        return NSAttributedString(string: text, attributes: [.font: Look.font(14), .foregroundColor: Look.text.ns(), .paragraphStyle: style])
    }

    /// When each paragraph of a recording begins, in seconds: a paragraph begins where the line of the
    /// subtitles that holds its first words does. Empty when the lines and the paragraphs do not match up.
    nonisolated static func starts(of recording: Recording) -> [Double] {
        let paragraphs = recording.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let lines = recording.lines
        guard !lines.isEmpty, !paragraphs.isEmpty else { return [] }
        func letters(_ text: String) -> Int { text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count }
        var starts: [Double] = []
        var line = 0
        var spent = 0
        for paragraph in paragraphs {
            guard line < lines.count else { return [] }
            starts.append(lines[line].start)
            var need = letters(paragraph)
            while need > 0, line < lines.count {
                let has = letters(lines[line].text) - spent
                if has <= need {
                    need -= has
                    line += 1
                    spent = 0
                } else {
                    spent += need
                    need = 0
                }
            }
        }
        return starts
    }

    /// What the display says of a recording: how many words, and how long it runs.
    static func word(for recording: Recording) -> (word: String, side: String) {
        ("\(recording.words) \(recording.words == 1 ? "WORD" : "WORDS")", Recordings.stamp(recording.seconds))
    }

    func open(_ recording: Recording) {
        self.recording = recording
        title.stringValue = recording.name
        facts.stringValue = [Words.when(recording.date, now: HistoryPane.now()), "Written down by \(recording.model)"].joined(separator: " · ")
        let says = Self.word(for: recording)
        board.set(says.word, side: says.side)
        let stamps = Self.starts(of: recording).map(Recordings.stamp)
        let gutter: CGFloat = stamps.isEmpty ? 0 : (recording.seconds >= 3600 ? 68 : 56)
        words.gutter = gutter
        words.stamps = stamps
        words.textStorage?.setAttributedString(Self.styled(recording.text, gutter: gutter))
        words.scroll(.zero)
        if MainWindow.offScreen {
            panel.setFrameOrigin(CGPoint(x: -30000, y: -30000))
            panel.orderFrontRegardless()
        } else {
            if !panel.isVisible { place() }
            panel.makeKeyAndOrderFront(nil)
        }
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
    }

    func close() {
        panel.orderOut(nil)
        recording = nil
    }

    /// Beside the middle of the main window's screen.
    private func place() {
        let screen = MainWindow.shared.window.screen ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        panel.setFrameOrigin(CGPoint(x: (area.midX - panel.frame.width / 2).rounded(), y: (area.midY - panel.frame.height / 2).rounded()))
    }

    private func layOut() {
        let bounds = root.bounds
        let inset: CGFloat = 24
        board.frame = CGRect(x: 0, y: 0, width: bounds.width, height: board.tall)
        let under = board.tall
        title.frame = CGRect(x: inset, y: under + 15, width: bounds.width - inset * 2, height: 21)
        facts.frame = CGRect(x: inset, y: under + 40, width: bounds.width - inset * 2, height: 16)
        let top = under + 68
        let foot: CGFloat = 50
        scroll.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top - foot, 40))
        withoutAnimation {
            rules[0].frame = CGRect(x: inset, y: top - 1, width: max(bounds.width - inset * 2, 0), height: 1)
            rules[1].frame = CGRect(x: 0, y: scroll.frame.maxY, width: bounds.width, height: 1)
        }
        let y = bounds.height - 11 - LitButton.height
        let wide = max(copy.fitting, 72)
        copy.frame = CGRect(x: bounds.width - inset - wide, y: y, width: wide, height: LitButton.height)
        save.frame = CGRect(x: copy.frame.minX - 8 - save.fitting, y: y, width: save.fitting, height: QuietButton.height)
    }

    func windowWillClose(_ notification: Notification) {
        recording = nil
    }
}
