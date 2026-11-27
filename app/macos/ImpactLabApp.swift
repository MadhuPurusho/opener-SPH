import SwiftUI

@MainActor
final class LabAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: LabModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.needsFinalization else { return .terminateNow }
        Task {
            let ready = await model.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: ready)
        }
        return .terminateLater
    }
}

@main
struct ImpactLabApp: App {
    @NSApplicationDelegateAdaptor(LabAppDelegate.self) private var delegate
    @State private var model = LabModel()

    var body: some Scene {
        Window("Impact Lab", id: "workspace") {
            LabWorkspace(model: model)
                .frame(minWidth: 700, minHeight: 500)
                .task {
                    delegate.model = model
                    model.start()
                }
        }
        .defaultSize(width: 1260, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Experiment or Checkpoint…") { model.openPanel() }
                    .keyboardShortcut("o")
                    .disabled(!model.canReplaceScene)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Active Experiment…") { model.saveExperimentPanel() }
                    .keyboardShortcut("s")
                    .disabled(!model.canUseFiles || !model.hasExperiment)
                Menu("Export Snapshot") {
                    ForEach(SnapshotFormat.allCases, id: \.self) { format in
                        Button("\(format.title) (.\(format.fileExtension))…") { model.exportPanel(format) }
                    }
                }
                .disabled(!model.canUseFiles || model.frame == nil)
            }
            CommandMenu("Simulation") {
                Button(model.running ? "Pause" : "Run") { model.toggleRun() }
                    .keyboardShortcut(.return)
                    .disabled(!model.canRun)
                Button("Step") { model.step() }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(!model.canStep)
                Button("Reset Simulation") { model.reset() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.frame == nil || !model.canReplaceScene)
                Divider()
                Button(model.movie != nil ? "Stop MP4" : "Record MP4…") { model.toggleMovieRecording() }
                    .disabled(model.frame == nil || !model.canUseFiles)
                Button(model.isRecording ? "Stop Data Recording" : "Record Run Data…") { model.toggleRecording() }
                    .disabled(model.frame == nil || !model.canUseFiles)
            }
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                Button(model.inspectorVisible ? "Hide Inspector" : "Show Inspector") { model.inspectorVisible.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button("Fit Camera") { model.fitCamera() }
                    .keyboardShortcut("0")
                    .disabled(model.frame == nil)
                Button("Find Particle by ID") {
                    model.inspectorPage = .particle
                    model.inspectorVisible = true
                }
                .disabled(model.frame == nil)
            }
        }
    }
}
