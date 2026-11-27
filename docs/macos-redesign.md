# Impact Lab macOS redesign

The center of the window is the encounter. Presets and display settings live in the sidebar. Setup, diagnostics, and particle details live in the inspector. Simulation and file actions are available in the toolbar and app menus.

## Plan and implementation

| Stage | Design decision | Implemented |
| --- | --- | --- |
| 1. Use the Mac window conventions | Adopt the system title bar, floating sidebar, inspector, and grouped toolbar. Keep navigation and commands discoverable through macOS menus and keyboard shortcuts. | SwiftUI `Window`, `NavigationSplitView`, and native inspector and toolbar. Separate transport, recording and file, and inspector controls. |
| 2. Put the encounter first | Keep scientific pixels and measurements readable. Apply Liquid Glass to navigation and nearby controls. | MetalKit renders the actual particles. SwiftUI's glass styles provide the floating camera controls and the build action. The viewport, legends, charts, and forms use content surfaces and semantic colors. |
| 3. Make editing predictable | A preset or parameter change stages a draft. Change the live experiment only on Build. Keep saved state and the starting frame distinct. | Draft indicator, Revert, and an explicit Build action. Preserve file-provided solver parameters. Computing (h) and softening from lattice spacing is an explicit editing command. Reset restores the loaded checkpoint from memory. |
| 4. Keep the window responsive | Give the solver and file operations one owner off the main thread. Pause finishes the current in-flight batch. Keep the last accepted state visible on a failure. | A Swift actor serializes Objective-C++ calls. The solver keeps its adaptive physical time step. Recording and exports report errors, and single-file exports stage the output before replacement. |
| 5. Expose the science and controls | Put units and scale boundaries alongside the data. Provide keyboard and assistive-technology access to the scene and inspection. | Swift Charts for energy change, text values for diagnostics, a scalar legend with excluded values identified, particle lookup by ID, and keyboard orbit, pan, zoom, fit, and selection. |

Apple recommends system components for adaptive rendering and reserves Liquid Glass for controls and navigation. The dark viewport is a deliberate display background for particles and grid lines. The surrounding interface follows the system appearance. [Designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos), [Materials](https://developer.apple.com/design/human-interface-guidelines/materials), [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass), [Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)

## Acceptance checks

| Workflow | Pass condition |
| --- | --- |
| Launch and resize | The actual encounter appears with readable controls. Sidebar and inspector can be hidden in a narrow window. |
| Edit and build | Staging a preset leaves the active run untouched. Build updates the active title and resets its time and chart baseline. Rejected settings retain the previous run. |
| Integrate | Step advances once, Run continues, Pause finishes the in-flight batch, and Reset restores the current starting state. |
| Inspect | Color scales report units and range. Orbit, pan, fit, and particle selection work with a pointer and keyboard. An explicit particle ID brings up the same inspector as a click. |
| Work with files | A saved experiment round-trips its settings. The checkpoint, CSV, and VTK exports open as expected. Recording produces initial, periodic, and final outputs. |
| Test accessibility | Review light and dark appearances and Reduce Transparency, Increase Contrast, and Reduce Motion. Check focus order, VoiceOver, narrow layouts, and long localized labels. |

The native target requires macOS 26 or later and Xcode with the macOS 26 SDK or later. The shared Xcode scheme builds and runs the Mac bundle without Qt. The CMake target still covers the CLI, installable C++ library, and the legacy Qt application.

The Release bundle launched on Apple Silicon with the macOS 27.2 SDK and macOS 27.3. Live checks covered single-step, run and pause, staged preset changes, applying an edited radius, opening the bundled orbit experiment, and keyboard particle lookup. Metal rendering and depth-aware picking were checked separately. The Swift–C++ smoke test exercised checkpoint recovery, configuration round-trip, snapshot export, and recording failure. The three headless CTest targets also passed in Release and in a sanitizer build.

## Design and implementation limits

- Particle colors use the range of the rendered frame. A fixed range for comparing two runs is open work. Center-of-mass trails cover body IDs 0 and 1. Other checkpoint body IDs are inspectable and may share colors once the six-color palette repeats.
- The worker samples the conservation chart and trails at display cadence. A recording writes diagnostics for every accepted integration step.
- Full VoiceOver navigation, appearance and accessibility setting sweeps, Intel hardware, and macOS 26 hardware were outside this validation run. The local bundle uses ad hoc signing. A public release needs its own distribution and accessibility checks.
- The new interface uses the existing physical models and accepts their valid settings. The accompanying [code audit](code-audit.md) lists the scientific and engineering work still required.
