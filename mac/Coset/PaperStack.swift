import AppKit
import PDFKit

/// PDFKit can draw one page using multiple asynchronous tiles. A bounding
/// rectangle alone can hide a hole between tiles. Subtract each covered area.
struct PaperTiles {
    private var tiles: [ObjectIdentifier: [CGRect]] = [:]
    mutating func add(_ id: ObjectIdentifier, _ area: CGRect) {
        guard !area.isEmpty, !area.isInfinite else { return }
        tiles[id, default: []].append(area)
    }
    func covers(_ id: ObjectIdentifier, _ area: CGRect) -> Bool {
        guard let rectangles = tiles[id] else { return false }
        var pending = [area]
        for rect in rectangles {
            var next = [CGRect]()
            for part in pending {
                let hit = rect.intersection(part)
                if hit.isEmpty {
                    next.append(part)
                    continue
                }
                if hit.minX > part.minX {
                    next.append(part.divided(atDistance: hit.minX - part.minX, from: .minXEdge).slice)
                }
                if hit.maxX < part.maxX {
                    next.append(part.divided(atDistance: part.maxX - hit.maxX, from: .maxXEdge).slice)
                }
                if hit.minY > part.minY {
                    next.append(CGRect(x: hit.minX, y: part.minY, width: hit.width, height: hit.minY - part.minY))
                }
                if hit.maxY < part.maxY {
                    next.append(CGRect(x: hit.minX, y: hit.maxY, width: hit.width, height: part.maxY - hit.maxY))
                }
            }
            if next.isEmpty { return true }
            pending = next
        }
        return false
    }
}

/// Keep the old PDFKit surface intact while the next paper draws behind it.
/// At most one replacement is being rendered. A burst of new results keeps
/// only the newest queued data, so a busy editor can still make progress.
final class PaperStack: NSView {
    private weak var project: Project?
    private(set) var front = PaperView()
    private(set) var staging: PaperView?
    let surface = PageSurface()
    private var stagingVersion = 0
    private var position: PaperView.Reading?
    private var queued: Data?
    private var lastReset: DispatchTime?
    private var resetHold: DispatchWorkItem?
    private var tiles = PaperTiles()
    private var check: DispatchWorkItem?
    private var deadline: DispatchWorkItem?
    #if COSET_QA
        var onStage: ((PaperView) -> Void)?
        private(set) var readySwaps = 0
        private(set) var fallbackSwaps = 0
    #endif

    init(project: Project) {
        self.project = project
        super.init(frame: .zero)
        wantsLayer = true
        project.preview = front
        front.configure(project)
        attach(front)
    }
    required init?(coder: NSCoder) { fatalError("No storyboard") }
    private func attach(_ view: PaperView) {
        view.frame = bounds
        view.wantsLayer = true
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: nil)
    }
    private func newView() -> PaperView {
        let view = PaperView(frame: bounds)
        view.configure(nil)
        attach(view)
        return view
    }

    /// A branch reset and an offscreen replacement can arrive before a
    /// queued tile has drawn. Both must detach the old view as one unit.
    private func install(_ next: PaperView) {
        let old = front
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: old) == true
        next.project = project
        next.tileDrawn = nil
        front = next
        project?.preview = next
        project?.reading.paperReady(next)
        old.retire()
        if hadFocus { window?.makeFirstResponder(next) }
    }

    // PDFKit keeps analyzing a document even after it has left the view.
    // When a sequence of resets would open throwaway papers, keep just the
    // latest one. A first switch and ordinary live updates never wait.
    private func coalesceResets() {
        let now = DispatchTime.now()
        let previous = lastReset
        lastReset = now
        guard let previous, now < previous + .milliseconds(250) else { return }
        let resume = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.resetHold = nil
            let latest = self.queued
            self.queued = nil
            if let latest { self.update(latest) }
        }
        resetHold = resume
        DispatchQueue.main.asyncAfter(deadline: now + .milliseconds(120), execute: resume)
    }

    func update(_ data: Data?) {
        guard let data else {
            surface.clear()
            guard front.document != nil || queued != nil else { return }
            discard()
            coalesceResets()
            if front.document != nil {
                install(newView())
                front.report()
            }
            return
        }
        let version = project?.pdfVersion ?? 0
        let map = project?.lastPDF == data ? project?.readingMap : nil
        guard version >= surface.version else { return }
        if resetHold != nil {
            queued = data
            return
        }
        if data == front.displayed {
            if surface.version >= 0 { surface.clear() }
            if front.map !== map {
                front.map = map
                project?.reading.paperReady(front)
            }
            if staging != nil { discard() }
            return
        }
        if let staging {
            if staging.displayed == data {
                staging.map = map
                stagingVersion = version
            }
            queued = staging.displayed == data ? nil : data
            return
        }
        guard front.document != nil else {
            surface.clear()
            front.map = map
            front.load(data)
            project?.reading.paperReady(front)
            return
        }
        let next = newView()
        next.map = map
        guard window != nil, bounds.width > 1, bounds.height > 1 else {
            surface.clear()
            next.load(data, at: front.reading)
            guard next.document != nil else {
                next.retire()
                return
            }
            project?.reading.reflow(from: front, to: next)
            install(next)
            next.report()
            return
        }
        staging = next
        stagingVersion = version
        let reading = front.reading
        position = reading
        next.tileDrawn = { [weak self, weak next] id, area, scale in
            guard let self, let next, self.staging === next, scale + 0.01 >= next.scaleFactor else { return }
            self.tiles.add(id, area)
            self.scheduleCheck()
        }
        next.load(data, at: reading)
        guard next.document != nil else {
            discard()
            return
        }
        next.layoutSubtreeIfNeeded()
        project?.reading.reflow(from: front, to: next)
        #if COSET_QA
            onStage?(front)
        #endif
        // PDFKit can finish its first scroll layout on the following run loop.
        DispatchQueue.main.async { [weak self, weak next] in
            guard let self, let next, self.staging === next else { return }
            self.align(next, to: self.front.reading)
        }
        // Occluded windows and some nonstandard PDF crop boxes can prevent
        // PDFKit reporting a complete visible region. Do not stall indefinitely.
        let limit = DispatchWorkItem { [weak self, weak next] in
            guard let self, let next, self.staging === next else { return }
            self.present(next, timeout: true)
        }
        deadline = limit
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: limit)
    }
    private func align(_ view: PaperView, to reading: PaperView.Reading) {
        if position?.scale != reading.scale || position?.size != reading.size { tiles = PaperTiles() }
        position = reading
        view.align(to: reading)
        project?.reading.reflow(from: front, to: view)
        view.displayIfNeeded()
        scheduleCheck()
    }
    private func scheduleCheck() {
        guard check == nil else { return }
        // Give Core Animation a frame to publish tiles after the last callback.
        let work = DispatchWorkItem { [weak self] in
            guard let self, let next = self.staging else { return }
            self.check = nil
            self.present(next, timeout: false)
        }
        check = work
        let fps = max(60, window?.screen?.maximumFramesPerSecond ?? 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / Double(fps), execute: work)
    }
    private func drawn(_ view: PaperView) -> Bool {
        let pages = view.visiblePages
        guard !pages.isEmpty else { return false }
        return pages.allSatisfy { page in
            let visible = view.convert(view.bounds, to: page).intersection(page.bounds(for: view.displayBox))
            return visible.isEmpty || tiles.covers(ObjectIdentifier(page), visible)
        }
    }
    private func present(_ next: PaperView, timeout: Bool) {
        guard staging === next else { return }
        if surface.version > stagingVersion {
            let latest = queued
            discard()
            if let latest { update(latest) }
            return
        }
        let current = front.reading
        if current != position {
            align(next, to: current)
            if !timeout { return }
        }
        let ready = drawn(next)
        guard ready || timeout else { return }
        #if COSET_QA
            if ready { readySwaps += 1 } else { fallbackSwaps += 1 }
        #endif
        let latest = queued
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            surface.willSwap()
            next.copySelection(from: front)
            staging = nil
            install(next)
            surface.didSwap(in: self, version: stagingVersion)
        }
        discard()
        front.report()
        if let latest { update(latest) }
    }
    private func discard() {
        resetHold?.cancel()
        resetHold = nil
        check?.cancel()
        deadline?.cancel()
        check = nil
        deadline = nil
        staging?.retire()
        staging = nil
        position = nil
        queued = nil
        tiles = PaperTiles()
    }
}
