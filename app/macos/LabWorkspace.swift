import Charts
import SwiftUI

struct LabWorkspace: View {
    @Bindable var model: LabModel
    @State private var split = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $split) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 270)
        } detail: {
            workspace
                .navigationTitle(model.activeName)
                .navigationSubtitle(model.sourceName)
                .toolbar { toolbar }
                .inspector(isPresented: $model.inspectorVisible) {
                    inspector
                        .inspectorColumnWidth(min: 245, ideal: 300, max: 410)
                }
        }
        .navigationSplitViewStyle(.balanced)
        .alert("Impact Lab Couldn’t Complete the Action", isPresented: Binding(
            get: { model.issue != nil },
            set: { if !$0 { model.issue = nil } }
        )) {
            Button("OK", role: .cancel) { model.issue = nil }
        } message: {
            Text(model.issue?.message ?? "")
        }
    }

    private var sidebar: some View {
        List {
            Section("Presets") {
                ForEach(Encounter.allCases) { encounter in
                    Button {
                        model.stage(encounter)
                    } label: {
                        HStack {
                            Label(encounter.title, systemImage: encounter.symbol)
                            Spacer(minLength: 0)
                            if model.hasDraftEdits && model.encounter == encounter {
                                Image(systemName: "pencil")
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("Draft")
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(encounter.summary)
                    .disabled(model.frame == nil || model.operation != nil)
                }
            }

            Section("Display") {
                Picker("Color by", selection: $model.colorField) {
                    ForEach(ParticleColorField.allCases) { field in
                        Text(field.title).tag(field)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Color by")
                .help("Choose the quantity used to color particles")
                Toggle("Logarithmic scale", isOn: $model.logarithmic)
                    .disabled(model.colorField == .body)
                Toggle("Center of mass trails", isOn: $model.showTrails)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Point size")
                    Slider(value: $model.pointScale, in: 0.35...2) { Text("Point size") }
                        .labelsHidden()
                        .accessibilityLabel("Point size")
                }
                .padding(.vertical, 3)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Impact Lab")
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            viewport
            Divider()
            statusBar
                .background(.background)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var viewport: some View {
        ZStack {
            Color(red: 0.036, green: 0.047, blue: 0.071)
            if let frame = model.frame {
                ParticleViewport(
                    particles: frame.particles,
                    frameRevision: model.frameRevision,
                    colorField: model.colorField,
                    selectedID: model.selectedID,
                    cameraReset: model.cameraReset,
                    logarithmic: model.logarithmic,
                    showTrails: model.showTrails,
                    pointScale: model.pointScale,
                    smoothingLength: frame.info.smoothingLength,
                    sceneRevision: model.sceneRevision,
                    onSelect: model.select,
                    onRenderError: { model.rendererError = $0 },
                    onLegend: { model.viewportLegend = $0 }
                )
                .accessibilityLabel("Three-dimensional particle simulation")

                if let message = model.rendererError {
                    ContentUnavailableView(
                        "Viewport Unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(message)
                    )
                    .foregroundStyle(.white)
                } else {
                    VStack {
                        HStack {
                            Spacer()
                            cameraControls
                        }
                        Spacer()
                        HStack(alignment: .bottom) {
                            if let legend = model.viewportLegend {
                                viewportLegend(legend, hydrodynamics: frame.info.hydrodynamics)
                            }
                            Spacer()
                        }
                    }
                    .padding(20)
                }
            } else if model.operation != nil {
                ProgressView("Preparing encounter…")
                    .colorScheme(.dark)
            } else {
                ContentUnavailableView {
                    Label("No Encounter", systemImage: "circle.dotted")
                } actions: {
                    Button("Load Default Encounter") { model.start() }
                        .buttonStyle(.glass)
                }
                .colorScheme(.dark)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .layoutPriority(1)
        .clipped()
    }

    private var cameraControls: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: model.fitCamera) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Fit Camera")
                .help("Fit camera (⌘0)")

                Menu {
                    Text("Drag to orbit")
                    Text("Shift-drag to pan")
                    Text("Scroll to zoom")
                    Text("Click to select a particle")
                    Divider()
                    Text("Arrow keys orbit when the viewport has focus")
                    Text("Shift-arrow keys pan")
                    Text("+ and − zoom, 0 fits")
                    Button("Find Particle by ID…") { showInspector(.particle) }
                } label: {
                    Image(systemName: "questionmark")
                        .font(.system(size: 15, weight: .medium))
                        .frame(minWidth: 23, minHeight: 28)
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .menuIndicator(.hidden)
                .accessibilityLabel("Viewport Controls")
                .help("Viewport controls")
            }
        }
        .colorScheme(.dark)
    }

    @ViewBuilder
    private func viewportLegend(_ legend: ParticleViewportLegend, hydrodynamics: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(legend.field.title)
                .font(.subheadline.weight(.semibold))
            if legend.field == .body {
                HStack(spacing: 10) {
                    ForEach(legend.bodyIDs.prefix(3), id: \.self) { body in
                        Label("Body \(body)", systemImage: "circle.fill")
                            .foregroundStyle(ParticleColorScale.bodyColor(body))
                    }
                    if legend.hasMoreBodies || legend.bodyIDs.count > 3 {
                        Text("More bodies")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if !hydrodynamics && (legend.field == .density || legend.field == .pressure) {
                Text("Hydrodynamics is off")
            } else {
                scalarLegend(legend.scale, unit: legend.field.unit)
            }
            if legend.gridSpacingMeters.isFinite && legend.gridSpacingMeters > 0 {
                let meters = legend.gridSpacingMeters
                let spacing = (meters >= 1_000 ? meters / 1_000 : meters)
                    .formatted(.number.precision(.significantDigits(1...3)))
                Text("Grid spacing \(spacing) \(meters >= 1_000 ? "km" : "m")")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .foregroundStyle(.white)
        .background(Color(red: 0.055, green: 0.068, blue: 0.096), in: .rect(cornerRadius: 10))
        .colorScheme(.dark)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }

    private var statusBar: some View {
        HStack(spacing: 15) {
            if let operation = model.operation {
                ProgressView().controlSize(.small)
                Text(operation)
            } else {
                Label(model.running ? "Running" : (model.waitingForStep ? "Pausing" : "Paused"),
                      systemImage: model.running ? "play.fill" : "pause.fill")
                    .foregroundStyle(model.running ? Color.accentColor : Color.secondary)
            }

            if let info = model.frame?.info {
                Divider().frame(height: 15)
                Text("\(info.time.formatted(.number.precision(.fractionLength(2)))) s")
                    .monospacedDigit()
                    .accessibilityLabel("Simulation time \(info.time.formatted()) seconds")
                Text("Step \(info.step.formatted())")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if model.isRecording {
                Label("Recording", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
            } else if let feedback = model.feedback {
                Text(feedback)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(feedback)
            }
        }
        .font(.subheadline)
        .lineLimit(1)
        .padding(.horizontal, 17)
        .frame(height: 42)
        .accessibilityElement(children: .contain)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Button(action: model.toggleRun) {
                Label(model.running ? "Pause" : "Run", systemImage: model.running ? "pause.fill" : "play.fill")
            }
            .tint(.accentColor)
            .disabled(!model.canRun)
            .help(model.running ? "Pause simulation (⌘↩)" : "Run simulation (⌘↩)")

            Button(action: model.step) {
                Label("Step", systemImage: "forward.frame.fill")
            }
            .disabled(!model.canStep)
            .help("Advance one step (⇧⌘↩)")

            Button(action: model.reset) {
                Label("Reset Simulation", systemImage: "arrow.counterclockwise")
            }
            .disabled(model.frame == nil || !model.canUseFiles)
            .help("Reset simulation (⇧⌘R)")
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup(placement: .automatic) {
            Button(action: model.toggleRecording) {
                Label(model.isRecording ? "Stop Recording" : "Record Run",
                      systemImage: model.isRecording ? "stop.circle.fill" : "record.circle")
            }
            .tint(model.isRecording ? .red : nil)
            .disabled(model.frame == nil || !model.canUseFiles)
            .help(model.isRecording ? "Stop recording" : "Record run")

            Menu {
                Button("Open Experiment or Checkpoint…", action: model.openPanel)
                Button("Save Active Experiment…", action: model.saveExperimentPanel)
                    .disabled(!model.hasExperiment)
                Divider()
                ForEach(SnapshotFormat.allCases, id: \.self) { format in
                    Button("Export \(format.title) (.\(format.fileExtension))…") { model.exportPanel(format) }
                }
            } label: {
                Label("Files", systemImage: "folder")
            }
            .disabled(!model.canUseFiles)
            .help("Open, save and export files")
        }

        ToolbarSpacer(.fixed)

        ToolbarItem(placement: .automatic) {
            Button {
                model.inspectorVisible.toggle()
            } label: {
                Label(model.inspectorVisible ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.right")
            }
            .help("Toggle inspector (⌥⌘I)")
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $model.inspectorPage) {
                ForEach(InspectorPage.allCases) { page in Text(page.rawValue).tag(page) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Inspector section")
            .padding(12)
            Divider()
            switch model.inspectorPage {
            case .setup: setupInspector
            case .diagnostics: diagnosticsInspector
            case .particle: particleInspector
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var setupInspector: some View {
        Form {
            Section("Initial Conditions") {
                Picker("Encounter", selection: Binding(get: { model.encounter }, set: model.stage)) {
                    ForEach(Encounter.allCases) { encounter in Text(encounter.title).tag(encounter) }
                }
                Text(model.encounter.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if model.encounter != .orbit {
                    TextField("Target particles", value: draftBinding(\.targetParticles), format: .number)
                        .help("Approximate target count. The impactor adds particles.")
                    numberField("Radius ratio", \.radiusRatio)
                    numberField("Impact speed (m/s)", \.impactSpeed)
                    numberField("Impact parameter", \.impactParameter)
                        .help("Initial lateral offset divided by the sum of body radii.")
                    Picker("Material", selection: draftBinding(\.material)) {
                        Text("Tillotson basalt").tag(UInt32(0))
                        Text("Ideal gas").tag(UInt32(1))
                    }
                }
                numberField("Target radius (m)", \.targetRadius)
                numberField("Density (kg/m³)", \.density)
            }

            Section("Solver") {
                Picker("Gravity", selection: draftBinding(\.gravity)) {
                    Text("Barnes–Hut tree").tag(UInt32(0))
                    Text("Direct summation").tag(UInt32(1))
                    if model.encounter != .orbit { Text("Off").tag(UInt32(2)) }
                }
                if model.encounter != .orbit {
                    Toggle("Hydrodynamics", isOn: draftBinding(\.hydrodynamics))
                }
                numberField("Maximum step (s)", \.maxTimeStep)
                numberField("CFL factor", \.cfl)
                DisclosureGroup("Advanced Settings") {
                    numberField("Separation ratio", \.separation)
                    if model.encounter != .orbit { numberField("Initial energy (J/kg)", \.internalEnergy) }
                    numberField("Gravity constant", \.gravitationalConstant)
                    numberField("Smoothing length (m)", \.smoothingLength)
                    numberField("Softening (m)", \.softening)
                    numberField("Tree opening angle", \.openingAngle)
                    numberField("Adiabatic index", \.gamma)
                    numberField("Viscosity α", \.viscosityAlpha)
                    numberField("Viscosity β", \.viscosityBeta)
                    numberField("Acceleration factor", \.accelerationFactor)
                    numberField("Minimum step (s)", \.minTimeStep)
                    if model.encounter != .orbit {
                        Button("Match Lengths to Lattice", action: model.matchLatticeResolution)
                            .help("Set the smoothing length and softening from the current target count and radius.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.frame == nil || model.operation != nil)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.hasDraftEdits ? "You have unapplied changes." : "Building starts a new run with these settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    if model.hasDraftEdits {
                        Button("Revert", action: model.revertDraft)
                    }
                    Spacer()
                    Button("Build Initial Conditions", action: model.build)
                        .buttonStyle(.glassProminent)
                }
                .disabled(model.frame == nil || !model.canUseFiles)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
        }
    }

    private var diagnosticsInspector: some View {
        Form {
            if let info = model.frame?.info {
                Section("Current Frame") {
                    metric("Particles", info.particleCount.formatted())
                    metric("Time step", quantity(info.dt, "s"))
                    if info.hydrodynamics { metric("Peak pressure", quantity(info.maxPressure, "Pa")) }
                    metric("Maximum speed", quantity(info.maxSpeed, "m/s"))
                    metric("Neighbor pairs", info.neighborPairs.formatted())
                    metric("Rejected steps", info.rejectedSteps.formatted())
                }

                Section("Energy Change") {
                    metric("Normalized ΔE", scientific(info.energyChange))
                    Chart {
                        RuleMark(y: .value("Baseline", 0))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(dash: [3, 4]))
                        ForEach(model.samples) { point in
                            LineMark(x: .value("Seconds", point.time), y: .value("Normalized energy change", point.change))
                            if model.samples.count == 1 {
                                PointMark(x: .value("Seconds", point.time), y: .value("Normalized energy change", point.change))
                            }
                        }
                    }
                    .chartYScale(domain: energyRange)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let change = value.as(Double.self) { Text(scientific(change)) }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 3))
                    }
                    .chartXAxisLabel("Time (s)")
                    .frame(height: 112)
                    .accessibilityLabel("Normalized energy change over simulation time")
                    Text("ΔE / (K₀ + U₀ + |W₀|), measured from the starting frame.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Active Solver") {
                    metric("Hydrodynamics", info.hydrodynamics ? "On" : "Off")
                    metric("Gravity", ["Barnes–Hut", "Direct", "Off"][Int(min(info.gravity, 2))])
                    metric("Smoothing length", quantity(info.smoothingLength, "m"))
                    metric("Softening", quantity(info.softening, "m"))
                }
            } else {
                Text("Diagnostics appear after the encounter loads.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var particleInspector: some View {
        Form {
            Section("Find Particle") {
                HStack {
                    TextField("Particle ID", text: $model.lookupID, prompt: Text("Particle ID"))
                        .labelsHidden()
                        .accessibilityLabel("Particle ID")
                        .onSubmit(model.findParticle)
                    Button("Find", action: model.findParticle)
                }
                if let feedback = model.lookupFeedback {
                    Text(feedback).foregroundStyle(.secondary)
                } else {
                    Text("Click a particle in the viewport or enter its ID.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let particle = model.selectedParticle {
                Section("Particle \(particle.id)") {
                    metric("Body", particle.body.formatted())
                    metric("Mass", quantity(particle.mass, "kg"))
                    if model.frame?.info.hydrodynamics == true {
                        metric("Density", quantity(particle.density, "kg/m³"))
                        metric("Pressure", quantity(particle.pressure, "Pa"))
                    }
                    metric("Speed", quantity(particle.speed, "m/s"))
                    metric("Internal energy", quantity(particle.internalEnergy, "J/kg"))
                }
                Section("Position") {
                    metric("X", quantity(particle.x, "m"))
                    metric("Y", quantity(particle.y, "m"))
                    metric("Z", quantity(particle.z, "m"))
                    Button("Clear Selection") { model.select(nil) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var energyRange: ClosedRange<Double> {
        let extent = model.samples.reduce(1e-9) { max($0, abs($1.change) * 1.1) }
        return -extent...extent
    }

    private func showInspector(_ page: InspectorPage) {
        model.inspectorPage = page
        model.inspectorVisible = true
    }

    private func draftBinding<Value>(_ field: WritableKeyPath<ImpactExperimentSettings, Value>) -> Binding<Value> {
        Binding(get: { model.draft[keyPath: field] }, set: { model.updateDraft(field, $0) })
    }

    private func numberField(_ title: String, _ field: WritableKeyPath<ImpactExperimentSettings, Double>) -> some View {
        TextField(title, value: draftBinding(field), format: .number.precision(.significantDigits(1...17)).grouping(.never))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value))
    }

    private func quantity(_ value: Double, _ unit: String) -> String {
        "\(scientific(value)) \(unit)"
    }

    private func scientific(_ value: Double) -> String {
        value.formatted(.number.notation(.scientific).precision(.significantDigits(1...4)))
    }

    @ViewBuilder
    private func scalarLegend(_ scale: ParticleColorScale, unit: String) -> some View {
        if scale.hasValues {
            Text(scale.logarithmic ? "Logarithmic · Auto range" : "Linear · Auto range")
                .foregroundStyle(.secondary)
            LinearGradient(colors: ParticleColorScale.gradientColors, startPoint: .leading, endPoint: .trailing)
                .clipShape(.capsule)
                .frame(height: 5)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Text(scientific(scale.minimum))
                Spacer(minLength: 0)
                Text(quantity(scale.maximum, unit))
            }
            .monospacedDigit()
        }
        if scale.includesExcludedValues {
            Label(scale.logarithmic ? "Zero, negative, or unavailable" : "Unavailable values", systemImage: "circle.fill")
                .foregroundStyle(ParticleColorScale.excludedColor)
        }
        if !scale.hasValues && !scale.includesExcludedValues {
            Text("No values in this frame")
        }
    }
}
