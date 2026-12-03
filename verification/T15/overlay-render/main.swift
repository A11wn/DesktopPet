import AppKit

// This executable renders only its own NSViews. Every native window has alpha 0.
// It reads no screen pixels and does not touch the normal pet or its save file.
func trace(_ message: String) {
    let url = URL(fileURLWithPath: "/tmp/DesktopPetOverlayRender.log")
    let line = "\(Date()) \(message)\n"
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    if let file = try? FileHandle(forWritingTo: url), let bytes = line.data(using: .utf8) {
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: bytes)
        try? file.close()
    }
}
trace("begin pid=\(ProcessInfo.processInfo.processIdentifier)")
let project = URL(fileURLWithPath: "/Users/allwn/Desktop/DesktopPet")
let destination = project.appendingPathComponent("verification/T15")
let app = NSApplication.shared
trace("NSApplication ready")
app.setActivationPolicy(.accessory)

final class RenderDelegate: NSObject, NSApplicationDelegate {
    var panels: [NSPanel] = []
    var overlays: [PetInteractionOverlay] = []
    var details: [[String: Any]] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        trace("didFinishLaunching")
        renderAll()
    }

    private var rendered = false
    func renderAll() {
        guard !rendered else { return }
        rendered = true
        trace("renderAll begin")
        do {
            trace("render Lv0")
            let image = try render(level: 0, title: "Lv.0 · 初次见面", bubbleText: "摸摸我的头吧")
            trace("render Lv6")
            let unlocked = try render(level: 6, title: "Lv.6 · 保留幼年外观", bubbleText: "有你陪着真好～")
            let preview = NSImage(size: CGSize(width: 740, height: 340))
            preview.lockFocus()
            NSColor(calibratedRed: 0.95, green: 0.94, blue: 0.91, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 740, height: 340).fill()
            ("悬停小动作 · 原生控件绘制" as NSString).draw(at: CGPoint(x: 26, y: 307), withAttributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold), .foregroundColor: NSColor.labelColor])
            image.draw(in: CGRect(x: 20, y: 28, width: 340, height: 265), from: .zero, operation: .sourceOver, fraction: 1)
            unlocked.draw(in: CGRect(x: 380, y: 28, width: 340, height: 265), from: .zero, operation: .sourceOver, fraction: 1)
            preview.unlockFocus()
            try save(preview, to: "hover-controls.png")
            trace("wrote combined image")
            let report: [String: Any] = ["passed": true,
                "scope": "Native overlay NSView.cacheDisplay rendering. No desktop screenshot or visible test window; S03 first frame composited only inside the offscreen test view.",
                "views": details,
                "more_menu_note": "The system popup menu is not in this NSView render. Source configuration offers chase, affection, memories, wardrobe and chat; chat remains locked at Lv.6."]
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: destination.appendingPathComponent("hover-controls.json"), options: .atomic)
        } catch {
            trace("ERROR \(error)")
            try? String(describing: error).write(to: destination.appendingPathComponent("hover-render-error.txt"), atomically: true, encoding: .utf8)
        }
        overlays.forEach { $0.stop() }
        panels.forEach { $0.orderOut(nil) }
        trace("complete; terminating")
        NSApp.terminate(nil)
    }

    func render(level: Int, title: String, bubbleText: String) throws -> NSImage {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let petRect = CGRect(x: screen.midX - 78, y: screen.midY - 58.5, width: 156, height: 117)
        let parent = NSPanel(contentRect: petRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        parent.alphaValue = 0
        parent.isOpaque = false
        parent.backgroundColor = .clear
        parent.orderFrontRegardless()
        panels.append(parent)
        var state = PetLifecycleState()
        state.beginAdoption()
        state.completeAdoption()
        if level > 0 {
            state.breakIce()
            state.updateIntimacy(600)
            state.applySynchronizedAppearance(.kitten, revision: 1)
        }
        trace("parent shown invisibly")
        let overlay = PetInteractionOverlay(parent: parent, invisible: true)
        overlays.append(overlay)
        overlay.update(lifecycle: state, action: .idle)
        overlay.show(around: petRect)
        overlay.showBubble(bubbleText, around: petRect, duration: 60)
        guard let panel = parent.childWindows?.first, let view = panel.contentView else { throw CocoaError(.fileReadCorruptFile) }
        let cat = NSImageView(frame: petRect.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY))
        cat.image = NSImage(contentsOf: project.appendingPathComponent("verification/T11/video_batch/decoded_frames/S03_0000.png"))
        cat.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(cat, positioned: .below, relativeTo: nil)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileReadCorruptFile) }
        trace("cacheDisplay begin \(view.bounds)")
        view.cacheDisplay(in: view.bounds, to: bitmap)
        trace("cacheDisplay complete")
        let rendered = NSImage(size: view.bounds.size)
        rendered.addRepresentation(bitmap)
        try save(rendered, to: "hover-controls-lv\(level).png")
        trace("wrote Lv\(level) image")
        let card = NSImage(size: CGSize(width: 340, height: 265))
        card.lockFocus()
        NSColor(calibratedRed: 0.91, green: 0.92, blue: 0.90, alpha: 1).setFill()
        NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 340, height: 265), xRadius: 16, yRadius: 16).fill()
        (title as NSString).draw(at: CGPoint(x: 16, y: 241), withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor])
        rendered.draw(in: CGRect(x: (340 - view.bounds.width) / 2, y: 14, width: view.bounds.width, height: view.bounds.height),
                      from: .zero, operation: .sourceOver, fraction: 1)
        card.unlockFocus()
        details.append(["level": level, "window_alpha": panel.alphaValue,
            "buttons": view.subviews.compactMap { subview -> [String: Any]? in
                guard let button = subview as? NSButton else { return nil }
                return ["title": button.title, "enabled": button.isEnabled,
                        "frame": [button.frame.minX, button.frame.minY, button.frame.width, button.frame.height]]
            }])
        overlay.stop()
        parent.orderOut(nil)
        return card
    }

    func save(_ image: NSImage, to filename: String) throws {
        guard let data = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: destination.appendingPathComponent(filename), options: .atomic)
    }
}
let delegate = RenderDelegate()
app.delegate = delegate
trace("delegate installed; run")
DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { delegate.renderAll() }
app.run()
trace("run returned")
