import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum Encounter: UInt32, CaseIterable, Identifiable {
    case impact, grazing, orbit, accretion

    var id: Self { self }

    var title: String {
        switch self {
        case .impact: "Basalt Impact"
        case .grazing: "Grazing Encounter"
        case .orbit: "Binary Orbit"
        case .accretion: "Slow Accretion"
        }
    }

    var symbol: String {
        switch self {
        case .impact: "burst"
        case .grazing: "arrow.turn.up.right"
        case .orbit: "circle.circle"
        case .accretion: "circle.dotted.circle"
        }
    }

    var summary: String {
        switch self {
        case .impact: "A high speed collision between two basalt bodies."
        case .grazing: "A wider offset between the colliding bodies."
        case .orbit: "Two point masses in circular orbit."
        case .accretion: "A slow, gravitationally bound collision. Run past contact to watch material settle."
        }
    }
}

enum SnapshotFormat: UInt32, CaseIterable {
    case checkpoint, csv, vtk

    var title: String {
        switch self {
        case .checkpoint: "Checkpoint"
        case .csv: "Particle Table"
        case .vtk: "ParaView Data"
        }
    }

    var fileExtension: String {
        switch self {
        case .checkpoint: "impact"
        case .csv: "csv"
        case .vtk: "vtk"
        }
    }
}

enum RenderCadence: Int, CaseIterable {
    case automatic = 0
    case everyStep = 1
    case everySecondStep = 2
    case everyThirdStep = 3
    case everyFourthStep = 4

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .everyStep: "Every step"
        default: "Every \(rawValue) steps"
        }
    }
}

enum InspectorPage: String, CaseIterable, Identifiable {
    case setup = "Setup"
    case diagnostics = "Diagnostics"
    case particle = "Particle"

    var id: Self { self }
}

struct ConservationSample: Identifiable {
    let id: UInt64
    let time: Double
    let change: Double
}

struct LabFrame: Sendable {
    let info: ImpactFrameInfo
    let particles: [ViewportParticle]
    let settings: ImpactExperimentSettings
    let sceneBodies: [ImpactSceneBody]
    let hasExperiment: Bool
    let isRecording: Bool
}

struct LabFailure: LocalizedError, Sendable {
    let message: String

    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }

    init(_ error: inout ImpactBridgeError) {
        self.message = String(cString: impact_error_message(&error))
    }
}

private final class EngineHandle {
    let raw: OpaquePointer

    init() throws {
        var error = ImpactBridgeError()
        guard let raw = impact_engine_create(&error) else { throw LabFailure(&error) }
        self.raw = raw
    }

    deinit { impact_engine_destroy(raw) }
}

actor LabWorker {
    private var engine: EngineHandle?

    private func getEngine() throws -> OpaquePointer {
        if let engine { return engine.raw }
        let newEngine = try EngineHandle()
        engine = newEngine
        return newEngine.raw
    }

    func frame() throws -> LabFrame {
        let engine = try getEngine()
        var info = ImpactFrameInfo()
        var error = ImpactBridgeError()
        guard impact_engine_read_frame(engine, &info, &error) else { throw LabFailure(&error) }

        let samples = [ImpactRenderParticle](unsafeUninitializedCapacity: info.particleCount) { buffer, count in
            count = impact_engine_copy_particles(engine, buffer.baseAddress, buffer.count)
        }
        let particles = samples.map { sample in
            ViewportParticle(
                id: sample.id, x: sample.x, y: sample.y, z: sample.z,
                density: sample.density, internalEnergy: sample.internalEnergy,
                speed: sample.speed, pressure: sample.pressure, body: sample.body, mass: sample.mass
            )
        }
        return LabFrame(
            info: info, particles: particles, settings: impact_engine_settings(engine),
            sceneBodies: [ImpactSceneBody](unsafeUninitializedCapacity: impact_engine_scene_body_count(engine)) {
                buffer, count in
                count = impact_engine_copy_scene_bodies(engine, buffer.baseAddress, buffer.count)
            },
            hasExperiment: impact_engine_has_experiment(engine), isRecording: impact_engine_is_recording(engine)
        )
    }

    func isRecording() -> Bool {
        guard let engine else { return false }
        return impact_engine_is_recording(engine.raw)
    }

    func build(_ settings: ImpactExperimentSettings, bodies: [ImpactSceneBody]) throws -> LabFrame {
        var error = ImpactBridgeError()
        let engine = try getEngine()
        let built = bodies.isEmpty ? impact_engine_build(engine, settings, &error) : bodies.withUnsafeBufferPointer {
            impact_engine_build_scene(engine, settings, $0.baseAddress, $0.count, &error)
        }
        guard built else { throw LabFailure(&error) }
        return try frame()
    }

    func open(_ url: URL) throws -> LabFrame {
        let engine = try getEngine()
        var error = ImpactBridgeError()
        let opened = url.path.withCString { path in
            if url.pathExtension.lowercased() == "impact" {
                impact_engine_open_checkpoint(engine, path, &error)
            } else {
                impact_engine_open_experiment(engine, path, &error)
            }
        }
        guard opened else { throw LabFailure(&error) }
        return try frame()
    }

    func reset() throws -> LabFrame {
        var error = ImpactBridgeError()
        guard impact_engine_reset(try getEngine(), &error) else { throw LabFailure(&error) }
        return try frame()
    }

    func advance(cadence: RenderCadence = .everyStep,
                 shouldContinue: @MainActor @Sendable () -> Bool = { true }) async throws -> LabFrame {
        let engine = try getEngine()
        let automatic = cadence == .automatic
        let deadline = ContinuousClock.now + .milliseconds(24)
        var error = ImpactBridgeError()
        let steps = automatic ? 16 : cadence.rawValue
        for index in 0..<steps {
            if index > 0 {
                if automatic && ContinuousClock.now >= deadline { break }
                if !(await shouldContinue()) { break }
            }
            guard impact_engine_step(engine, &error) else { throw LabFailure(&error) }
        }
        return try frame()
    }

    func saveExperiment(to url: URL) throws {
        let engine = try getEngine()
        var error = ImpactBridgeError()
        guard url.path.withCString({ impact_engine_save_experiment(engine, $0, &error) }) else {
            throw LabFailure(&error)
        }
    }

    func export(_ format: SnapshotFormat, to url: URL) throws {
        let engine = try getEngine()
        var error = ImpactBridgeError()
        guard url.path.withCString({ impact_engine_export_snapshot(engine, $0, format.rawValue, &error) }) else {
            throw LabFailure(&error)
        }
    }

    func startRecording(at url: URL) throws {
        let engine = try getEngine()
        var error = ImpactBridgeError()
        guard url.path.withCString({ impact_engine_start_recording(engine, $0, &error) }) else {
            throw LabFailure(&error)
        }
    }

    func stopRecording() throws {
        guard let engine else { return }
        var error = ImpactBridgeError()
        guard impact_engine_stop_recording(engine.raw, &error) else { throw LabFailure(&error) }
    }
}

@MainActor @Observable
final class LabModel {
    private let worker = LabWorker()
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var quitting = false
    private(set) var frame: LabFrame?
    private(set) var frameRevision: UInt64 = 0
    private(set) var sceneRevision: UInt64 = 0
    private(set) var cameraReset: UInt64 = 0
    private(set) var samples: [ConservationSample] = []
    private(set) var activeName = Encounter.impact.title
    private(set) var sourceName = "Built-in preset"
    private(set) var running = false
    private(set) var waitingForStep = false
    private(set) var operation: String?
    private(set) var isRecording = false
    private(set) var feedback: String?
    private(set) var hasDraftEdits = false
    private(set) var draft = ImpactExperimentSettings()
    private(set) var draftBodies: [ImpactSceneBody] = []
    private(set) var selectedBodyID: UInt32?
    var issue: LabFailure?
    var panelOpen = false
    var inspectorVisible = true
    var inspectorPage = InspectorPage.diagnostics
    var colorField = ParticleColorField.body
    var logarithmic = false
    var showTrails = true
    var showGrid = true
    var rendering = ParticleRendering.surface
    var renderCadence = RenderCadence.automatic
    var showImpactHeat = true
    var liquidFallback = false
    var bodyTextures: [UInt32: PlanetTexture] = [:]
    private(set) var movie: ViewportMovie?
    var pointScale = 1.0
    var selectedID: UInt64?
    var lookupID = ""
    var lookupFeedback: String?
    var rendererError: String?
    var viewportLegend: ParticleViewportLegend?

    var encounter: Encounter { Encounter(rawValue: draft.preset) ?? .impact }
    var canRun: Bool { frame != nil && operation == nil && !panelOpen && (!waitingForStep || running) }
    var canStep: Bool { canRun && !running }
    var canUseFiles: Bool { operation == nil && !panelOpen }
    var canReplaceScene: Bool { canUseFiles && movie == nil }
    var needsFinalization: Bool { isRecording || movie != nil || runTask != nil || operationTask != nil }
    var hasExperiment: Bool { frame?.hasExperiment == true }
    var hasLatticeObjects: Bool {
        draftBodies.isEmpty ? encounter != .orbit : draftBodies.contains { !$0.pointMass }
    }
    var allowsHydrodynamics: Bool {
        draftBodies.isEmpty ? encounter != .orbit : !draftBodies.contains { $0.pointMass }
    }
    var objects: [ImpactSceneBody] {
        if !draftBodies.isEmpty { return draftBodies }
        var bodies = Array(repeating: ImpactSceneBody(), count: 2)
        let resolved = bodies.withUnsafeMutableBufferPointer {
            impact_experiment_preset_bodies(draft, $0.baseAddress)
        }
        return resolved ? bodies : []
    }
    var selectedBody: ImpactSceneBody? { objects.first { $0.id == selectedBodyID } }
    var contactEscapeSpeed: Double? {
        let bodies = objects
        guard draft.gravity != 2, bodies.count == 2, bodies.allSatisfy({ !$0.pointMass }) else { return nil }
        let first = bodies[0].radius, second = bodies[1].radius
        // Use the smooth-sphere mass estimate for the two initial bodies.
        let mass = (4 * Double.pi / 3) * draft.density * (pow(first, 3) + pow(second, 3))
        let speed = sqrt(2 * draft.gravitationalConstant * mass / hypot(first + second, draft.softening))
        return speed.isFinite && speed > 0 ? speed : nil
    }
    var visibleSelection: UInt32? {
        guard let id = selectedBodyID, let frame, frame.hasExperiment else { return nil }
        let exists = frame.sceneBodies.isEmpty ? id < 2 : frame.sceneBodies.contains { $0.id == id }
        return exists ? id : nil
    }

    var selectedParticle: ViewportParticle? {
        guard let selectedID else { return nil }
        return frame?.particles.first { $0.id == selectedID }
    }

    func start() {
        guard frame == nil, operation == nil else { return }
        perform("Preparing the encounter") { [self] in
            let initial = try await worker.frame()
            draft = initial.settings
            draftBodies = initial.sceneBodies
            publish(initial, startingNewRun: true)
        }
    }

    func stage(_ encounter: Encounter) {
        var settings = ImpactExperimentSettings()
        var error = ImpactBridgeError()
        guard impact_experiment_preset(encounter.rawValue, &settings, &error) else {
            issue = LabFailure(&error)
            return
        }
        draft = settings
        draftBodies = []
        selectedBodyID = nil
        hasDraftEdits = true
        inspectorPage = .setup
        inspectorVisible = true
    }

    func updateDraft<Value>(_ keyPath: WritableKeyPath<ImpactExperimentSettings, Value>, _ value: Value) {
        draft[keyPath: keyPath] = value
        hasDraftEdits = true
    }

    func matchLatticeResolution() {
        let radius = draftBodies.filter { !$0.pointMass }.map(\.radius).max() ?? draft.targetRadius
        guard draft.targetParticles > 0, radius > 0 else { return }
        let spacing = cbrt(4 * Double.pi / (3 * Double(draft.targetParticles))) * radius
        draft.smoothingLength = 1.2 * spacing
        if hasLatticeObjects { draft.softening = 0.5 * draft.smoothingLength }
        hasDraftEdits = true
    }

    func revertDraft() {
        if let frame {
            draft = frame.settings
            draftBodies = frame.sceneBodies
            selectedBodyID = nil
            hasDraftEdits = false
        }
    }

    func build() {
        guard canReplaceScene else { return }
        let settings = draft
        let bodies = draftBodies
        let selection = selectedBodyID
        perform("Building initial conditions") { [self] in
            let next = try await worker.build(settings, bodies: bodies)
            activeName = bodies.isEmpty ? (Encounter(rawValue: settings.preset)?.title ?? "Experiment") : "Custom Encounter"
            sourceName = "Built in Impact Lab"
            draft = next.settings
            draftBodies = next.sceneBodies
            let bodyIDs = Set(next.sceneBodies.isEmpty ? [0, 1] : next.sceneBodies.map(\.id))
            bodyTextures = bodyTextures.filter { bodyIDs.contains($0.key) }
            hasDraftEdits = false
            publish(next, startingNewRun: true)
            if let selection { selectBody(selection) }
        }
    }

    func selectBody(_ id: UInt32?) {
        selectedBodyID = id.flatMap { id in objects.contains { $0.id == id } ? id : nil }
        select(nil)
        inspectorPage = .setup
        inspectorVisible = true
    }

    func pickBody(_ particleID: UInt64?) {
        guard let particleID else { selectBody(nil); return }
        guard let particle = frame?.particles.first(where: { $0.id == particleID }) else { return }
        if hasExperiment {
            selectBody(particle.body)
        } else {
            select(particleID)
        }
    }

    func updateBody(_ edit: (inout ImpactSceneBody) -> Void) {
        var bodies = objects
        guard let index = bodies.firstIndex(where: { $0.id == selectedBodyID }) else { return }
        edit(&bodies[index])
        draftBodies = bodies
        hasDraftEdits = true
    }

    func addBody() {
        var bodies = objects
        guard hasExperiment, !bodies.isEmpty, bodies.count < 64 else { return }
        let occupied = Set(bodies.map(\.id) + (frame?.sceneBodies.map(\.id) ?? []) + [0, 1])
        guard let id = (UInt32(2)...UInt32(129)).first(where: { !occupied.contains($0) }) else { return }
        let radius = (bodies.map(\.radius).max() ?? draft.targetRadius) * 0.4
        let rightEdge = bodies.map { $0.x + $0.radius }.max() ?? 0
        bodies.append(ImpactSceneBody(id: id, pointMass: !hasLatticeObjects, radius: radius,
                                     x: rightEdge + 2 * radius, y: 0, z: 0, vx: 0, vy: 0, vz: 0))
        draftBodies = bodies
        hasDraftEdits = true
        selectBody(id)
    }

    func removeSelectedBody() {
        let bodies = objects
        guard hasExperiment, bodies.count > 1, let selectedBodyID else { return }
        draftBodies = bodies.filter { $0.id != selectedBodyID }
        hasDraftEdits = true
        selectBody(nil)
    }

    func reset() {
        guard frame != nil, canReplaceScene else { return }
        perform("Resetting to the starting state") { [self] in
            let next = try await worker.reset()
            publish(next, startingNewRun: true)
        }
    }

    func toggleRun() {
        if running {
            running = false
            return
        }
        guard canRun, runTask == nil else { return }
        running = true
        waitingForStep = true
        runTask = Task { [self] in
            defer {
                running = false
                waitingForStep = false
                runTask = nil
            }
            do {
                while running {
                    let next = try await worker.advance(cadence: renderCadence) { [self] in running }
                    publish(next)
                    if running { try await Task.sleep(for: .milliseconds(10)) }
                }
            } catch {
                await report(error, refreshFrame: true)
            }
        }
    }

    func step() {
        guard canStep else { return }
        perform("Advancing one step", refreshOnFailure: true) { [self] in
            publish(try await worker.advance())
        }
    }

    func fitCamera() { cameraReset &+= 1 }

    func select(_ id: UInt64?) {
        selectedID = id
        lookupID = id.map(String.init) ?? ""
        lookupFeedback = nil
        if id != nil {
            selectedBodyID = nil
            inspectorPage = .particle
            inspectorVisible = true
        }
    }

    func findParticle() {
        guard let id = UInt64(lookupID.trimmingCharacters(in: .whitespacesAndNewlines)),
              frame?.particles.contains(where: { $0.id == id }) == true else {
            lookupFeedback = "No particle with that ID in this frame."
            return
        }
        select(id)
    }

    func openPanel() {
        guard canReplaceScene else { return }
        let panel = NSOpenPanel()
        panel.title = "Open Experiment or Checkpoint"
        panel.allowedContentTypes = [type(for: "ini"), type(for: "impact")]
        present(panel) { [self] url in
            perform("Opening \(url.lastPathComponent)") { [self] in
                let next = try await worker.open(url)
                sourceName = url.lastPathComponent
                activeName = url.deletingPathExtension().lastPathComponent
                draft = next.settings
                draftBodies = next.sceneBodies
                bodyTextures.removeAll()
                hasDraftEdits = false
                publish(next, startingNewRun: true)
            }
        }
    }

    func saveExperimentPanel() {
        guard canUseFiles, hasExperiment else { return }
        let panel = NSSavePanel()
        panel.title = "Save Active Experiment"
        panel.nameFieldStringValue = "\(activeName).ini"
        panel.allowedContentTypes = [type(for: "ini")]
        if hasDraftEdits { panel.message = "Draft edits will be applied the next time you build initial conditions." }
        present(panel) { [self] url in
            perform("Saving experiment", resumeAfterSuccess: true) { [self] in
                try await worker.saveExperiment(to: url)
                feedback = "Saved \(url.lastPathComponent)"
            }
        }
    }

    func exportPanel(_ format: SnapshotFormat) {
        guard canUseFiles, frame != nil else { return }
        let panel = NSSavePanel()
        panel.title = "Export \(format.title)"
        panel.allowedContentTypes = [type(for: format.fileExtension)]
        panel.nameFieldStringValue = "snapshot.\(format.fileExtension)"
        present(panel) { [self] url in
            perform("Exporting snapshot", resumeAfterSuccess: true) { [self] in
                try await worker.export(format, to: url)
                feedback = "Exported \(url.lastPathComponent)"
            }
        }
    }

    func toggleRecording() {
        guard canUseFiles, frame != nil else { return }
        if isRecording {
            perform("Finishing the recording", resumeAfterSuccess: true) { [self] in
                try await worker.stopRecording()
                feedback = "Recording saved"
            }
        } else {
            let panel = NSOpenPanel()
            panel.title = "Choose a Folder for the Run"
            panel.message = "Impact Lab creates a new folder for checkpoints, diagnostics and snapshots."
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Record Here"
            present(panel) { [self] parent in
                let id = UUID().uuidString.prefix(8)
                let directory = parent.appendingPathComponent("impact-run-\(id)", isDirectory: true)
                perform("Starting the recording", resumeAfterSuccess: true) { [self] in
                    try await worker.startRecording(at: directory)
                    feedback = "Recording to \(directory.lastPathComponent)"
                }
            }
        }
    }

    func toggleMovieRecording() {
        guard canUseFiles, frame != nil else { return }
        if let movie {
            self.movie = nil
            perform("Saving MP4", resumeAfterSuccess: true) { [self] in
                try await movie.finish()
                feedback = "Saved \(movie.destination.lastPathComponent)"
            }
        } else {
            let followBody = visibleSelection
            let panel = NSSavePanel()
            panel.title = "Record Viewport"
            panel.nameFieldStringValue = "Impact Lab.mp4"
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.prompt = "Record"
            if followBody != nil { panel.message = "The camera will follow the selected object." }
            present(panel) { [weak self] destination in
                self?.movie = ViewportMovie(destination: destination, followBody: followBody) { [weak self] movie, issue in
                    guard let self, self.movie === movie else { return }
                    self.movie = nil
                    self.issue = issue
                }
            }
        }
    }

    func prepareToQuit() async -> Bool {
        quitting = true
        running = false
        await operationTask?.value
        await runTask?.value
        do {
            if let movie {
                self.movie = nil
                try await movie.finish()
            }
            try await worker.stopRecording()
            isRecording = false
            return true
        } catch {
            quitting = false
            await report(error)
            return false
        }
    }

    private func publish(_ next: LabFrame, startingNewRun: Bool = false) {
        frame = next
        frameRevision &+= 1
        isRecording = next.isRecording
        if startingNewRun {
            sceneRevision &+= 1
            samples.removeAll(keepingCapacity: true)
            select(nil)
            selectedBodyID = nil
            fitCamera()
            feedback = nil
        }
        let info = next.info
        if samples.last?.id != info.step {
            if samples.count >= 600 { samples.removeFirst(120) }
            samples.append(ConservationSample(id: info.step, time: info.time, change: info.energyChange))
        }
    }

    private func perform(
        _ title: String,
        refreshOnFailure: Bool = false,
        resumeAfterSuccess: Bool = false,
        _ action: @escaping @MainActor () async throws -> Void
    ) {
        guard operationTask == nil, !quitting else { return }
        let wasRunning = running
        running = false
        operation = title
        feedback = nil
        operationTask = Task { [self] in
            var resume = false
            defer {
                operation = nil
                operationTask = nil
                if resume && !quitting { toggleRun() }
            }
            await runTask?.value
            do {
                try await action()
                isRecording = await worker.isRecording()
                resume = wasRunning && resumeAfterSuccess && issue == nil
            } catch {
                await report(error, refreshFrame: refreshOnFailure)
            }
        }
    }

    private func report(_ error: Error, refreshFrame: Bool = false) async {
        if refreshFrame, let recovered = try? await worker.frame() { publish(recovered) }
        isRecording = await worker.isRecording()
        issue = LabFailure(error.localizedDescription)
    }

    private func type(for suffix: String) -> UTType {
        UTType(filenameExtension: suffix) ?? .data
    }

    private func present(_ panel: NSSavePanel, action: @escaping @MainActor (URL) -> Void) {
        panelOpen = true
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard let self else { return }
            panelOpen = false
            if response == .OK, let url = panel?.url { action(url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}
