# Impact Lab

Impact Lab is a research prototype for exploring three-dimensional smoothed particle hydrodynamics (SPH) and gravitational N-body encounters. You can set up an encounter, inspect particles as it evolves, and export the state for analysis. The native Mac app, batch CLI, and C++ library use the same double-precision solver.

**Scientific scope.** The impact presets start from unrelaxed spheres on a fixed-resolution lattice. Basalt presets add elastic shear and plastic yielding to the Tillotson equation of state. Fracture, damage, and porosity are outside the model’s scope. Quantitative predictions of craters, fragments, ejecta, remnant masses, or vapor fractions still require validation. [Numerical model](docs/numerics.md) · [Validation record](docs/validation.md)

## macOS app

The SwiftUI workspace uses native Liquid Glass controls with a Metal viewport. The sidebar holds encounter presets and display controls. The inspector holds initial conditions, conservation diagnostics, and particle details.

![Impact Lab’s macOS workspace with the encounter viewport, preset sidebar, toolbar, and diagnostics inspector](docs/screenshots/macos-workspace.png)

![A density-colored basalt collision with particle 479 highlighted and its measurements in the inspector](docs/screenshots/macos-inspector.png)

### Build and run

Requirements are **macOS 26 or later**, Xcode with the macOS 26 SDK or later, and a session with Metal support. Build from source to produce a locally signed `.app`. Distribution through a notarized installer remains open.

Open [ImpactLab.xcodeproj](ImpactLab.xcodeproj) in Xcode and run the shared **Impact Lab** scheme, or run these commands from the repository root.

```sh
xcodebuild -project ImpactLab.xcodeproj -scheme 'Impact Lab' \
  -configuration Release -derivedDataPath build-native build
open 'build-native/Build/Products/Release/Impact Lab.app'
```

### Work with an encounter

1. Choose **Basalt Impact**, **Grazing Encounter**, or **Binary Orbit**. Changes in **Setup** stay in a draft until you select **Build Initial Conditions**. For impact presets, **Match Lengths to Lattice** explicitly recomputes smoothing length and softening.
2. Use **Run**, **Pause**, or **Step**. The solver uses an adaptive physical timestep on a background worker. **Reset Simulation** restores the built initial state or the loaded checkpoint.
3. Select an object in the viewport or sidebar to edit its radius, initial position, and velocity. Use **Add Object** in the sidebar or **Remove Object** in the inspector, then **Build Initial Conditions** to apply the draft. Click empty space or press Escape in the viewport to return to scene settings, including the target particle count.
4. Drag to orbit, Shift-drag to pan, and scroll or pinch to zoom. The corner XYZ axes rotate with the camera. Toggle the XZ reference grid under **Display**. Choose **Surface**, **Particles**, or **Liquid Raymarch** under **Rendering**. Select an object and pick a **Planet texture** to wrap a map around it for the current scene. Option-click a particle or enter its exact ID in **Particle** to inspect it. [Planet map credits](app/macos/PlanetTextures/CREDITS.md)
5. **Impact heat** colors visible shock heated material from red to white using the rise in specific internal energy as a proxy. The liquid surface stays opaque. Liquid Raymarch keeps the smoothing radius fixed and renders dispersed ejecta as points outside the dense surface. Object edits preview the predicted motion under softened gravity up to first contact.
6. Use **Record MP4** to save the viewport with a deep-space backdrop. It follows the object selected when recording begins, or uses the current camera when there is no selection. **Simulation → Record Run Data** writes diagnostics for every accepted step and exports snapshots every 20 steps plus the final frame on stop.
7. Open an experiment `.ini` or checkpoint `.impact` from **File**. **Save Active Experiment** writes the built settings and custom objects. **Export Snapshot** writes a checkpoint, CSV, or VTK file.

| Action | Shortcut |
| --- | --- |
| Run or pause | ⌘↩ |
| Single step | ⇧⌘↩ |
| Reset simulation | ⇧⌘R |
| Fit camera | ⌘0 |
| Show or hide inspector | ⌥⌘I |
| Orbit, pan, or zoom with the viewport focused | Arrow keys, Shift-arrow keys, or +/− |
| Cycle visible particles with the viewport focused | [ and ] |

The scalar legend uses the displayed frame’s range. The same color can therefore represent different values over time or across runs. **Display → Render updates** offers automatic batching or one viewport update every one, two, three, or four simulation steps. This can reduce rendering work during **Run**, while **Step** still advances once. The chart, trails, and video follow the display cadence. A recorded diagnostics file contains every accepted step. [Mac redesign and acceptance checks](docs/macos-redesign.md)

## Batch CLI

The CLI and library require CMake 3.21 or later and a C++20 compiler. The headless build depends on the C++ standard library. CTest adds the export consistency test when it finds Python 3.

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DIMPACT_BUILD_GUI=OFF
cmake --build build --parallel
ctest --test-dir build --output-on-failure
```

Run the bundled basalt encounter to 120 seconds, then continue from its checkpoint in a separate directory.

```sh
./build/impact-cli --config examples/basalt-impact.ini \
  --until 120 --snapshot-every 20 --out runs/basalt-001

./build/impact-cli --resume runs/basalt-001/latest.impact \
  --until 180 --out runs/basalt-001-continuation
```

- Use a new or empty output directory. `--until` is absolute simulation time in seconds and `--steps` counts additional steps. When both are given, the first limit reached stops the run. With neither, the default is 200 steps.
- The run directory contains diagnostics, checkpoints, and particle snapshots. Open `frames.vtk.series` in ParaView after a run that exports VTK. Measurements are in SI units.
- Each checkpoint preserves the evolving particle state and solver settings. Plot history, camera state, and diagnostic baselines restart on load. Exact continuation has been tested with the same binary and particle ordering. Results can vary across toolchains or architectures.

Other starting points include the [grazing encounter](examples/grazing-impact.ini), [ideal-gas collision](examples/gas-collision.ini), and [binary orbit](examples/binary-orbit.ini). Run `./build/impact-cli --help` for options. [Configuration and output formats](docs/formats.md)

### Legacy Qt viewer

The repository also contains the Qt/OpenGL viewer. Build it with `-DIMPACT_BUILD_GUI=ON` in a separate CMake build directory. It requires Qt 5.15 or Qt 6 with Widgets and OpenGL support. If needed, point `CMAKE_PREFIX_PATH` to the Qt installation. The legacy Mac bundle depends on installed Qt frameworks. The current verification run focused on the native Mac app and headless builds.

## C++ library

Link the `Impact::impact` CMake target. The solver supports fixed-smoothing-length density–energy SPH, ideal-gas and Tillotson-basalt equations of state, and Plummer-softened direct or Barnes–Hut gravity. Callers can supply custom particle sets, enable collisionless dynamics, and use the same checkpoint and export functions as the CLI.

```cpp
#include <impact/io.hpp>

int main() {
    const auto experiment = impact::preset("impact");
    impact::Simulation simulation(
        experiment.solver,
        impact::makeScenario(experiment.scenario, experiment.solver));

    while (simulation.time() < 120.0)
        simulation.step(120.0 - simulation.time());

    impact::writeCheckpoint(simulation, "final.impact");
}
```

Use `add_subdirectory` or install the package and call `find_package(Impact CONFIG REQUIRED)`. See the [standalone consumer](examples/consumer) for a complete example.

## Validation and limits

| Area | What was verified |
| --- | --- |
| Native app | A Release build was exercised on Apple Silicon with macOS 27.3 and the macOS 27.2 SDK. Live checks covered run, pause, single-step, preset drafts and builds, experiment import, and particle lookup. Metal rendering and depth-aware picking were checked separately. |
| Native bridge | `tests/macos/bridge-smoke.sh` exercised experiment round-trip, checkpoint reset after deletion of the source file, snapshot exports, and recording failure recovery. |
| Core and CLI | All three CTest targets passed on Apple Silicon in Release and with AddressSanitizer and UndefinedBehaviorSanitizer. The default basalt run reached 120 seconds in 310 accepted steps with 2,258 particles and a normalized energy change of about `1.49e-5`. |

- **Resolution can change the experiment.** The lowest allowed target setting produces a one-particle impactor with 75% less mass than the intended continuous sphere. Even the default spheres have free-surface density deficits. Spatial convergence and comparisons with measured impacts remain open.
- **Metal renders the viewport**, including the density field and raymarch in Liquid mode. The double precision solver runs on the CPU and parallelizes gravity and SPH work across particles. Direct gravity is quadratic, and dense SPH neighborhoods can also take quadratic time and memory. The liquid view uses a bounded voxel grid, so fine detail may soften when debris spreads across the scene.
- **Recording writes several related files.** Native single-file exports are staged before replacement. A recording interrupted by a write failure can still leave its files at different frames.
- **Try Slow Accretion** for a bound encounter at 45 m/s. Self-gravity acts on the mass of every particle and can gather debris. A fast collision can instead eject material above escape speed.
- **Platform and release coverage is limited.** The native target has a macOS 26 deployment minimum. Runtime checks on macOS 26 and Intel hardware, full VoiceOver testing, and a sweep of system appearance and accessibility settings remain open.

[Full code and implementation audit](docs/code-audit.md) · [Numerical assumptions](docs/numerics.md) · [Test results](docs/validation.md)
