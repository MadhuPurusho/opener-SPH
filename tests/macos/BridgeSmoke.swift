import Foundation

func verify(_ condition: Bool, _ message: @autoclosure () -> String) {
    precondition(condition, message())
}

func runSmokeTest(in workspace: URL) throws {
    let files = FileManager.default
    var error = ImpactBridgeError()

    func errorMessage() -> String {
        withUnsafePointer(to: &error) { pointer in
            String(cString: impact_error_message(pointer))
        }
    }

    func check(_ success: Bool) {
        verify(success, errorMessage())
    }

    guard let engine = impact_engine_create(&error) else {
        fatalError(errorMessage())
    }
    defer { impact_engine_destroy(engine) }

    var frame = ImpactFrameInfo()
    check(impact_engine_read_frame(engine, &frame, &error))
    verify(frame.particleCount > 2 && frame.energyChange == 0, "The default encounter starts at its initial state")

    var settings = ImpactExperimentSettings()
    check(impact_experiment_preset(2, &settings, &error))
    settings.smoothingLength = 4321
    check(impact_engine_build(engine, settings, &error))
    check(impact_engine_read_frame(engine, &frame, &error))
    verify(frame.particleCount == 2 && !frame.hydrodynamics, "Binary orbit has two collisionless particles")

    var particles = Array(repeating: ImpactRenderParticle(), count: frame.particleCount)
    let copied = particles.withUnsafeMutableBufferPointer {
        impact_engine_copy_particles(engine, $0.baseAddress, $0.count)
    }
    verify(copied == 2 && particles[1].body == 1 && particles[1].mass > 0, "The renderer receives the complete frame")

    let experiment = workspace.appendingPathComponent("experiment.ini").path(percentEncoded: false)
    check(impact_engine_save_experiment(engine, experiment, &error))
    check(impact_engine_open_experiment(engine, experiment, &error))
    verify(impact_engine_settings(engine).smoothingLength == 4321, "A custom solver scale survives save and reopen")

    let recording = workspace.appendingPathComponent("recording")
    check(impact_engine_start_recording(engine, recording.path(percentEncoded: false), &error))
    settings.targetRadius = -1
    let invalidBuild = impact_engine_build(engine, settings, &error)
    verify(!invalidBuild && !errorMessage().isEmpty, "An invalid edit reports a build failure")
    verify(impact_engine_is_recording(engine), "An invalid edit leaves the current recording active")

    for _ in 0..<21 {
        check(impact_engine_step(engine, &error))
    }
    check(impact_engine_stop_recording(engine, &error))
    verify(!impact_engine_is_recording(engine), "Stopping a recording clears its active state")

    let diagnostics = try String(contentsOf: recording.appendingPathComponent("diagnostics.csv"), encoding: .utf8)
    let frames = try String(contentsOf: recording.appendingPathComponent("frames.vtk.series"), encoding: .utf8)
    verify(diagnostics.split(separator: "\n").count == 23, "Recording writes the header, initial state, and every accepted step")
    verify(frames.contains("frame_000002.vtk"), "Stopping adds the final snapshot after the periodic snapshot")

    let checkpoint = workspace.appendingPathComponent("checkpoint.impact")
    let checkpointPath = checkpoint.path(percentEncoded: false)
    check(impact_engine_export_snapshot(engine, checkpointPath, 0, &error))
    check(impact_engine_export_snapshot(engine, checkpointPath, 0, &error))
    let csv = workspace.appendingPathComponent("snapshot.csv").path(percentEncoded: false)
    let vtk = workspace.appendingPathComponent("snapshot.vtk").path(percentEncoded: false)
    check(impact_engine_export_snapshot(engine, csv, 1, &error))
    check(impact_engine_export_snapshot(engine, vtk, 2, &error))
    check(impact_engine_open_checkpoint(engine, checkpointPath, &error))
    verify(!impact_engine_has_experiment(engine), "An opened checkpoint is the active session")
    try files.removeItem(at: checkpoint)

    check(impact_engine_step(engine, &error))
    check(impact_engine_read_frame(engine, &frame, &error))
    verify(frame.step == 22, "A restored checkpoint can advance")
    check(impact_engine_reset(engine, &error))
    check(impact_engine_read_frame(engine, &frame, &error))
    verify(frame.step == 21 && frame.energyChange == 0, "Reset restores the checkpoint even after its source is removed")

    let obstructed = workspace.appendingPathComponent("obstructed-recording")
    check(impact_engine_start_recording(engine, obstructed.path(percentEncoded: false), &error))
    try files.moveItem(at: obstructed, to: workspace.appendingPathComponent("previous-recording"))
    try Data().write(to: obstructed)
    // The open diagnostics stream survives the move. The next periodic snapshot cannot open its path.
    for _ in 0..<19 {
        check(impact_engine_step(engine, &error))
    }
    let failedWrite = impact_engine_step(engine, &error)
    verify(!failedWrite && !errorMessage().isEmpty, "A recording failure surfaces to the caller")
    verify(!impact_engine_is_recording(engine), "A recording failure clears its active state")
    check(impact_engine_read_frame(engine, &frame, &error))
    verify(frame.step == 41, "A recording failure preserves the accepted physics step")
}

let workspace = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try runSmokeTest(in: workspace)
print("Native bridge smoke test passed.")
