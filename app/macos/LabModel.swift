import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum Encounter: UInt32, CaseIterable, Identifiable {
    case impact, grazing, orbit

    var id: Self { self }

    var title: String {
        switch self {
        case .impact: "Basalt Impact"
        case .grazing: "Grazing Encounter"
        case .orbit: "Binary Orbit"
        }
    }

    var symbol: String {
        switch self {
        case .impact: "burst"
        case .grazing: "arrow.turn.up.right"
        case .orbit: "circle.circle"
        }
    }

    var summary: String {
        switch self {
        case .impact: "A glancing collision of two strengthless bodies."
        case .grazing: "A wider offset between the colliding bodies."
        case .orbit: "Two point masses in circular orbit."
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
            hasExperiment: impact_engine_has_experiment(engine), isRecording: impact_engine_is_recording(engine)
        )
    }

    func isRecording() -> Bool {
        guard let engine else { return false }
        return impact_engine_is_recording(engine.raw)
    }

    func build(_ settings: ImpactExperimentSettings) throws -> LabFrame {
        var error = ImpactBridgeError()
        guard impact_engine_build(try getEngine(), settings, &error) else { throw LabFailure(&error) }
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

    func advance(continuous: Bool = false) throws -> LabFrame {
        let engine = try getEngine()
        let deadline = ContinuousClock.now + .milliseconds(24)
        var error = ImpactBridgeError()
        for _ in 0..<(continuous ? 16 : 1) {
            guard impact_engine_step(engine, &error) else { throw LabFailure(&error) }
            if ContinuousClock.now >= deadline { break }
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
    var issue: LabFailure?
    var panelOpen = false
    var inspectorVisible = true
    var inspectorPage = InspectorPage.diagnostics
    var colorField = ParticleColorField.body
    var logarithmic = false
    var showTrails = true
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
    var needsFinalization: Bool { isRecording || runTask != nil || operationTask != nil }
    var hasExperiment: Bool { frame?.hasExperiment == true }

    var selectedParticle: ViewportParticle? {
        guard let selectedID else { return nil }
        return frame?.particles.first { $0.id == selectedID }
    }

    func start() {
        guard frame == nil, operation == nil else { return }
        perform("Preparing the encounter") { [self] in
            let initial = try await worker.frame()
            draft = initial.settings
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
        hasDraftEdits = true
        inspectorPage = .setup
        inspectorVisible = true
    }

    func updateDraft<Value>(_ keyPath: WritableKeyPath<ImpactExperimentSettings, Value>, _ value: Value) {
        draft[keyPath: keyPath] = value
        hasDraftEdits = true
    }

    func matchLatticeResolution() {
        guard draft.targetParticles > 0, draft.targetRadius > 0 else { return }
        let spacing = pow(4 * Double.pi / (3 * Double(draft.targetParticles)), 1.0 / 3) * draft.targetRadius
        draft.smoothingLength = 1.2 * spacing
        if encounter != .orbit { draft.softening = 0.5 * draft.smoothingLength }
        hasDraftEdits = true
    }

    func revertDraft() {
        if let frame {
            draft = frame.settings
            hasDraftEdits = false
        }
    }

    func build() {
        let settings = draft
        perform("Building initial conditions") { [self] in
            let next = try await worker.build(settings)
            activeName = Encounter(rawValue: settings.preset)?.title ?? "Experiment"
            sourceName = "Built in Impact Lab"
            draft = next.settings
            hasDraftEdits = false
            publish(next, startingNewRun: true)
        }
    }

    func reset() {
        guard frame != nil else { return }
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
                    publish(try await worker.advance(continuous: true))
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
        guard canUseFiles else { return }
        let panel = NSOpenPanel()
        panel.title = "Open Experiment or Checkpoint"
        panel.allowedContentTypes = [type(for: "ini"), type(for: "impact")]
        present(panel) { [self] url in
            perform("Opening \(url.lastPathComponent)") { [self] in
                let next = try await worker.open(url)
                sourceName = url.lastPathComponent
                activeName = url.deletingPathExtension().lastPathComponent
                draft = next.settings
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

    func prepareToQuit() async -> Bool {
        quitting = true
        running = false
        await operationTask?.value
        await runTask?.value
        do {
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
