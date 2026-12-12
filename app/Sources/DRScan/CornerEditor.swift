import AppKit
import ScanCore
import SwiftUI

/// Corner editor for flatbed scans: the image with the detected quadrilateral, four draggable corner handles, a magnifier
/// loupe beside the active handle, and snapping to detected corners and edges while dragging.
///
/// - Hold ⌘ while dragging to place a corner freely (no snapping), as in Keynote and Pages.
/// - Arrow keys nudge the selected corner by one image pixel (Shift: 10). Tab / Shift-Tab or 1–4 select a corner.
/// - Return applies, Esc cancels.
/// - `scale` multiplies every control size (follow the app's zoom setting).
///
/// Self-contained: give it a CGImage (and optionally a quad you already detected); it runs detection and builds the snap
/// map in the background. `onApply` receives the perspective-corrected image and the final quad.
struct CornerEditor: View {
    let image: CGImage
    let initialQuad: FlatbedQuad?
    var scale: CGFloat = 1
    var onApply: (CGImage, FlatbedQuad) -> Void
    var onCancel: () -> Void
    /// Several documents on the glass: when set, Apply returns every outlined document (top to bottom).
    var onApplyAll: (([(CGImage, FlatbedQuad)]) -> Void)?
    /// Shows the loupe on the selected corner even when not dragging (snapshots, accessibility).
    var loupeAlwaysVisible = false

    @State private var corners: [CGPoint]          // the ACTIVE document; normalized, origin bottom-left: TL, TR, BR, BL
    @State private var others: [[CGPoint]] = []    // the other documents outlined on the glass
    @State private var resetCorners: [CGPoint]
    @State private var selected: Int = 0
    @State private var dragging: Int?
    @State private var dragOffset: CGSize = .zero
    @State private var snapKind: SnapMap.Kind?
    @State private var snapMap: SnapMap?
    @State private var detected: [FlatbedQuad] = []
    @State private var autoIndex = 0
    @State private var detecting = false
    @State private var commandDown = false
    @State private var message: String?
    @State private var displayWidth: CGFloat = 1
    @FocusState private var focused: Bool

    init(image: CGImage, initialQuad: FlatbedQuad? = nil, initialQuads: [FlatbedQuad] = [], scale: CGFloat = 1, loupeAlwaysVisible: Bool = false,
         initialSelection: Int = 0, onApply: @escaping (CGImage, FlatbedQuad) -> Void, onCancel: @escaping () -> Void,
         onApplyAll: (([(CGImage, FlatbedQuad)]) -> Void)? = nil) {
        self.image = image; self.initialQuad = initialQuad ?? initialQuads.first; self.scale = scale
        self.loupeAlwaysVisible = loupeAlwaysVisible; self.onApply = onApply; self.onCancel = onCancel; self.onApplyAll = onApplyAll
        let c = (initialQuad ?? initialQuads.first ?? .full).corners
        _corners = State(initialValue: c); _resetCorners = State(initialValue: c)
        _others = State(initialValue: initialQuads.dropFirst().map(\.corners))
        _selected = State(initialValue: max(0, min(3, initialSelection)))
    }

    // Sizes (points, before `scale`).
    private var hitSize: CGFloat { 36 * scale }          // ≥ 28 pt hit area
    private var knobSize: CGFloat { 18 * scale }
    private var loupeSize: CGFloat { 140 * scale }
    private var loupeZoom: CGFloat { 4 }
    private var snapRadius: CGFloat { 14 * scale }       // screen points

    private var quad: FlatbedQuad { FlatbedQuad(points: corners, source: .manual) }
    private var isValid: Bool { quad.isUsable }
    /// At least one outline (the active one or another) can be cut: otherwise Apply has nothing to add.
    private var anyValid: Bool { isValid || others.contains { FlatbedQuad(points: $0, source: .manual).isUsable } }

    var body: some View {
        VStack(spacing: 10 * scale) {
            canvas
            toolbar
        }
        .padding(12 * scale)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
            nudge(press.key, big: press.modifiers.contains(.shift)); return .handled
        }
        .onKeyPress(keys: [.tab]) { press in
            // Tab walks the four corners, then lets go: from the last corner it moves on to Cancel and Apply
            // (it used to be captured for ever, so the buttons could not be reached from the keyboard).
            let back = press.modifiers.contains(.shift)
            if back ? selected == 0 : selected == 3 { return .ignored }
            selected += back ? -1 : 1; return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "1234")) { press in
            if let n = Int(press.characters), (1...4).contains(n) { selected = n - 1 }; return .handled
        }
        .onModifierKeysChanged(mask: .command) { _, new in commandDown = new.contains(.command) }
        .task { await detect(applyBest: initialQuad == nil) }
        .onAppear { focused = true }
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { geo in
            let rect = fitRect(in: geo.size)
            let pts = corners.map { toView($0, rect) }
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                // Dim everything outside the documents.
                Path { p in
                    p.addRect(rect); p.addLines(pts); p.closeSubpath()
                    for o in others { p.addLines(o.map { toView($0, rect) }); p.closeSubpath() }
                }
                .fill(Color.black.opacity(0.38), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                // Other documents: dashed outline with their number; click one to edit it.
                ForEach(Array(others.enumerated()), id: \.offset) { k, o in
                    let op = o.map { toView($0, rect) }
                    Path { p in p.addLines(op); p.closeSubpath() }
                        .fill(Color.accentColor.opacity(0.06))
                        .overlay(Path { p in p.addLines(op); p.closeSubpath() }
                            .stroke(Color.accentColor.opacity(0.9), style: StrokeStyle(lineWidth: 2 * scale, dash: [8 * scale, 5 * scale])))
                        .contentShape(Path { p in p.addLines(op); p.closeSubpath() })
                        .onTapGesture { activate(k) }
                        .help("Click to adjust this document")
                    badge(docNumber(forOther: k), at: centroid(op), active: false)
                }
                if !others.isEmpty { badge(1, at: centroid(pts), active: true).allowsHitTesting(false) }
                Path { p in p.addLines(pts); p.closeSubpath() }
                    .stroke(isValid ? Color.accentColor : Color.red, style: StrokeStyle(lineWidth: 2 * scale, lineJoin: .round))
                    .allowsHitTesting(false)
                ForEach(0..<4, id: \.self) { i in handle(i, pts[i], rect: rect) }
                if let a = loupeTarget {
                    loupe(active: a, pts: pts, rect: rect)
                        .position(loupePosition(for: a, pts: pts, in: geo.size))
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "canvas")
            .onAppear { displayWidth = rect.width }
            .onChange(of: geo.size) { displayWidth = fitRect(in: geo.size).width }
        }
        .frame(minWidth: 320 * scale, minHeight: 320 * scale)
    }

    private func badge(_ n: Int, at p: CGPoint, active: Bool) -> some View {
        Text("\(n)")
            .font(.system(size: 15 * scale, weight: .bold))
            .frame(width: 30 * scale, height: 30 * scale)
            .background(Circle().fill(active ? Color.accentColor : Color.white))
            .foregroundStyle(active ? Color.white : Color.accentColor)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2 * scale))
            .shadow(radius: 2 * scale)
            .position(p)
    }

    private func centroid(_ p: [CGPoint]) -> CGPoint {
        CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(max(p.count, 1)), y: p.map(\.y).reduce(0, +) / CGFloat(max(p.count, 1)))
    }

    private func docNumber(forOther k: Int) -> Int { k + 2 }

    /// Make another document the active one (the current one goes back to the list).
    private func activate(_ k: Int) {
        guard others.indices.contains(k) else { return }
        let next = others.remove(at: k)
        others.insert(corners, at: k)
        corners = next; resetCorners = next; selected = 0
    }

    private var loupeTarget: Int? { dragging ?? (loupeAlwaysVisible ? selected : nil) }

    private func handle(_ i: Int, _ p: CGPoint, rect: CGRect) -> some View {
        let active = dragging == i || selected == i
        let snapped = dragging == i && snapKind != nil
        return ZStack {
            Circle().fill(Color.white.opacity(0.001)).frame(width: hitSize, height: hitSize)   // hit area
            Circle()
                .fill(snapped ? Color.green.opacity(0.85) : (active ? Color.accentColor : Color.white.opacity(0.9)))
                .overlay(Circle().strokeBorder(active ? Color.white : Color.accentColor, lineWidth: 2 * scale))
                .frame(width: knobSize * (active ? 1.15 : 1), height: knobSize * (active ? 1.15 : 1))
                .shadow(color: .black.opacity(0.35), radius: 2 * scale)
        }
        .contentShape(Circle().size(width: hitSize, height: hitSize))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.cornerNames[i]))
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected == i ? .isSelected : [])
        .accessibilityAction { selected = i }
        .accessibilityAction(named: Text("Move left")) { selected = i; nudge(.leftArrow, big: false) }
        .accessibilityAction(named: Text("Move right")) { selected = i; nudge(.rightArrow, big: false) }
        .accessibilityAction(named: Text("Move up")) { selected = i; nudge(.upArrow, big: false) }
        .accessibilityAction(named: Text("Move down")) { selected = i; nudge(.downArrow, big: false) }
        .position(p)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("canvas"))
                .onChanged { v in
                    if dragging != i {
                        dragging = i; selected = i
                        dragOffset = CGSize(width: p.x - v.startLocation.x, height: p.y - v.startLocation.y)
                    }
                    let target = CGPoint(x: v.location.x + dragOffset.width, y: v.location.y + dragOffset.height)
                    move(i, toView: target, rect: rect)
                }
                .onEnded { _ in dragging = nil; snapKind = nil }
        )
        .help("Drag to move this corner. Hold ⌘ to turn snapping off. Arrow keys nudge (Shift: 10 px).")
    }

    private func move(_ i: Int, toView v: CGPoint, rect: CGRect) {
        var n = CGPoint(x: (v.x - rect.minX) / rect.width, y: 1 - (v.y - rect.minY) / rect.height)
        n.x = min(max(n.x, 0), 1); n.y = min(max(n.y, 0), 1)
        let freePlacement = commandDown || NSEvent.modifierFlags.contains(.command)
        if !freePlacement, let map = snapMap {
            let pxPerPoint = Double(image.width) / Double(max(rect.width, 1))
            if let s = map.snap(n, radius: Double(snapRadius) * pxPerPoint) { n = s.point; snapKind = s.kind } else { snapKind = nil }
        } else {
            snapKind = nil
        }
        corners[i] = n
    }

    // MARK: Loupe

    private func loupe(active i: Int, pts: [CGPoint], rect: CGRect) -> some View {
        let c = pts[i], L = loupeSize, z = loupeZoom
        // Image drawn at `z`× the on-screen size, shifted so the active corner sits in the centre.
        let local = pts.map { CGPoint(x: ($0.x - c.x) * z + L / 2, y: ($0.y - c.y) * z + L / 2) }
        return ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor)
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: rect.width * z, height: rect.height * z)
                .offset(x: L / 2 - (c.x - rect.minX) * z, y: L / 2 - (c.y - rect.minY) * z)
            Path { p in p.addLines(local); p.closeSubpath() }
                .stroke(Color.accentColor.opacity(0.9), lineWidth: 1.5 * scale)
            Path { p in   // crosshair
                p.move(to: CGPoint(x: L / 2 - 10 * scale, y: L / 2)); p.addLine(to: CGPoint(x: L / 2 + 10 * scale, y: L / 2))
                p.move(to: CGPoint(x: L / 2, y: L / 2 - 10 * scale)); p.addLine(to: CGPoint(x: L / 2, y: L / 2 + 10 * scale))
            }
            .stroke(snapKind != nil ? Color.green : Color.red, lineWidth: 1.2 * scale)
        }
        .frame(width: L, height: L, alignment: .topLeading)   // the zoomed image is larger: pin its origin, don't centre it
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white, lineWidth: 3 * scale))
        .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 6 * scale)
        .overlay(alignment: .bottom) {
            if let k = snapKind {
                Text(k == .edge ? "edge" : "corner")
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .padding(.horizontal, 6 * scale).padding(.vertical, 2 * scale)
                    .background(Capsule().fill(Color.green))
                    .foregroundStyle(.white)
                    .offset(y: 8 * scale)
            }
        }
    }

    /// Beside the handle, preferably away from the quad's centre, never covering the handle, always inside the canvas.
    private func loupePosition(for i: Int, pts: [CGPoint], in size: CGSize) -> CGPoint {
        let cx = pts.map(\.x).reduce(0, +) / 4, cy = pts.map(\.y).reduce(0, +) / 4
        var ox = pts[i].x - cx, oy = pts[i].y - cy
        let len = max(hypot(ox, oy), 1); ox /= len; oy /= len
        let h = loupeSize / 2, d = h + hitSize * 0.5 + 6 * scale
        var best: (CGPoint, CGFloat)?
        for k in 0..<8 {
            let a = CGFloat(k) * .pi / 4
            let dx = cos(a), dy = sin(a)
            // Diagonals need √2 more distance to clear the handle with the circle's edge.
            let dd = d * (k % 2 == 1 ? 0.75 : 1)
            let p = CGPoint(x: pts[i].x + dx * dd, y: pts[i].y + dy * dd)
            guard p.x >= h, p.y >= h, p.x <= size.width - h, p.y <= size.height - h else { continue }
            let score = dx * ox + dy * oy - (dy > 0 ? 0.05 : 0)   // outward first; slight preference for above
            if best == nil || score > best!.1 { best = (p, score) }
        }
        if let b = best?.0 { return b }
        let p = CGPoint(x: pts[i].x + ox * d, y: pts[i].y + oy * d)
        return CGPoint(x: min(max(p.x, h), size.width - h), y: min(max(p.y, h), size.height - h))
    }

    // MARK: Toolbar

    private var toolbar: some View {
        VStack(spacing: 8 * scale) {
            HStack(spacing: 8 * scale) {
                Button { autoDetect() } label: { Label("Auto", systemImage: "wand.and.stars") }
                    .help(detected.count > 1 ? "Outline every detected document" : "Use the detected edges")
                    .disabled(detecting)
                Button { corners = FlatbedQuad.full.corners; message = nil } label: { Label("Full Image", systemImage: "arrow.up.left.and.arrow.down.right") }
                Button { corners = resetCorners; message = nil } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                if onApplyAll != nil {
                    Divider().frame(height: 18 * scale)
                    Button { addDocument() } label: { Label("Add Document", systemImage: "plus.rectangle.on.rectangle") }
                        .help("Outline one more document on the glass")
                    Button { removeDocument() } label: { Label("Remove", systemImage: "minus.rectangle") }
                        .disabled(others.isEmpty)
                        .help("Remove the outline being edited")
                }
                Spacer(minLength: 0)
                if detecting { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 8 * scale) {
                // An outline that cannot be cut is said in words, not only by turning red.
                Text(message ?? (isValid ? statusText : String(localized: "This outline cannot be cut: the corners cross or are too close together.")))
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(message == nil && !isValid ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                Spacer(minLength: 8 * scale)
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button { apply() } label: { Text(others.isEmpty ? "Apply" : "Add \(others.count + 1) Pages") }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(others.isEmpty ? !isValid : !anyValid)
            }
        }
        .controlSize(scale >= 1.4 ? .large : .regular)
        .font(.system(size: 13 * scale))
    }

    private var statusText: String {
        let snap = commandDown ? String(localized: "Snapping off (⌘)") : String(localized: "Corners snap to edges · hold ⌘ to place freely")
        return others.isEmpty ? snap : String(localized: "\(others.count + 1) documents · click a dashed outline to edit it · \(snap)")
    }

    // MARK: Actions

    private func detect(applyBest: Bool) async {
        detecting = true
        let img = image
        let (quads, map) = await Task.detached(priority: .userInitiated) { () -> ([FlatbedQuad], SnapMap?) in
            let q = FlatbedDetect.detect(img)
            return (q, SnapMap(image: img, quads: q))
        }.value
        detected = quads; snapMap = map; detecting = false
        if applyBest, let best = quads.first {
            corners = best.corners; resetCorners = best.corners; autoIndex = 1
            if onApplyAll != nil { others = quads.dropFirst().map(\.corners) }
        }
        if quads.isEmpty { message = String(localized: "No edges found: drag the corners, or use Full image.") }
    }

    private func autoDetect() {
        guard !detected.isEmpty else {
            message = String(localized: "No edges found: drag the corners, or use Full image.")
            return
        }
        if onApplyAll != nil {   // multi-document mode: outline everything that was detected
            corners = detected[0].corners; resetCorners = corners
            others = detected.dropFirst().map(\.corners)
            message = detected.count > 1 ? String(localized: "\(detected.count) documents detected") : nil
            return
        }
        let q = detected[autoIndex % detected.count]
        corners = q.corners
        message = detected.count > 1 ? String(localized: "Object \(autoIndex % detected.count + 1) of \(detected.count)") : nil
        autoIndex += 1
    }

    private func addDocument() {
        others.insert(corners, at: 0)
        corners = [CGPoint(x: 0.3, y: 0.7), CGPoint(x: 0.7, y: 0.7), CGPoint(x: 0.7, y: 0.3), CGPoint(x: 0.3, y: 0.3)]
        resetCorners = corners; selected = 0
        message = String(localized: "Drag the new outline's corners onto the document")
    }

    private func removeDocument() {
        guard !others.isEmpty else { return }
        corners = others.removeFirst(); resetCorners = corners; selected = 0
    }

    private func apply() {
        if let all = onApplyAll {
            // Every outlined document, top to bottom then left to right (as laid out on the glass).
            let quads = ([corners] + others).map { FlatbedQuad(points: $0, source: .manual) }.filter(\.isUsable)
            let sorted = quads.sorted { a, b in
                let ca = a.corners.map(\.y).reduce(0, +), cb = b.corners.map(\.y).reduce(0, +)
                if abs(ca - cb) > 0.4 { return ca > cb }   // higher on the glass first (y is up)
                return a.corners.map(\.x).reduce(0, +) < b.corners.map(\.x).reduce(0, +)
            }
            // An outline that cannot be cut is left out: the whole scan must never stand in for it under its name.
            let cuts = sorted.compactMap { q in FlatbedDetect.perspectiveCorrect(image, q).map { ($0, q) } }
            guard !cuts.isEmpty else { NSSound.beep(); return }
            all(cuts)
            return
        }
        let q = FlatbedQuad(points: corners, source: .manual)
        let isFull = zip(q.corners, FlatbedQuad.full.corners).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-4 }
        if isFull { onApply(image, .full); return }
        // No cut for these corners: stay in the editor rather than add the whole image with the wrong outline.
        guard q.isUsable, let out = FlatbedDetect.perspectiveCorrect(image, q) else { NSSound.beep(); return }
        onApply(out, q)
    }

    static var cornerNames: [String] {
        [String(localized: "Top left corner"), String(localized: "Top right corner"),
         String(localized: "Bottom right corner"), String(localized: "Bottom left corner")]
    }

    private func nudge(_ key: KeyEquivalent, big: Bool) {
        let px = big ? 10.0 : 1.0
        let dx = px / Double(image.width), dy = px / Double(image.height)
        var p = corners[selected]
        switch key {
        case .leftArrow: p.x -= dx
        case .rightArrow: p.x += dx
        case .upArrow: p.y += dy        // y is up in normalized coordinates
        case .downArrow: p.y -= dy
        default: return
        }
        p.x = min(max(p.x, 0), 1); p.y = min(max(p.y, 0), 1)
        corners[selected] = p
    }

    // MARK: Geometry

    /// The image fitted into the canvas, leaving room for the handles at the edges.
    private func fitRect(in size: CGSize) -> CGRect {
        let inset = hitSize / 2
        let w = max(size.width - 2 * inset, 1), h = max(size.height - 2 * inset, 1)
        let s = min(w / CGFloat(image.width), h / CGFloat(image.height))
        let iw = CGFloat(image.width) * s, ih = CGFloat(image.height) * s
        return CGRect(x: (size.width - iw) / 2, y: (size.height - ih) / 2, width: iw, height: ih)
    }

    private func toView(_ n: CGPoint, _ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + n.x * r.width, y: r.minY + (1 - n.y) * r.height)
    }
}

/// Opens the corner editor in its own window (standalone use and testing).
@MainActor
enum CornerEditorWindow {
    private static var windows: [NSWindow] = []

    static func open(image: CGImage, initialQuad: FlatbedQuad? = nil, scale: CGFloat = 1, title: String = String(localized: "Adjust Corners"),
                     onApply: @escaping (CGImage, FlatbedQuad) -> Void) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 1000), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = title
        win.isReleasedWhenClosed = false
        let close = { [weak win] in win?.close(); windows.removeAll { $0 === win } }
        win.contentView = NSHostingView(rootView: CornerEditor(image: image, initialQuad: initialQuad, scale: scale,
                                                               onApply: { img, q in onApply(img, q); close() }, onCancel: close))
        win.center()
        win.makeKeyAndOrderFront(nil)
        windows.append(win)
    }
}
