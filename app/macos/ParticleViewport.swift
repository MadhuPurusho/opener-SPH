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

struct ParticleViewport: NSViewRepresentable {
    var particles: [ViewportParticle]
    var frameRevision: UInt64
    var colorField: ParticleColorField
    var selectedID: UInt64?
    var cameraReset: UInt64
    var logarithmic = false
    var showTrails = true
    var pointScale = 1.0
    var smoothingLength = 0.0
    var sceneRevision: UInt64 = 0
    var onSelect: (UInt64?) -> Void
    var onRenderError: (String) -> Void
    var onLegend: (ParticleViewportLegend) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> View {
        let view = View(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.clearColor = MTLClearColor(red: 0.025, green: 0.041, blue: 0.061, alpha: 1)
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
            "zero to fit, and bracket keys to cycle through visible particles."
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
                interaction?.pick(convert(event.locationInWindow, from: nil))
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
            case "\u{1B}": interaction?.select(nil); return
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
        private var trails = [[SIMD3<Double>]](repeating: [], count: 2)
        private var lastTrailFrame: UInt64?
        private var lastTrailScene: UInt64?
        private var selectedID: UInt64?
        private var selectedIndex: Int?
        private var showTrails = true
        private var pointScale: Float = 1
        private var onSelect: ((UInt64?) -> Void)?
        private var onError: ((String) -> Void)?
        private var onLegend: ((ParticleViewportLegend) -> Void)?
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
            onError = nil
            onLegend = nil
            updateRequest = nil
            lastRequest = nil
        }

        func update(_ state: ParticleViewport) {
            onSelect = state.onSelect
            onError = state.onRenderError
            onLegend = state.onLegend
            if let initializationError {
                report(initializationError)
                return
            }
            let scale = state.pointScale.isFinite ? Float(min(max(state.pointScale, 0.35), 2)) : 1
            let redraw = pointScale != scale || showTrails != state.showTrails || selectedID != state.selectedID
            pointScale = scale
            showTrails = state.showTrails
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
                                     smoothingLength: state.smoothingLength))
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
                trails = [[], []]
            }
            lastTrailScene = prepared.key.scene
            if lastTrailFrame != prepared.key.frame {
                lastTrailFrame = prepared.key.frame
                for (body, centroid) in prepared.centroids.enumerated() {
                    guard let centroid else { continue }
                    trails[body].append(centroid)
                    if trails[body].count > 1_200 { trails[body].removeFirst(200) }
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
            guard id != selectedID else { return }
            selectedID = id
            resolveSelection()
            onSelect?(id)
            invalidate()
        }

        func selectAdjacent(direction: Int) {
            picking?.cancel()
            guard let displayed, !displayed.ids.isEmpty, let view else { return }
            let projection = camera.projection(aspect: view.bounds.width / max(view.bounds.height, 1))
            let index = selectedIndex ?? (direction > 0 ? -1 : 0)
            picking = Task.detached(priority: .userInitiated) { [weak self] in
                let id = displayed.visibleParticle(after: index, direction: direction, matrix: projection)
                guard let id, !Task.isCancelled else { return }
                await self?.select(id, scene: displayed.key.scene)
            }
        }

        func pick(_ click: CGPoint) {
            picking?.cancel()
            guard let displayed, let view else { return }
            let size = view.bounds.size
            let matrix = camera.projection(aspect: size.width / max(size.height, 1))
            let markerRadius = displayed.markerRadius * pointScale
            picking = Task.detached(priority: .userInitiated) { [weak self] in
                let id = displayed.pick(click, viewSize: size, matrix: matrix, markerRadius: markerRadius)
                guard !Task.isCancelled else { return }
                await self?.select(id, scene: displayed.key.scene)
            }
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
            guard let view else { return }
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

        func draw(in view: MTKView) {
            let aspect = view.bounds.width / max(view.bounds.height, 1)
            let scaledRadius = (displayed?.markerRadius ?? 0.025) * pointScale
            let uniforms = RenderUniforms(
                viewProjection: camera.projection(aspect: aspect),
                viewport: SIMD4(Float(view.drawableSize.height) * Camera.focalLength,
                                Float(view.drawableSize.height / max(view.bounds.height, 1)),
                                scaledRadius, 0)
            )
            renderer?.draw(view: view, uniforms: uniforms, frame: displayed,
                           showTrails: showTrails, selected: selectedIndex) { [weak self] message in
                Task { @MainActor in self?.report(message) }
            }
        }

        private func lineVertices() -> [RenderVertex] {
            guard let transform = displayed?.transform else { return [] }
            var lines: [RenderVertex] = []
            for (body, path) in trails.enumerated() where path.count > 1 {
                let color = ParticleColorScale.bodyRGB(UInt32(body)) * 0.59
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
    var color: SIMD4<Float>

    init(_ position: SIMD3<Float>, color: SIMD3<Float>) {
        self.position = SIMD4(position.x, position.y, position.z, 1)
        self.color = SIMD4(color.x, color.y, color.z, 1)
    }
}

// The detached producer fills this shared allocation before publishing it.
// Its subsequent CPU and GPU consumers only read the vertex memory.
private struct SharedParticleBuffer: @unchecked Sendable {
    let storage: MTLBuffer
}

private struct PreparedFrame: Sendable {
    var key: FrameKey
    var transform: WorldTransform
    var ids: [UInt64] = []
    var buffer: SharedParticleBuffer?
    var legend: ParticleViewportLegend
    var centroids: [SIMD3<Double>?] = [nil, nil]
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
        var maximumMass = [Double](repeating: 0, count: 2)
        var totalMass = [Double](repeating: 0, count: 2)
        var moments = [SIMD3<Double>](repeating: .zero, count: 2)
        for (index, particle) in request.particles.enumerated() {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            let coordinate = transform.normalized(particle.position)
            let position = SIMD3<Float>(coordinate)
            guard position.allFinite else { continue }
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
            storage?.advanced(by: ids.count).initialize(to: RenderVertex(position, color: color))
            ids.append(particle.id)
            if particle.body < 2, particle.mass.isFinite, particle.mass > 0 {
                let body = Int(particle.body)
                if particle.mass > maximumMass[body] {
                    // Normalize weights by the heaviest sample so large SI masses cannot overflow the sum.
                    let factor = maximumMass[body] / particle.mass
                    totalMass[body] *= factor
                    moments[body] *= factor
                    maximumMass[body] = particle.mass
                }
                let mass = particle.mass / maximumMass[body]
                totalMass[body] += mass
                moments[body] += coordinate * mass
            }
        }
        for body in 0..<2 where totalMass[body] > 0 {
            let position = transform.world(moments[body] / totalMass[body])
            if position.allFinite { centroids[body] = position }
        }
        legend = ParticleViewportLegend(field: key.field, scale: scale,
                                        bodyIDs: bodyIDs.sorted(), hasMoreBodies: hasMoreBodies,
                                        gridSpacingMeters: transform.radius * Double(Renderer.gridSpacing))
    }

    func pick(_ click: CGPoint, viewSize: CGSize, matrix: simd_float4x4, markerRadius: Float) -> UInt64? {
        withVertices { vertices in
            var front: (index: Int, depth: Float)?
            var near: (index: Int, distance: Float)?
            for (index, vertex) in vertices.enumerated() {
                if index.isMultiple(of: 4096), Task.isCancelled { return nil }
                let clip = matrix * vertex.position
                guard Camera.contains(clip) else { continue }
                let x = (clip.x / clip.w + 1) * Float(viewSize.width) * 0.5
                let y = (1 - clip.y / clip.w) * Float(viewSize.height) * 0.5
                let dx = x - Float(click.x)
                let dy = y - Float(click.y)
                let distance = dx * dx + dy * dy
                let points = Float(viewSize.height) * Camera.focalLength * markerRadius / clip.w
                let radius = min(max(points, 2), 48) * 0.5
                let depth = clip.z / clip.w
                if distance <= radius * radius, depth < (front?.depth ?? .infinity) {
                    front = (index, depth)
                }
                if distance < (near?.distance ?? 64) { near = (index, distance) }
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
                if Camera.contains(matrix * vertices[index].position) { return ids[index] }
            }
            return nil
        }
    }
}

private struct Camera {
    static let focalLength: Float = 1 / tan(21 * .pi / 180)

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
        let near: Float = 0.02
        let far: Float = 5_000
        let depth = far / (near - far)
        let projection = simd_float4x4(columns: (
            SIMD4(Self.focalLength / max(Float(aspect), 0.05), 0, 0, 0),
            SIMD4(0, Self.focalLength, 0, 0),
            SIMD4(0, 0, depth, -1),
            SIMD4(0, 0, near * depth, 0)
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
}

@MainActor
private final class Renderer {
    nonisolated static let gridSpacing: Float = 0.25
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let particles: MTLRenderPipelineState
    private let lines: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let overlayDepth: MTLDepthStencilState
    private let gridBuffer: MTLBuffer?
    private let gridCount: Int
    private var lineBuffer: MTLBuffer?
    private var lineCount = 0

    init(device: MTLDevice, view: MTKView) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw RenderError.initialization }
        self.queue = queue
        let library = try device.makeLibrary(source: Self.shaders, options: nil)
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
        descriptor.vertexFunction = library.makeFunction(name: "lineVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "lineFragment")
        lines = try device.makeRenderPipelineState(descriptor: descriptor)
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

    func draw(view: MTKView, uniforms: RenderUniforms, frame: PreparedFrame?, showTrails: Bool,
              selected: Int?, onError: @escaping @Sendable (String) -> Void) {
        guard let descriptor = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        var uniforms = uniforms
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)

        if let frame, !frame.ids.isEmpty, let gridBuffer {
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

        if let frame, let particleBuffer = frame.buffer?.storage, !frame.ids.isEmpty {
            let particleCount = frame.ids.count
            encoder.setRenderPipelineState(particles)
            encoder.setDepthStencilState(depth)
            encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: particleCount)
            if let selected, selected < particleCount {
                uniforms.viewport.w = 1
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 1)
                encoder.setDepthStencilState(overlayDepth)
                encoder.drawPrimitives(type: .point, vertexStart: selected, vertexCount: 1)
            }
        }
        encoder.endEncoding()
        command.present(drawable)
        command.addCompletedHandler { result in
            if let error = result.error {
                onError(error.localizedDescription)
            }
        }
        command.commit()
    }

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;

        struct Vertex { float4 position; float4 color; };
        struct Uniforms { float4x4 viewProjection; float4 viewport; };
        struct Point {
            float4 position [[position]];
            float size [[point_size]];
            float3 color;
            float ring;
        };
        struct Line { float4 position [[position]]; float3 color; };

        vertex Point particleVertex(const device Vertex* vertices [[buffer(0)]],
                                    constant Uniforms& uniforms [[buffer(1)]],
                                    uint id [[vertex_id]]) {
            Vertex sample = vertices[id];
            float4 clip = uniforms.viewProjection * sample.position;
            float backing = max(1.0, uniforms.viewport.y);
            float diameter = uniforms.viewport.x * uniforms.viewport.z / max(0.02, clip.w);
            float ring = uniforms.viewport.w;
            diameter = clamp(diameter, 2.0 * backing, 48.0 * backing);
            if (ring > 0.0) {
                diameter = max(diameter + 8.0 * backing, 20.0 * backing);
            }
            return {clip, diameter, sample.color.rgb, ring};
        }

        fragment float4 particleFragment(Point point [[stage_in]], float2 uv [[point_coord]]) {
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
            return float4(point.color * shade, edge);
        }

        vertex Line lineVertex(const device Vertex* vertices [[buffer(0)]],
                               constant Uniforms& uniforms [[buffer(1)]],
                               uint id [[vertex_id]]) {
            Vertex sample = vertices[id];
            return {uniforms.viewProjection * sample.position, sample.color.rgb};
        }

        fragment float4 lineFragment(Line line [[stage_in]]) {
            return float4(line.color, 0.68);
        }
        """
}
