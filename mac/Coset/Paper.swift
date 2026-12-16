import AppKit
import PDFKit
import SwiftUI

final class PaperView: PDFView {
    weak var project: Project?
    var displayed: Data?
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
    func replace(_ data: Data?) {
        guard data != displayed else { return }
        guard let data, let doc = PDFDocument(data: data), doc.pageCount > 0 else {
            if data == nil {
                document = nil
                displayed = nil
                report()
            }
            return
        }
        let offset = documentView?.enclosingScrollView?.contentView.bounds.origin
        let oldScale = scaleFactor
        let hadPage = document != nil
        applying = true
        displayed = data
        document = doc
        if fitWidth { fit() } else { scaleFactor = oldScale }
        layoutDocumentView()
        let dest = hadPage ? (offset ?? .zero) : .zero
        restore(dest)
        // PDFKit completes layout on a later pass. Pin the reading position
        // through that pass rather than letting it center a new document.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.document === doc else { return }
            self.restore(dest)
        }
        applying = false
        report()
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
    private func report() {
        guard !applying, !pendingUpdate, project != nil else { return }
        pendingUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let p = self.project else { return }
            self.pendingUpdate = false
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
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 1.1
            flash.animator().alphaValue = 0
        }) { flash.removeFromSuperview() }
    }
    override func mouseDown(with event: NSEvent) {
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
    func makeNSView(context: Context) -> PaperView {
        let view = PaperView()
        view.configure(project)
        project.preview = view
        return view
    }
    func updateNSView(_ view: PaperView, context: Context) { view.replace(project.lastPDF) }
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
        v.subviews.forEach { $0.removeFromSuperview() }
        let child: NSView
        if url.pathExtension.lowercased() == "pdf" {
            let pdf = PaperView(frame: v.bounds)
            pdf.configure(nil)
            pdf.replace(try? Data(contentsOf: url))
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
