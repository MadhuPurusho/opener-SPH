import AppKit
import MetalKit
import SwiftUI
import simd

enum ParticleColorField: String, CaseIterable, Identifiable {
    case body, density, internalEnergy, speed, pressure

    var id: Self { self }
    var title: String {
        switch self {
        case .body: "Body"
        case .density: "Density"
        case .internalEnergy: "Specific internal energy"
        case .speed: "Speed"
        case .pressure: "Pressure"
        }
    }

    var unit: String {
        switch self {
        case .body: ""
        case .density: "kg/m³"
        case .internalEnergy: "J/kg"
        case .speed: "m/s"
        case .pressure: "Pa"
        }
    }

    fileprivate func value(for particle: ViewportParticle) -> Double {
        switch self {
        case .body: Double(particle.body)
        case .density: particle.density
        case .internalEnergy: particle.internalEnergy
        case .speed: particle.speed
        case .pressure: particle.pressure
        }
    }
}

struct ViewportParticle: Sendable {
    var id: UInt64
    var x: Double
    var y: Double
    var z: Double
    var density: Double
    var internalEnergy: Double
    var speed: Double
    var pressure: Double
    var body: UInt32
    var mass: Double = 1

    fileprivate var position: SIMD3<Double> { SIMD3(x, y, z) }
}

struct ParticleColorScale: Equatable, Sendable {
    let minimum: Double
    let maximum: Double
    let logarithmic: Bool
    let hasValues: Bool
    let includesExcludedValues: Bool
    private let transformedMinimum: Double
    private let transformedMaximum: Double

    init(particles: [ViewportParticle], field: ParticleColorField, logarithmic: Bool) {
        self.logarithmic = logarithmic && field != .body
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var excluded = false
        if field != .body {
            for particle in particles {
                let value = field.value(for: particle)
                guard value.isFinite, !self.logarithmic || value > 0 else {
                    excluded = true
                    continue
                }
                minimum = min(minimum, value)
                maximum = max(maximum, value)
            }
        }
        hasValues = minimum.isFinite
        includesExcludedValues = excluded
        self.minimum = hasValues ? minimum : 0
        self.maximum = hasValues ? maximum : 0
        transformedMinimum = hasValues && self.logarithmic ? log10(minimum) : self.minimum
        transformedMaximum = hasValues && self.logarithmic ? log10(maximum) : self.maximum
    }

    private static let ramp: [SIMD3<Float>] = [
        SIMD3(0.267, 0.005, 0.329), SIMD3(0.230, 0.322, 0.546),
        SIMD3(0.128, 0.567, 0.551), SIMD3(0.369, 0.789, 0.383),
        SIMD3(0.993, 0.906, 0.144)
    ]
    private static let bodyPalette: [SIMD3<Float>] = [
        SIMD3(0.42, 0.78, 0.97), SIMD3(0.99, 0.61, 0.31),
        SIMD3(0.71, 0.64, 0.99), SIMD3(0.59, 0.87, 0.61),
        SIMD3(1, 0.46, 0.66), SIMD3(0.96, 0.83, 0.36)
    ]
    private static let excluded = SIMD3<Float>(repeating: 0.67)

    static var gradientColors: [Color] { ramp.map(swiftUIColor) }
    static var excludedColor: Color { swiftUIColor(excluded) }
    static func bodyColor(_ id: UInt32) -> Color { swiftUIColor(bodyRGB(id)) }

    fileprivate static func bodyRGB(_ id: UInt32) -> SIMD3<Float> {
        bodyPalette[Int(id % UInt32(bodyPalette.count))]
    }

    fileprivate func rgb(for value: Double) -> SIMD3<Float> {
        guard value.isFinite, hasValues, !logarithmic || value > 0 else {
            return Self.excluded
        }
        let transformed = logarithmic ? log10(value) : value
        let span = transformedMaximum - transformedMinimum
        let fraction: Double
        if !span.isFinite {
            // Halve each operand before subtraction when opposite extremes would overflow.
            fraction = (transformed * 0.5 - transformedMinimum * 0.5) /
                (transformedMaximum * 0.5 - transformedMinimum * 0.5)
        } else {
            fraction = span > 0 ? (transformed - transformedMinimum) / span : 0.5
        }
        let index = Float(min(max(fraction, 0), 1)) * Float(Self.ramp.count - 1)
        let lower = min(Int(index), Self.ramp.count - 2)
        let blend = index - Float(lower)
        return Self.ramp[lower] * (1 - blend) + Self.ramp[lower + 1] * blend
    }

    private static func swiftUIColor(_ rgb: SIMD3<Float>) -> Color {
        Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
    }
}

struct ParticleViewportLegend: Equatable, Sendable {
    let field: ParticleColorField
    let scale: ParticleColorScale
    let bodyIDs: [UInt32]
    let hasMoreBodies: Bool
    let gridSpacingMeters: Double
}

struct ViewportObjectPreview: Equatable {
    struct Body: Equatable {
        let position: SIMD3<Double>
        let velocity: SIMD3<Double>
        let radius: Double
        let pointMass: Bool
    }

    let body: Body
    let others: [Body]
    let gravityDensity: Double
    let softening: Double
    let usePresetOrigin: Bool

    func trajectory() -> [SIMD3<Double>] {
        let bodies = [body] + others
        var positions = bodies.map(\.position)
        var velocities = bodies.map(\.velocity)
        guard positions.allSatisfy(\.allFinite), velocities.allSatisfy(\.allFinite),
              gravityDensity.isFinite, gravityDensity >= 0,
              bodies.allSatisfy({ $0.radius.isFinite && $0.radius > 0 }) else { return [] }
        // Gravitational parameter Gm for a sphere at the draft scene's density.
        let mu = bodies.map { gravityDensity * (4 * Double.pi / 3) * $0.radius * $0.radius * $0.radius }
        guard mu.allSatisfy(\.isFinite) else { return [] }
        let scale = max(body.radius * 3, others.map { simd_length($0.position - body.position) }.min() ?? 0)
        let distance = max(scale, 1)
        let orbitalSpeed = sqrt(mu.reduce(0, +) / distance)
        let speed = max(velocities.map(simd_length).max() ?? 0, orbitalSpeed)
        guard distance.isFinite, speed.isFinite, speed > 0 else { return [] }
        let samples = 96
        let duration = min(4 * (distance / speed), 1e9)
        let interval = duration / Double(samples)
        let epsilon = softening.isFinite ? max(softening, 1e-6) : 1
        let softeningSquared = epsilon * epsilon

        func acceleration(_ positions: [SIMD3<Double>]) -> [SIMD3<Double>] {
            var values = [SIMD3<Double>](repeating: .zero, count: bodies.count)
            guard gravityDensity > 0 else { return values }
            for i in bodies.indices {
                for j in bodies.indices where j > i {
                    let offset = positions[j] - positions[i]
                    let r2 = simd_length_squared(offset) + softeningSquared
                    let weighted = offset / (r2 * sqrt(r2))
                    values[i] += weighted * mu[j]
                    values[j] -= weighted * mu[i]
                }
            }
            return values
        }

        var path = [body.position]
        var previous = acceleration(positions)
        for _ in 0..<samples {
            let last = positions
            for i in bodies.indices {
                positions[i] += velocities[i] * interval + previous[i] * (0.5 * interval * interval)
            }
            guard positions.allSatisfy(\.allFinite) else { break }
            var collision: Double?
            // Find first contact within this interval, including a body that crosses completely between samples.
            for j in bodies.indices.dropFirst() where !body.pointMass || !bodies[j].pointMass {
                let atStart = last[j] - last[0]
                let relativeMove = (positions[j] - positions[0]) - atStart
                let radius = body.radius + bodies[j].radius
                let c = simd_length_squared(atStart) - radius * radius
                if c <= 0 { collision = 0; break }
                let a = simd_length_squared(relativeMove), b = simd_dot(atStart, relativeMove)
                let discriminant = b * b - a * c
                if a > 0, b < 0, discriminant >= 0 {
                    let fraction = c / (-b + sqrt(discriminant))
                    if fraction <= 1 { collision = min(collision ?? 1, fraction) }
                }
            }
            if let collision {
                if collision > 0 { path.append(last[0] + (positions[0] - last[0]) * collision) }
                break
            }
            path.append(positions[0])
            let next = acceleration(positions)
            for i in bodies.indices { velocities[i] += (previous[i] + next[i]) * (0.5 * interval) }
            previous = next
        }
        return path
    }
}

struct ParticleViewport: NSViewRepresentable {
    var particles: [ViewportParticle]
    var frameRevision: UInt64
    var colorField: ParticleColorField
    var selectedID: UInt64?
    var selectedBodyID: UInt32?
    var objectPreview: ViewportObjectPreview?
    var cameraReset: UInt64
    var logarithmic = false
    var showTrails = true
    var showGrid = false
    var rendering = ParticleRendering.surface
    var showImpactHeat = false
    var initialInternalEnergy = 0.0
    var bodyTextures: [UInt32: PlanetTexture] = [:]
    var movie: ViewportMovie?
    var pointScale = 1.0
    var smoothingLength = 0.0
    var sceneRevision: UInt64 = 0
    var onSelect: (UInt64?) -> Void
    var onPickBody: (UInt64?) -> Void = { _ in }
    var onRenderError: (String) -> Void
    var onLegend: (ParticleViewportLegend) -> Void = { _ in }
    var onLiquidFallback: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> View {
        let view = View(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.clearColor = MTLClearColor(red: 0.012, green: 0.016, blue: 0.027, alpha: 1)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.focusRingType = .default
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Three-dimensional particle simulation")
        view.setAccessibilityHelp(
            "Use arrow keys to orbit, Shift and arrow keys to pan, plus and minus to zoom, " +
            "zero to fit, and bracket keys to cycle through visible particles. " +
            "Click to select an object or Option-click to inspect a particle."
        )
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_ view: View, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ view: View, coordinator: Coordinator) {
        coordinator.detach()
    }
}

extension ParticleViewport {
    final class View: MTKView {
        weak var interaction: Coordinator?
        private var previousPointer = NSPoint.zero
        private var pressedPointer = NSPoint.zero
        private var dragged = false

        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }
        override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 5, dy: 5) }

        override func drawFocusRingMask() {
            NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 4, yRadius: 4).fill()
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            pressedPointer = convert(event.locationInWindow, from: nil)
            previousPointer = pressedPointer
            dragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if !dragged {
                dragged = hypot(point.x - pressedPointer.x, point.y - pressedPointer.y) > 4
            }
            guard dragged else { return }
            let dx = Float(point.x - previousPointer.x)
            let dy = Float(point.y - previousPointer.y)
            previousPointer = point
            if event.modifierFlags.contains(.shift) {
                interaction?.pan(dx: dx, dy: dy)
            } else {
                interaction?.orbit(dx: dx, dy: dy)
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard !dragged else { return }
            if event.clickCount > 1 {
                interaction?.fit()
            } else {
                interaction?.pick(convert(event.locationInWindow, from: nil),
                                  particle: event.modifierFlags.contains(.option))
            }
        }

        override func scrollWheel(with event: NSEvent) {
            let multiplier = event.hasPreciseScrollingDeltas ? 0.008 : 0.07
            interaction?.zoom(Float(-event.scrollingDeltaY * multiplier))
        }

        override func magnify(with event: NSEvent) {
            interaction?.zoom(Float(-event.magnification))
        }

        override func keyDown(with event: NSEvent) {
            if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                super.keyDown(with: event)
                return
            }
            let dx: Float
            let dy: Float
            switch event.charactersIgnoringModifiers {
            case "\u{F700}": (dx, dy) = (0, -12)
            case "\u{F701}": (dx, dy) = (0, 12)
            case "\u{F702}": (dx, dy) = (-12, 0)
            case "\u{F703}": (dx, dy) = (12, 0)
            case "+", "=": interaction?.zoom(-0.18); return
            case "-", "−": interaction?.zoom(0.18); return
            case "0": interaction?.fit(); return
            case "[": interaction?.selectAdjacent(direction: -1); return
            case "]": interaction?.selectAdjacent(direction: 1); return
            case "\u{1B}": interaction?.clearSelection(); return
            default: super.keyDown(with: event); return
            }
            if event.modifierFlags.contains(.shift) {
                interaction?.pan(dx: dx, dy: dy)
            } else {
                interaction?.orbit(dx: dx, dy: dy)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private weak var view: View?
        private var renderer: Renderer?
        private var initializationError: String?
        private var updateRequest: FrameRequest?
        private var lastRequest: FrameRequest?
        private var decode: Task<Void, Never>?
        private var picking: Task<Void, Never>?
        private var displayed: PreparedFrame?
        private var transform: WorldTransform?
        private var camera = Camera()
        private var previousCameraReset: UInt64?
        private var fitRevision: UInt64 = 0
        private var dataKey: FrameKey?
        private var trails: [UInt32: [SIMD3<Double>]] = [:]
        private var lastTrailFrame: UInt64?
        private var lastTrailScene: UInt64?
        private var selectedID: UInt64?
        private var selectedBodyID: UInt32?
        private var objectPreview: ViewportObjectPreview?
        private var previewPath: [SIMD3<Double>] = []
        private var presetOrigin = SIMD3<Double>.zero
        private var selectedIndex: Int?
        private var showTrails = true
        private var showGrid = false
        private var rendering = ParticleRendering.surface
        private var showImpactHeat = false
        private var movie: ViewportMovie?
        private var bodyTextures: [UInt32: PlanetTexture] = [:]
        private var pointScale: Float = 1
        private var onSelect: ((UInt64?) -> Void)?
        private var onPickBody: ((UInt64?) -> Void)?
        private var onError: ((String) -> Void)?
        private var onLegend: ((ParticleViewportLegend) -> Void)?
        private var onLiquidFallback: ((Bool) -> Void)?
        private var liquidFallback = false
        private var reportedError: String?

        func attach(_ view: View) {
            self.view = view
            view.interaction = self
            do {
                guard let device = view.device else { throw RenderError.unavailable }
                renderer = try Renderer(device: device, view: view)
                view.delegate = self
            } catch {
                initializationError = error.localizedDescription
            }
        }

        func detach() {
            decode?.cancel()
            picking?.cancel()
            view?.delegate = nil
            view?.interaction = nil
            view = nil
            onSelect = nil
            onPickBody = nil
            onError = nil
            onLegend = nil
            onLiquidFallback = nil
            updateRequest = nil
            lastRequest = nil
        }

        func update(_ state: ParticleViewport) {
            onSelect = state.onSelect
            onPickBody = state.onPickBody
            onError = state.onRenderError
            onLegend = state.onLegend
            onLiquidFallback = state.onLiquidFallback
            if let initializationError {
                report(initializationError)
                return
            }
            let scale = state.pointScale.isFinite ? Float(min(max(state.pointScale, 0.35), 2)) : 1
            let redraw = pointScale != scale || showTrails != state.showTrails || selectedID != state.selectedID ||
                showGrid != state.showGrid || rendering != state.rendering || bodyTextures != state.bodyTextures ||
                showImpactHeat != state.showImpactHeat || movie !== state.movie ||
                selectedBodyID != state.selectedBodyID || objectPreview != state.objectPreview
            pointScale = scale
            showTrails = state.showTrails
            showGrid = state.showGrid
            rendering = state.rendering
            showImpactHeat = state.showImpactHeat
            if movie !== state.movie {
                movie = state.movie
                view?.framebufferOnly = movie == nil
            }
            bodyTextures = state.bodyTextures
            selectedBodyID = state.selectedBodyID
            if objectPreview != state.objectPreview {
                objectPreview = state.objectPreview
                previewPath = objectPreview?.trajectory() ?? []
            }
            let selectionChanged = selectedID != state.selectedID
            selectedID = state.selectedID
            if selectionChanged {
                picking?.cancel()
                resolveSelection()
            }

            let sceneChanged = dataKey?.scene != state.sceneRevision
            if sceneChanged { picking?.cancel() }
            let cameraChanged = previousCameraReset != state.cameraReset
            previousCameraReset = state.cameraReset
            if sceneChanged || cameraChanged { reframe() }
            let key = FrameKey(frame: state.frameRevision, scene: state.sceneRevision,
                               fit: fitRevision, field: state.colorField,
                               logarithmic: state.logarithmic)
            if key != dataKey {
                enqueue(FrameRequest(key: key, particles: state.particles,
                                     smoothingLength: state.smoothingLength, initialInternalEnergy: state.initialInternalEnergy))
            }
            if redraw { invalidate() }
        }

        private func enqueue(_ request: FrameRequest) {
            dataKey = request.key
            lastRequest = request
            updateRequest = request
            startFrame()
        }

        private func startFrame() {
            guard decode == nil, let request = updateRequest, let device = renderer?.device else { return }
            updateRequest = nil
            let fixedTransform = transform
            decode = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let prepared = try PreparedFrame(request, transform: fixedTransform, device: device)
                    guard !Task.isCancelled else { return }
                    await self?.accept(prepared)
                } catch {
                    guard !Task.isCancelled else { return }
                    await self?.reject(error.localizedDescription, key: request.key)
                }
            }
        }

        private func accept(_ prepared: PreparedFrame) {
            decode = nil
            guard let key = dataKey, prepared.key.scene == key.scene, prepared.key.fit == key.fit,
                  prepared.key.field == key.field, prepared.key.logarithmic == key.logarithmic else {
                startFrame()
                return
            }
            let previous = displayed
            displayed = prepared
            if previous?.key.scene != prepared.key.scene {
                // Impact presets begin in the center-of-mass frame. Anchor their draft outline to the displayed target.
                presetOrigin = prepared.centroids[0] ?? .zero
            }
            if transform == nil, !prepared.ids.isEmpty { transform = prepared.transform }
            updateTrails(with: prepared)
            resolveSelection()
            invalidate()
            if prepared.legend != previous?.legend || prepared.key.scene != previous?.key.scene {
                onLegend?(prepared.legend)
            }
            startFrame()
        }

        private func reject(_ message: String, key: FrameKey) {
            decode = nil
            if key.scene == dataKey?.scene { report(message) }
            startFrame()
        }

        private func updateTrails(with prepared: PreparedFrame) {
            if lastTrailScene != prepared.key.scene {
                lastTrailFrame = nil
                trails.removeAll(keepingCapacity: true)
            }
            lastTrailScene = prepared.key.scene
            if lastTrailFrame != prepared.key.frame {
                lastTrailFrame = prepared.key.frame
                for (body, centroid) in prepared.centroids {
                    trails[body, default: []].append(centroid)
                    if trails[body, default: []].count > 600 { trails[body]?.removeFirst(100) }
                }
            }
            renderer?.replaceLines(lineVertices())
        }

        private func resolveSelection() {
            guard let selectedID, let displayed else {
                selectedIndex = nil
                return
            }
            if let selectedIndex, displayed.ids.indices.contains(selectedIndex),
               displayed.ids[selectedIndex] == selectedID { return }
            selectedIndex = displayed.ids.firstIndex(of: selectedID)
        }

        func select(_ id: UInt64?) {
            picking?.cancel()
            guard id != selectedID || selectedBodyID != nil else { return }
            selectedID = id
            resolveSelection()
            onSelect?(id)
            invalidate()
        }

        func clearSelection() {
            picking?.cancel()
            onPickBody?(nil)
        }

        func selectAdjacent(direction: Int) {
            picking?.cancel()
            guard let displayed, !displayed.ids.isEmpty, let view else { return }
            let projection = viewCamera.projection(aspect: view.bounds.width / max(view.bounds.height, 1))
            let index = selectedIndex ?? (direction > 0 ? -1 : 0)
            picking = Task.detached(priority: .userInitiated) { [weak self] in
                let id = displayed.visibleParticle(after: index, direction: direction, matrix: projection)
                guard let id, !Task.isCancelled else { return }
                await self?.select(id, scene: displayed.key.scene)
            }
        }

        func pick(_ click: CGPoint, particle: Bool) {
            picking?.cancel()
            guard let displayed, let view else { return }
            let size = view.bounds.size
            let matrix = viewCamera.projection(aspect: size.width / max(size.height, 1))
            let markerRadius = renderRadius(for: displayed)
            let useSurface = rendering != .particles
            picking = Task.detached(priority: .userInitiated) { [weak self] in
                let id = displayed.pick(click, viewSize: size, matrix: matrix, markerRadius: markerRadius,
                                        surface: useSurface, allowNearby: particle)
                guard !Task.isCancelled else { return }
                await self?.finishPick(id, scene: displayed.key.scene, particle: particle)
            }
        }

        private func finishPick(_ id: UInt64?, scene: UInt64, particle: Bool) {
            guard scene == dataKey?.scene, !Task.isCancelled else { return }
            if particle { select(id) } else { onPickBody?(id) }
        }

        private func select(_ id: UInt64?, scene: UInt64) {
            guard scene == dataKey?.scene, !Task.isCancelled else { return }
            select(id)
        }

        func orbit(dx: Float, dy: Float) {
            camera.yaw += dx * 0.006
            camera.pitch = min(max(camera.pitch + dy * 0.006, -1.53), 1.53)
            invalidate()
        }

        func pan(dx: Float, dy: Float) {
            guard let view, movie?.followBody == nil else { return }
            let scale = camera.distance * 2 / (Camera.focalLength * Float(max(view.bounds.height, 1)))
            let basis = camera.basis
            camera.target += (basis.right * -dx + basis.up * dy) * scale
            invalidate()
        }

        func zoom(_ amount: Float) {
            camera.distance = min(max(camera.distance * exp(amount), 0.2), 850)
            invalidate()
        }

        func fit() {
            reframe()
            if var request = lastRequest {
                request.key.fit = fitRevision
                enqueue(request)
            }
            invalidate()
        }

        private func reframe() {
            fitRevision &+= 1
            transform = nil
            let width = view?.bounds.width ?? 0
            let height = view?.bounds.height ?? 0
            let aspect = width > 0 && height > 0 ? Float(width / height) : 1
            camera = Camera(distance: 4.9 / min(max(aspect, 0.3), 1))
        }

        private func invalidate() { view?.needsDisplay = true }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            invalidate()
        }

        private func renderRadius(for frame: PreparedFrame) -> Float {
            frame.markerRadius * pointScale * (rendering != .particles && frame.ids.count > 2 ? 2.25 : 1)
        }

        private var viewCamera: Camera {
            var result = camera
            if let id = movie?.followBody, let displayed, let center = displayed.centroids[id] {
                let target = displayed.transform.position(center)
                if target.allFinite { result.target = target }
            }
            return result
        }

        func draw(in view: MTKView) {
            let camera = viewCamera
            let aspect = view.bounds.width / max(view.bounds.height, 1)
            let scaledRadius = displayed.map(renderRadius) ?? 0.025
            let basis = camera.basis
            let uniforms = RenderUniforms(
                viewProjection: camera.projection(aspect: aspect),
                viewport: SIMD4(Float(view.drawableSize.height) * Camera.focalLength,
                                Float(view.drawableSize.height / max(view.bounds.height, 1)),
                                scaledRadius, 0),
                objectSelection: SIMD4(selectedBodyID ?? 0, selectedBodyID == nil ? 0 : 1, 0, 0),
                right: SIMD4(basis.right, 0), up: SIMD4(basis.up, 0), back: SIMD4(basis.back, 0),
                eye: SIMD4(camera.target + basis.back * camera.distance, 0)
            )
            let fallback = renderer?.draw(view: view, uniforms: uniforms, frame: displayed,
                           showGrid: showGrid, showTrails: showTrails, rendering: rendering, showImpactHeat: showImpactHeat,
                           bodyTextures: bodyTextures, selected: selectedIndex, preview: previewVertices(),
                           axes: axisVertices(in: view.bounds.size), movie: movie) { [weak self] message in
                Task { @MainActor in self?.report(message) }
            }
            if let fallback, fallback != liquidFallback {
                liquidFallback = fallback
                Task { @MainActor [weak self] in
                    guard self?.liquidFallback == fallback else { return }
                    self?.onLiquidFallback?(fallback)
                }
            }
        }

        private func axisVertices(in size: CGSize) -> [RenderVertex] {
            guard size.width > 110, size.height > 110 else { return [] }
            let origin = SIMD2(Float(size.width) - 51, Float(size.height) - 51)
            let (right, up, back) = camera.basis
            let colors: [SIMD3<Float>] = [SIMD3(1, 0.43, 0.46), SIMD3(0.37, 0.91, 0.62), SIMD3(0.40, 0.72, 1)]
            let letters: [[SIMD2<Float>]] = [
                [SIMD2(-3, -4), SIMD2(3, 4), SIMD2(-3, 4), SIMD2(3, -4)],
                [SIMD2(-3, -4), .zero, SIMD2(3, -4), .zero, .zero, SIMD2(0, 4)],
                [SIMD2(-3, -4), SIMD2(3, -4), SIMD2(3, -4), SIMD2(-3, 4), SIMD2(-3, 4), SIMD2(3, 4)]
            ]
            func vertex(_ p: SIMD2<Float>, color: SIMD3<Float>) -> RenderVertex {
                RenderVertex(SIMD3(2 * p.x / Float(size.width) - 1, 1 - 2 * p.y / Float(size.height), 0), color: color)
            }
            var result: [RenderVertex] = []
            for axis in (0..<3).sorted(by: { back[$0] < back[$1] }) {
                let direction = SIMD2(right[axis], -up[axis])
                let color = colors[axis] * (back[axis] < 0 ? 0.6 : 1)
                let tip = origin + direction * 26
                result.append(vertex(origin, color: color))
                result.append(vertex(tip, color: color))
                let label = origin + direction * 35
                result.append(contentsOf: letters[axis].map { vertex(label + $0, color: color) })
            }
            return result
        }

        private static let outline = (0..<32).flatMap { index in
            [Float(index), Float(index) + 0.65].map { sample in
                let angle = sample * (.pi / 16)
                return SIMD2<Float>(cos(angle), sin(angle))
            }
        }

        private func previewVertices() -> [RenderVertex] {
            guard let objectPreview, let displayed, displayed.key.scene == dataKey?.scene else { return [] }
            let transform = displayed.transform
            let offset = objectPreview.usePresetOrigin ? presetOrigin : .zero
            let center = transform.position(objectPreview.body.position + offset)
            let radius = Float(objectPreview.body.radius / transform.radius)
            guard center.allFinite, radius.isFinite, radius > 0 else { return [] }
            let (right, up, _) = camera.basis
            let color = SIMD3<Float>(0.62, 0.95, 1)
            var vertices = Self.outline.map { direction in
                RenderVertex(center + (right * direction.x + up * direction.y) * radius, color: color)
            }

            let path = previewPath.map { transform.position($0 + offset) }.prefix { $0.allFinite }
            for (start, end) in zip(path, path.dropFirst()) {
                vertices.append(RenderVertex(start, color: color))
                vertices.append(RenderVertex(end, color: color))
            }
            if path.count > 1, let tip = path.last {
                let tangent = tip - path[path.index(before: path.index(before: path.endIndex))]
                let length = simd_length(tangent)
                if length.isFinite, length > 0 {
                    let direction = tangent / length
                    let crossbar = right * simd_dot(direction, up) - up * simd_dot(direction, right)
                    let head = min(max(radius * 0.25, 0.012), 0.06)
                    for sign: Float in [-1, 1] {
                        vertices.append(RenderVertex(tip, color: color))
                        vertices.append(RenderVertex(tip - direction * head + crossbar * (0.5 * sign * head), color: color))
                    }
                }
            }
            return vertices
        }

        private func lineVertices() -> [RenderVertex] {
            guard let transform = displayed?.transform else { return [] }
            var lines: [RenderVertex] = []
            for (body, path) in trails where path.count > 1 {
                let color = ParticleColorScale.bodyRGB(body) * 0.59
                for index in 1..<path.count {
                    let a = transform.position(path[index - 1])
                    let b = transform.position(path[index])
                    guard a.allFinite, b.allFinite else { continue }
                    lines.append(RenderVertex(a, color: color))
                    lines.append(RenderVertex(b, color: color))
                }
            }
            return lines
        }

        private func report(_ message: String) {
            guard message != reportedError else { return }
            reportedError = message
            Task { @MainActor [weak self] in self?.onError?(message) }
        }
    }
}

private enum RenderError: LocalizedError {
    case unavailable, initialization, upload

    var errorDescription: String? {
        switch self {
        case .unavailable: "This Mac session does not provide a Metal device."
        case .initialization: "Impact Lab could not initialize the Metal viewport."
        case .upload: "The particle frame is too large for the available Metal memory."
        }
    }
}

private struct FrameKey: Equatable, Sendable {
    var frame: UInt64
    var scene: UInt64
    var fit: UInt64
    var field: ParticleColorField
    var logarithmic: Bool
}

private struct FrameRequest: Sendable {
    var key: FrameKey
    var particles: [ViewportParticle]
    var smoothingLength: Double
    var initialInternalEnergy: Double
}

private extension SIMD3 where Scalar == Float {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}

private extension SIMD3 where Scalar == Double {
    var allFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}

private struct WorldTransform: Sendable {
    var center = SIMD3<Double>.zero
    var radius = 1.0

    init(particles: [ViewportParticle]) {
        var minimum = SIMD3<Double>(repeating: .infinity)
        var maximum = SIMD3<Double>(repeating: -.infinity)
        for particle in particles {
            let position = particle.position
            guard position.allFinite else { continue }
            minimum = simd_min(minimum, position)
            maximum = simd_max(maximum, position)
        }
        guard minimum.allFinite, maximum.allFinite else { return }
        center = (minimum * 0.5) + (maximum * 0.5)
        let extent = maximum - center
        radius = max(extent.x, extent.y, extent.z, 1e-12)
    }

    func normalized(_ world: SIMD3<Double>) -> SIMD3<Double> {
        // Divide before subtracting when an evolved scene exceeds floating-point bounds.
        let difference = world - center
        return difference.allFinite ? difference / radius : world / radius - center / radius
    }

    func position(_ world: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(normalized(world)) }
    func world(_ position: SIMD3<Double>) -> SIMD3<Double> { position * radius + center }
}

private struct RenderVertex: Sendable {
    var position: SIMD4<Float>
    var colorAndBody: SIMD4<UInt32>
    var vertexPosition: SIMD4<Float> { SIMD4(position.x, position.y, position.z, 1) }

    init(_ position: SIMD3<Float>, color: SIMD3<Float>, body: UInt32 = 0, heating: Float = 0) {
        self.position = SIMD4(position.x, position.y, position.z, heating)
        colorAndBody = SIMD4(color.x.bitPattern, color.y.bitPattern, color.z.bitPattern, body)
    }
}

// The detached producer fills this shared allocation before publishing it.
// Its subsequent CPU and GPU consumers only read the vertex memory.
private struct SharedParticleBuffer: @unchecked Sendable {
    let storage: MTLBuffer
}

private struct BodyMoment {
    var maximumMass = 0.0
    var totalMass = 0.0
    var position = SIMD3<Double>.zero

    mutating func add(_ coordinate: SIMD3<Double>, mass: Double) {
        if mass > maximumMass {
            // Scale weights by the heaviest particle to avoid overflowing with SI masses.
            let factor = maximumMass / mass
            totalMass *= factor
            position *= factor
            maximumMass = mass
        }
        let weight = mass / maximumMass
        totalMass += weight
        position += coordinate * weight
    }
}

private struct PreparedFrame: Sendable {
    var key: FrameKey
    var transform: WorldTransform
    var ids: [UInt64] = []
    var buffer: SharedParticleBuffer?
    var legend: ParticleViewportLegend
    var centroids: [UInt32: SIMD3<Double>] = [:]
    var minimum = SIMD3<Float>(repeating: .infinity)
    var maximum = SIMD3<Float>(repeating: -.infinity)
    var denseMinimum = SIMD3<Float>(repeating: .infinity)
    var denseMaximum = SIMD3<Float>(repeating: -.infinity)
    var densest = SIMD3<Float>.zero
    var markerRadius: Float

    func withVertices<Result>(_ body: (UnsafeBufferPointer<RenderVertex>) -> Result) -> Result {
        withExtendedLifetime(buffer) {
            let storage = buffer?.storage.contents().assumingMemoryBound(to: RenderVertex.self)
            return body(UnsafeBufferPointer(start: storage, count: ids.count))
        }
    }

    init(_ request: FrameRequest, transform fixedTransform: WorldTransform?, device: MTLDevice) throws {
        key = request.key
        transform = fixedTransform ?? WorldTransform(particles: request.particles)
        let scale = ParticleColorScale(particles: request.particles, field: key.field,
                                       logarithmic: key.logarithmic)
        let nominalRadius = request.smoothingLength / transform.radius * 0.31
        let count = request.particles.count
        if count <= 2 {
            markerRadius = 0.065
        } else if nominalRadius.isFinite, nominalRadius > 0 {
            markerRadius = Float(min(nominalRadius, 10))
        } else {
            markerRadius = 0.36 / Float(cbrt(Double(count)))
        }
        ids.reserveCapacity(count)
        let storage: UnsafeMutablePointer<RenderVertex>?
        if count > 0 {
            let stride = MemoryLayout<RenderVertex>.stride
            guard count <= device.maxBufferLength / stride,
                  let buffer = device.makeBuffer(length: count * stride, options: .storageModeShared) else {
                throw RenderError.upload
            }
            self.buffer = SharedParticleBuffer(storage: buffer)
            storage = buffer.contents().bindMemory(to: RenderVertex.self, capacity: count)
        } else {
            storage = nil
        }
        var bodyIDs: Set<UInt32> = []
        var hasMoreBodies = false
        var moments: [UInt32: BodyMoment] = [:]
        var maximumSupport = 0.0
        let h = request.smoothingLength
        let kernelVolume = Double.pi * h * h * h
        for (index, particle) in request.particles.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let coordinate = transform.normalized(particle.position)
            let position = SIMD3<Float>(coordinate)
            guard position.allFinite else { continue }
            minimum = simd_min(minimum, position)
            maximum = simd_max(maximum, position)
            // Compare density to the particle's self term. Isolated ejecta cannot expand the liquid bounds.
            let support = (particle.density / particle.mass) * kernelVolume
            if support.isFinite, support > 2.5 {
                denseMinimum = simd_min(denseMinimum, position)
                denseMaximum = simd_max(denseMaximum, position)
                if support > maximumSupport {
                    maximumSupport = support
                    densest = position
                }
            }
            let color: SIMD3<Float>
            if key.field == .body {
                if bodyIDs.count < 6 {
                    bodyIDs.insert(particle.body)
                } else if !hasMoreBodies, !bodyIDs.contains(particle.body) {
                    hasMoreBodies = true
                }
                color = ParticleColorScale.bodyRGB(particle.body)
            } else {
                color = scale.rgb(for: key.field.value(for: particle))
            }
            let heating = Float(min(max(0, particle.internalEnergy - request.initialInternalEnergy) / 1e6, 10))
            storage?.advanced(by: ids.count).initialize(to: RenderVertex(position, color: color, body: particle.body,
                                                                         heating: heating))
            ids.append(particle.id)
            if particle.mass.isFinite, particle.mass > 0, moments.count < 64 || moments[particle.body] != nil {
                moments[particle.body, default: BodyMoment()].add(coordinate, mass: particle.mass)
            }
        }
        for (body, moment) in moments.sorted(by: { $0.key < $1.key }) {
            let center = moment.position / moment.totalMass
            let position = transform.world(center)
            if position.allFinite { centroids[body] = position }
        }
        legend = ParticleViewportLegend(field: key.field, scale: scale,
                                        bodyIDs: bodyIDs.sorted(), hasMoreBodies: hasMoreBodies,
                                        gridSpacingMeters: transform.radius * Double(Renderer.gridSpacing))
    }

    func pick(_ click: CGPoint, viewSize: CGSize, matrix: simd_float4x4, markerRadius: Float,
              surface: Bool, allowNearby: Bool) -> UInt64? {
        withVertices { vertices in
            var front: (index: Int, depth: Float)?
            var near: (index: Int, distance: Float)?
            for (index, vertex) in vertices.enumerated() {
                if index.isMultiple(of: 4096), Task.isCancelled { return nil }
                let clip = matrix * vertex.vertexPosition
                guard Camera.contains(clip) else { continue }
                let x = (clip.x / clip.w + 1) * Float(viewSize.width) * 0.5
                let y = (1 - clip.y / clip.w) * Float(viewSize.height) * 0.5
                let dx = x - Float(click.x)
                let dy = y - Float(click.y)
                let distance = dx * dx + dy * dy
                let points = Float(viewSize.height) * Camera.focalLength * markerRadius / clip.w
                let radius = min(max(points, 2), 48) * 0.5
                if distance < radius * radius {
                    var depth = clip.z / clip.w
                    if surface {
                        let offset = 2 * radius * clip.w / (Float(viewSize.height) * Camera.focalLength) *
                            sqrt(1 - distance / (radius * radius))
                        depth = Camera.surfaceDepth(depth, viewDepth: clip.w, offset: offset)
                    }
                    if depth < (front?.depth ?? .infinity) { front = (index, depth) }
                }
                if allowNearby, distance < (near?.distance ?? 64) { near = (index, distance) }
            }
            return (front?.index ?? near?.index).map { ids[$0] }
        }
    }

    func visibleParticle(after startingIndex: Int, direction: Int, matrix: simd_float4x4) -> UInt64? {
        withVertices { vertices in
            var index = startingIndex
            for step in ids.indices {
                if step.isMultiple(of: 4096), Task.isCancelled { return nil }
                index = (index + direction + ids.count) % ids.count
                if Camera.contains(matrix * vertices[index].vertexPosition) { return ids[index] }
            }
            return nil
        }
    }
}

private struct Camera {
    static let focalLength: Float = 1 / tan(21 * .pi / 180)
    static let near: Float = 0.02
    static let far: Float = 5_000
    static let depthScale = far / (far - near)

    static func surfaceDepth(_ depth: Float, viewDepth: Float, offset: Float) -> Float {
        max(0, depth - near * depthScale * (1 / max(near, viewDepth - offset) - 1 / viewDepth))
    }

    var yaw: Float = -0.21
    var pitch: Float = 0.31
    var distance: Float = 4.9
    var target = SIMD3<Float>.zero

    var basis: (right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>) {
        let back = SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), back))
        return (right, simd_cross(back, right), back)
    }

    func projection(aspect: CGFloat) -> simd_float4x4 {
        let (right, up, back) = basis
        let eye = target + back * distance
        let view = simd_float4x4(columns: (
            SIMD4(right.x, up.x, back.x, 0),
            SIMD4(right.y, up.y, back.y, 0),
            SIMD4(right.z, up.z, back.z, 0),
            SIMD4(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(back, eye), 1)
        ))
        let depth = -Self.depthScale
        let projection = simd_float4x4(columns: (
            SIMD4(Self.focalLength / max(Float(aspect), 0.05), 0, 0, 0),
            SIMD4(0, Self.focalLength, 0, 0),
            SIMD4(0, 0, depth, -1),
            SIMD4(0, 0, Self.near * depth, 0)
        ))
        return projection * view
    }

    static func contains(_ clip: SIMD4<Float>) -> Bool {
        clip.w > 0 && clip.z >= 0 && clip.z <= clip.w &&
            abs(clip.x) <= clip.w && abs(clip.y) <= clip.w
    }
}

private struct RenderUniforms {
    var viewProjection: simd_float4x4
    var viewport: SIMD4<Float>
    var objectSelection: SIMD4<UInt32>
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var back: SIMD4<Float>
    var eye: SIMD4<Float>
}

@MainActor
private final class Renderer {
    nonisolated static let gridSpacing: Float = 0.25
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let particles: MTLRenderPipelineState
    private let debrisParticles: MTLRenderPipelineState
    private let surfaceParticles: MTLRenderPipelineState
    private let lines: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let overlayDepth: MTLDepthStencilState
    private let planetMaps: PlanetMaps
    private let liquid: LiquidRenderer
    private let moviePipeline: MTLRenderPipelineState
    private let spacePipeline: MTLRenderPipelineState
    private let gridBuffer: MTLBuffer?
    private let gridCount: Int
    private var lineBuffer: MTLBuffer?
    private var lineCount = 0

    init(device: MTLDevice, view: MTKView) throws {
        self.device = device
        guard let queue = device.makeCommandQueue(), let planetMaps = PlanetMaps(device: device),
              let liquidURL = Bundle.main.url(forResource: "Liquid", withExtension: "metal") else {
            throw RenderError.initialization
        }
        self.queue = queue
        self.planetMaps = planetMaps
        let liquidSource = try String(contentsOf: liquidURL, encoding: .utf8)
        let library = try device.makeLibrary(source: Self.shaders + "\n" + liquidSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        descriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        descriptor.vertexFunction = library.makeFunction(name: "particleVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "particleFragment")
        particles = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = library.makeFunction(name: "debrisVertex")
        debrisParticles = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = library.makeFunction(name: "particleVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "surfaceFragment")
        descriptor.colorAttachments[0].isBlendingEnabled = false
        surfaceParticles = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.vertexFunction = library.makeFunction(name: "lineVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lineFragment")
        lines = try device.makeRenderPipelineState(descriptor: descriptor)
        liquid = try LiquidRenderer(device: device, library: library, descriptor: descriptor)
        let movieDescriptor = MTLRenderPipelineDescriptor()
        movieDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        movieDescriptor.vertexFunction = library.makeFunction(name: "fullScreen")
        movieDescriptor.fragmentFunction = library.makeFunction(name: "movieFrame")
        moviePipeline = try device.makeRenderPipelineState(descriptor: movieDescriptor)
        movieDescriptor.depthAttachmentPixelFormat = view.depthStencilPixelFormat
        movieDescriptor.fragmentFunction = library.makeFunction(name: "spaceBackdrop")
        spacePipeline = try device.makeRenderPipelineState(descriptor: movieDescriptor)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        guard let particleDepth = device.makeDepthStencilState(descriptor: depth) else {
            throw RenderError.initialization
        }
        self.depth = particleDepth
        depth.depthCompareFunction = .always
        depth.isDepthWriteEnabled = false
        guard let overlayDepth = device.makeDepthStencilState(descriptor: depth) else {
            throw RenderError.initialization
        }
        self.overlayDepth = overlayDepth
        let grid = Self.makeGrid()
        gridCount = grid.count
        gridBuffer = Self.lineBuffer(device: device, vertices: grid)
    }

    func replaceLines(_ vertices: [RenderVertex]) {
        lineCount = vertices.count
        lineBuffer = Self.lineBuffer(device: device, vertices: vertices)
    }

    private static func lineBuffer(device: MTLDevice, vertices: [RenderVertex]) -> MTLBuffer? {
        vertices.withUnsafeBufferPointer { vertices in
            guard let baseAddress = vertices.baseAddress else { return nil }
            let length = vertices.count * MemoryLayout<RenderVertex>.stride
            guard length <= device.maxBufferLength else { return nil }
            return device.makeBuffer(bytes: baseAddress, length: length, options: .storageModeShared)
        }
    }

    private static func makeGrid() -> [RenderVertex] {
        let divisions = 8
        let halfWidth = Float(divisions) * gridSpacing
        let floor: Float = -1.15
        var vertices: [RenderVertex] = []
        for index in -divisions...divisions {
            let coordinate = Float(index) * gridSpacing
            let color = index == 0 ? SIMD3<Float>(0.18, 0.25, 0.33) : SIMD3<Float>(0.11, 0.17, 0.24)
            vertices.append(RenderVertex(SIMD3(coordinate, floor, -halfWidth), color: color))
            vertices.append(RenderVertex(SIMD3(coordinate, floor, halfWidth), color: color))
            vertices.append(RenderVertex(SIMD3(-halfWidth, floor, coordinate), color: color))
            vertices.append(RenderVertex(SIMD3(halfWidth, floor, coordinate), color: color))
        }
        return vertices
    }

    private func liquidUniforms(frame: PreparedFrame, view: MTKView,
                                uniforms: RenderUniforms) -> LiquidRenderer.Uniforms? {
        let supportRadius = uniforms.viewport.z * 1.38
        let cell = supportRadius / 2.4
        guard cell.isFinite, cell >= 1e-6 else { return nil }
        // The grid resolution can fail, but its cells must never grow to cover more distant debris.
        let padding = SIMD3<Float>(repeating: 4 * cell)
        var origin = frame.minimum - padding
        var dimensions = ((frame.maximum - frame.minimum) / cell).rounded(.up) + SIMD3<Float>(repeating: 8)
        func fits(_ size: SIMD3<Float>) -> Bool {
            size.allFinite && simd_reduce_min(size) >= 8 && simd_reduce_max(size) <= 192 &&
                size.x * size.y * size.z <= 3_000_000
        }
        if !fits(dimensions) {
            guard frame.denseMinimum.allFinite, frame.denseMaximum.allFinite else { return nil }
            origin = frame.denseMinimum - padding
            dimensions = ((frame.denseMaximum - frame.denseMinimum) / cell).rounded(.up) + SIMD3<Float>(repeating: 8)
            if !fits(dimensions) {
                dimensions = simd_min(dimensions, SIMD3<Float>(repeating: 144))
                let size = dimensions * cell
                origin = simd_clamp(frame.densest - 0.5 * size, origin,
                                    simd_max(origin, frame.denseMaximum + padding - size))
            }
        }
        guard fits(dimensions), origin.allFinite else { return nil }
        let count = SIMD3<UInt32>(dimensions)
        let aspect = Float(view.bounds.width / max(view.bounds.height, 1))
        return LiquidRenderer.Uniforms(
            originCell: SIMD4(origin, cell),
            eyeSupport: SIMD4(uniforms.eye.x, uniforms.eye.y, uniforms.eye.z, 2.4),
            rayRight: uniforms.right * (aspect / Camera.focalLength),
            rayUp: uniforms.up / Camera.focalLength,
            rayForward: -uniforms.back,
            sizeCount: SIMD4(count, UInt32(frame.ids.count))
        )
    }

    func draw(view: MTKView, uniforms: RenderUniforms, frame: PreparedFrame?, showGrid: Bool, showTrails: Bool,
              rendering: ParticleRendering, showImpactHeat: Bool, bodyTextures: [UInt32: PlanetTexture], selected: Int?,
              preview: [RenderVertex], axes: [RenderVertex], movie: ViewportMovie?,
              onError: @escaping @Sendable (String) -> Void) -> Bool? {
        guard let descriptor = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer() else { return nil }
        var uniforms = uniforms
        var maps: [MappedBody] = []
        if let frame {
            for (id, map) in bodyTextures.sorted(by: { $0.key < $1.key }).prefix(64) {
                guard let center = frame.centroids[id], let layer = planetMaps.layer(for: map) else { continue }
                let position = frame.transform.position(center)
                guard position.allFinite else { continue }
                maps.append(MappedBody(center: SIMD4(position, 0), idLayer: SIMD4(id, layer, 0, 0)))
            }
        }
        uniforms.objectSelection.z = UInt32(maps.count)
        uniforms.objectSelection.w = showImpactHeat ? 1 : 0
        var preparedLiquid: (MTLTexture, LiquidRenderer.Uniforms)?
        if rendering == .liquid, let frame, let storage = frame.buffer?.storage, frame.ids.count > 2,
           let settings = liquidUniforms(frame: frame, view: view, uniforms: uniforms),
           let volume = liquid.prepare(command: command, particles: storage, uniforms: settings,
                                       maps: maps, atlas: planetMaps.storage, selection: uniforms.objectSelection) {
            preparedLiquid = (volume, settings)
        }

        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)

        if movie != nil {
            var aspect = Float(view.bounds.width / max(view.bounds.height, 1))
            encoder.setRenderPipelineState(spacePipeline)
            encoder.setDepthStencilState(overlayDepth)
            encoder.setFragmentBytes(&aspect, length: MemoryLayout<Float>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        if movie == nil, showGrid, let frame, !frame.ids.isEmpty, let gridBuffer {
            encoder.setRenderPipelineState(lines)
            encoder.setDepthStencilState(overlayDepth)
            encoder.setVertexBuffer(gridBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gridCount)
        }

        if showTrails, let lineBuffer {
            encoder.setRenderPipelineState(lines)
            encoder.setDepthStencilState(overlayDepth)
            encoder.setVertexBuffer(lineBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lineCount)
        }

        if let (volume, settings) = preparedLiquid {
            var settings = settings
            encoder.setRenderPipelineState(liquid.pipeline)
            encoder.setDepthStencilState(depth)
            encoder.setFragmentTexture(volume, index: 1)
            encoder.setFragmentBytes(&settings, length: MemoryLayout<LiquidRenderer.Uniforms>.stride, index: 3)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let frame, let particleBuffer = frame.buffer?.storage, !frame.ids.isEmpty {
            let particleCount = frame.ids.count
            if maps.isEmpty { maps.append(MappedBody(center: .zero, idLayer: .zero)) }
            maps.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
            encoder.setFragmentTexture(planetMaps.storage, index: 0)
            encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
            if rendering == .liquid, particleCount > 2 {
                uniforms.viewport.z /= 2.25
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            }
            encoder.setDepthStencilState(depth)
            if let (texture, settings) = preparedLiquid {
                var settings = settings
                encoder.setRenderPipelineState(debrisParticles)
                encoder.setVertexBytes(&settings, length: MemoryLayout<LiquidRenderer.Uniforms>.stride, index: 3)
                encoder.setVertexTexture(texture, index: 1)
            } else {
                encoder.setRenderPipelineState(rendering == .surface || (rendering == .liquid && particleCount <= 2)
                                               ? surfaceParticles : particles)
            }
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: particleCount)
            if let selected, selected < particleCount {
                encoder.setRenderPipelineState(particles)
                uniforms.viewport.w = 1
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
                encoder.setDepthStencilState(overlayDepth)
                encoder.drawPrimitives(type: .point, vertexStart: selected, vertexCount: 1)
            }
        }
        encoder.setRenderPipelineState(lines)
        encoder.setDepthStencilState(overlayDepth)
        for (vertices, screenSpace) in [(preview, false), (movie == nil ? axes : [], true)] where !vertices.isEmpty {
            if screenSpace {
                uniforms.viewProjection = matrix_identity_float4x4
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
            }
            vertices.withUnsafeBufferPointer { buffer in
                let stride = MemoryLayout<RenderVertex>.stride
                for start in Swift.stride(from: 0, to: buffer.count, by: 128) {
                    let count = min(128, buffer.count - start)
                    encoder.setVertexBytes(buffer.baseAddress! + start, length: count * stride, index: 0)
                    encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: count)
                }
            }
        }
        encoder.endEncoding()
        if let movie, frame != nil, !drawable.texture.isFramebufferOnly {
            movie.capture(drawable.texture, command: command, pipeline: moviePipeline, device: device)
        }
        command.present(drawable)
        command.addCompletedHandler { result in
            if let error = result.error {
                onError(error.localizedDescription)
            }
        }
        command.commit()
        return rendering == .liquid && (frame?.ids.count ?? 0) > 2 && preparedLiquid == nil
    }

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;

        struct Vertex { float4 position; uint4 colorAndBody; };
        struct Uniforms {
            float4x4 viewProjection;
            float4 viewport;
            uint4 objectSelection;
            float4 right, up, back, eye;
        };
        struct MappedBody { float4 center; uint4 idLayer; };

        float3 selectionColor(float3 color, uint body, uint4 selection) {
            if (selection.y == 0) return color;
            return body == selection.x ? mix(color, float3(1.0), 0.20) : color * 0.53;
        }

        float3 heatedColor(float3 color, float heating, uint enabled) {
            if (enabled == 0) return color;
            float red = smoothstep(0.20f, 0.70f, heating);
            float white = smoothstep(0.85f, 2.30f, heating);
            float3 warm = mix(color, float3(1.0f, 0.08f, 0.018f), red);
            return mix(warm, float3(1.0f, 0.94f, 0.84f), white);
        }

        float3 sampleMap(texture2d_array<float> atlas, float3 offset, uint layer) {
            constexpr sampler globe(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear);
            float3 normal = dot(offset, offset) > 1e-12f ? normalize(offset) : float3(0, 1, 0);
            float2 uv = float2(atan2(normal.z, normal.x) / (2.0f * M_PI_F) + 0.5f, acos(clamp(normal.y, -1.0f, 1.0f)) / M_PI_F);
            return atlas.sample(globe, uv, layer, level(0)).rgb;
        }

        struct Point {
            float4 position [[position]];
            float size [[point_size]];
            float3 color;
            float ring;
            float viewDepth;
            float radius;
            float3 mapOffset;
            uint layer [[flat]];
            uint body [[flat]];
            float heating;
        };
        struct Line { float4 position [[position]]; float3 color; };

        Point makePoint(Vertex sample, constant Uniforms& uniforms, constant MappedBody* maps) {
            float4 clip = uniforms.viewProjection * float4(sample.position.xyz, 1);
            float backing = max(1.0, uniforms.viewport.y);
            float diameter = uniforms.viewport.x * uniforms.viewport.z / max(0.02, clip.w);
            float ring = uniforms.viewport.w;
            diameter = clamp(diameter, 2.0 * backing, 48.0 * backing);
            if (ring > 0.0) {
                diameter = max(diameter + 8.0 * backing, 20.0 * backing);
            }
            uint body = sample.colorAndBody.w;
            uint layer = 0xffffffffu;
            float3 mapOffset = float3(0);
            for (uint i = 0; i < uniforms.objectSelection.z; ++i) {
                if (maps[i].idLayer.x == body) {
                    layer = maps[i].idLayer.y;
                    mapOffset = sample.position.xyz - maps[i].center.xyz;
                    break;
                }
            }
            float radius = diameter * clip.w / max(1.0, uniforms.viewport.x);
            return {clip, diameter, as_type<float4>(sample.colorAndBody).rgb, ring, clip.w, radius, mapOffset, layer,
                    body, sample.position.w};
        }

        vertex Point particleVertex(const device Vertex* vertices [[buffer(0)]],
                                    constant Uniforms& uniforms [[buffer(1)]],
                                    constant MappedBody* maps [[buffer(2)]],
                                    uint id [[vertex_id]]) {
            return makePoint(vertices[id], uniforms, maps);
        }

        float3 particleColor(Point point, float3 normal, constant Uniforms& uniforms, texture2d_array<float> atlas) {
            float3 color = point.color;
            if (point.layer != 0xffffffffu) {
                float3 worldNormal = normal.x * uniforms.right.xyz + normal.y * uniforms.up.xyz + normal.z * uniforms.back.xyz;
                color = sampleMap(atlas, point.mapOffset + worldNormal * point.radius, point.layer);
            }
            return selectionColor(heatedColor(color, point.heating, uniforms.objectSelection.w), point.body,
                                  uniforms.objectSelection);
        }

        struct Surface {
            float4 color [[color(0)]];
            float depth [[depth(less)]];
        };

        fragment Surface surfaceFragment(Point point [[stage_in]], float2 uv [[point_coord]],
                                         constant Uniforms& uniforms [[buffer(1)]],
                                         texture2d_array<float> atlas [[texture(0)]]) {
            float2 disk = uv * 2.0 - 1.0;
            float r2 = dot(disk, disk);
            if (r2 >= 1.0) { discard_fragment(); }
            float z = sqrt(1.0 - r2);
            float3 normal = float3(disk.x, -disk.y, z);
            float light = max(0.0, dot(normal, normalize(float3(-0.54, 0.63, 0.55))));
            float3 color = particleColor(point, normal, uniforms, atlas) * (0.24 + 0.70 * light) +
                float3(0.04, 0.06, 0.09) * (1.0 - z);
            constexpr float near = \(Camera.near);
            constexpr float depthScale = \(Camera.depthScale);
            float front = max(near, point.viewDepth - point.radius * z);
            float depth = max(0.0, point.position.z - near * depthScale * (1.0 / front - 1.0 / point.viewDepth));
            return {float4(color, 1.0), depth};
        }

        fragment float4 particleFragment(Point point [[stage_in]], float2 uv [[point_coord]],
                                         constant Uniforms& uniforms [[buffer(1)]],
                                         texture2d_array<float> atlas [[texture(0)]]) {
            float2 disk = uv * 2.0 - 1.0;
            float radiusSquared = dot(disk, disk);
            float edge = 1.0 - smoothstep(0.85, 1.0, radiusSquared);
            if (edge <= 0.0) { discard_fragment(); }
            if (point.ring > 0.0) {
                float ring = smoothstep(0.65, 0.76, radiusSquared) * edge;
                if (ring <= 0.0) { discard_fragment(); }
                return float4(1.0, 1.0, 1.0, ring);
            }
            float3 normal = float3(disk.x, -disk.y, sqrt(max(0.0, 1.0 - radiusSquared)));
            float shade = 0.68 + 0.32 * max(0.0, dot(normal, normalize(float3(-0.3, 0.45, 1.0))));
            return float4(particleColor(point, normal, uniforms, atlas) * shade, edge);
        }

        vertex Line lineVertex(const device Vertex* vertices [[buffer(0)]],
                               constant Uniforms& uniforms [[buffer(1)]],
                               uint id [[vertex_id]]) {
            Vertex sample = vertices[id];
            return {uniforms.viewProjection * float4(sample.position.xyz, 1), as_type<float4>(sample.colorAndBody).rgb};
        }

        fragment float4 lineFragment(Line line [[stage_in]]) {
            return float4(line.color, 0.68);
        }
        """
}
