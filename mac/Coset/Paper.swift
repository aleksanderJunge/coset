import AppKit
import PDFKit
import SwiftUI

// PDFKit also asks the page to draw directly when a view leaves the
// hierarchy. A queued tile can outlive its document and has no current
// surface at that point. Avoid sending it back into the PDF renderer.
final class PaperPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        guard let owner = document else { return }
        withExtendedLifetime(owner) { super.draw(with: box, to: context) }
    }
}
private final class PaperPages: NSObject, PDFDocumentDelegate {
    static let shared = PaperPages()
    func classForPage() -> AnyClass { PaperPage.self }
}

final class PaperView: PDFView {
    weak var project: Project?
    private(set) var displayed: Data?
    struct Reading: Equatable {
        let origin: CGPoint
        let size: CGSize
        let scale: CGFloat
        let fit: Bool
    }
    var reading: Reading {
        Reading(
            origin: documentView?.enclosingScrollView?.contentView.bounds.origin ?? .zero,
            size: bounds.size, scale: scaleFactor, fit: fitWidth)
    }
    var tileDrawn: ((ObjectIdentifier, CGRect, CGFloat) -> Void)?
    // PDFKit draws page tiles concurrently. Only pass immutable geometry and
    // identity to the main queue. A draw at the old scale isn't a ready tile.
    override func draw(_ page: PDFPage, to context: CGContext) {
        let area = context.boundingBoxOfClipPath
        let scale = hypot(context.ctm.a, context.ctm.b)
        let id = ObjectIdentifier(page)
        // A canceled PDF can still have outstanding tiles on PDFKit's queue.
        guard let owner = page.document else { return }
        withExtendedLifetime(owner) { super.draw(page, to: context) }
        DispatchQueue.main.async { [weak self] in self?.tileDrawn?(id, area, scale) }
    }
    func align(to position: Reading) {
        applying = true
        fitWidth = position.fit
        if fitWidth { fit() } else if abs(scaleFactor - position.scale) > 0.0001 { scaleFactor = position.scale }
        layoutDocumentView()
        restore(position.origin)
        applying = false
        report()
    }
    func copySelection(from old: PaperView) {
        guard let source = old.document, let selected = old.currentSelection, let document,
            !selected.pages.isEmpty
        else { return }
        let restored = PDFSelection(document: document)
        for previous in selected.pages {
            let index = source.index(for: previous)
            guard index < document.pageCount, let page = document.page(at: index) else { return }
            for i in 0..<selected.numberOfTextRanges(on: previous) {
                let range = selected.range(at: i, on: previous)
                guard range.location != NSNotFound, NSMaxRange(range) <= page.numberOfCharacters,
                    let part = page.selection(for: range)
                else { return }
                restored.add(part)
            }
        }
        if restored.string == selected.string { currentSelection = restored }
    }
    private var fitWidth = true
    private var lastWidth: CGFloat = 0
    private var applying = false
    private var pendingUpdate = false
    func configure(_ project: Project?) {
        self.project = project
        displaysPageBreaks = true
        pageBreakMargins = NSEdgeInsets(top: 14, left: 16, bottom: 9, right: 16)
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        autoScales = false
        minScaleFactor = 0.15
        maxScaleFactor = 6
        backgroundColor = .pair(0xe9ebee, 0x15181b)
        setAccessibilityLabel("PDF preview")
        setAccessibilityIdentifier("coset.preview")
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)), name: .PDFViewPageChanged, object: self)
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)), name: .PDFViewScaleChanged, object: self)
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    override func layout() {
        super.layout()
        if abs(bounds.width - lastWidth) > 0.5, fitWidth && bounds.width > 90 {
            lastWidth = bounds.width
            fit()
        }
    }
    func fit() {
        guard let page = document?.page(at: 0) else { return }
        fitWidth = true
        let w = page.bounds(for: .mediaBox).width
        let next = max(minScaleFactor, min(maxScaleFactor, (bounds.width - 36) / max(1, w)))
        if abs(next - scaleFactor) > 0.001 { scaleFactor = next }
        report()
    }
    func magnify(_ factor: Double) {
        fitWidth = false
        scaleFactor *= factor
        report()
    }
    func fitPage() {
        fitWidth = false
        scaleFactor = scaleFactorForSizeToFit
        report()
    }
    func actual() {
        fitWidth = false
        scaleFactor = 1
        report()
    }
    override func magnify(with event: NSEvent) {
        fitWidth = false
        super.magnify(with: event)
    }
    /// PDFKit may still have queued tiles when a preview leaves the hierarchy.
    /// Drop its callbacks, but never clear the document out from under them.
    func retire() {
        tileDrawn = nil
        project = nil
        removeFromSuperview()
        guard let retiring = document else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            withExtendedLifetime(retiring) {}
        }
    }

    /// Each view is bound to one PDF for its entire life. A tile callback
    /// on a background queue must always see the document for its page.
    func load(_ data: Data?, at previous: Reading? = nil) {
        guard document == nil, let data, let doc = PDFDocument(data: data) else { return }
        doc.delegate = PaperPages.shared
        guard doc.pageCount > 0 else { return }
        applying = true
        displayed = data
        document = doc
        if let previous {
            align(to: previous)
        } else {
            fit()
            layoutDocumentView()
            restore(.zero)
            applying = false
            report()
        }
    }
    private func restore(_ point: CGPoint) {
        guard let scroll = documentView?.enclosingScrollView else { return }
        scroll.automaticallyAdjustsContentInsets = false
        let clip = scroll.contentView
        let target = clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size))
        clip.scroll(to: target.origin)
        scroll.reflectScrolledClipView(clip)
    }
    @objc private func changed(_ n: Notification) { report() }
    func report() {
        guard !applying, !pendingUpdate, project != nil else { return }
        pendingUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingUpdate = false
            guard let p = self.project, p.preview === self else { return }
            let count = self.document?.pageCount ?? 0
            let n = self.currentPage.flatMap { self.document?.index(for: $0) } ?? 0
            let z = Int((self.scaleFactor * 100).rounded())
            if p.pageCount != count { p.pageCount = count }
            if n >= 0 && n < count && p.page != n + 1 { p.page = n + 1 }
            if p.zoom != z { p.zoom = z }
        }
    }
    func reveal(page n: Int, y: Double) {
        guard n > 0, let page = document?.page(at: n - 1) else { return }
        let b = page.bounds(for: .mediaBox)
        let r = CGRect(x: 0, y: b.height - y - 7, width: b.width, height: 18)
        go(to: r, on: page)
        let box = convert(r, from: page)
        let flash = NSView(frame: box)
        flash.wantsLayer = true
        flash.layer?.backgroundColor = NSColor.coset.withAlphaComponent(0.19).cgColor
        addSubview(flash)
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = 1.1
                flash.animator().alphaValue = 0
            }, completionHandler: { flash.removeFromSuperview() })
    }
    override func mouseDown(with event: NSEvent) {
        (superview as? PaperStack)?.surface.clear()
        let whereInView = convert(event.locationInWindow, from: nil)
        if let project, event.modifierFlags.contains(.command) || event.clickCount == 2,
            let page = page(for: whereInView, nearest: false), let index = document?.index(for: page)
        {
            let hit = convert(whereInView, to: page)
            project.jumpToSource(page: index + 1, x: hit.x, y: page.bounds(for: .mediaBox).maxY - hit.y)
        } else {
            super.mouseDown(with: event)
        }
    }
}

struct PaperPreview: NSViewRepresentable {
    @ObservedObject var project: Project
    func makeNSView(context: Context) -> PaperStack { PaperStack(project: project) }
    func updateNSView(_ view: PaperStack, context: Context) { view.update(project.lastPDF) }
}

struct AssetViewer: NSViewRepresentable {
    let url: URL
    let revision: Int
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.setAccessibilityLabel("Project asset")
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        let id = NSUserInterfaceItemIdentifier(url.path + ":" + String(revision))
        guard v.identifier != id else { return }
        v.identifier = id
        for child in v.subviews {
            if let pdf = child as? PaperView { pdf.retire() } else { child.removeFromSuperview() }
        }
        let child: NSView
        if url.pathExtension.lowercased() == "pdf" {
            let pdf = PaperView(frame: v.bounds)
            pdf.configure(nil)
            pdf.load(try? Data(contentsOf: url))
            child = pdf
        } else if let image = NSImage(contentsOf: url) {
            let img = NSImageView(frame: v.bounds)
            img.imageScaling = .scaleProportionallyDown
            img.image = image
            child = img
        } else {
            let label = NSTextField(labelWithString: "Preview unavailable")
            label.frame = v.bounds
            label.alignment = .center
            child = label
        }
        child.autoresizingMask = [.width, .height]
        v.addSubview(child)
    }
}
