# Impact Lab

A C++20 library and native Qt/OpenGL application for three-dimensional SPH hydrodynamics and gravitational N-body encounters. The project emphasizes reproducible experiments, inspectable numerical methods, and open data export.

The first release is a **research prototype**. It models strengthless bodies with fixed spatial resolution. It does not yet model rock strength, damage, fracture, porosity, or realistic planetary equilibrium. Conservation tests do not establish predictive accuracy for a particular collision. Read [the numerical model](docs/numerics.md) before interpreting an impact result.

## Included

- A dependency-free, double-precision C++ simulation library, exported as `Impact::impact`.
- Three-dimensional density–energy SPH with a normalized cubic-spline kernel, hashed neighbor search, symmetric pressure forces, and Monaghan shock viscosity.
- Ideal-gas and Tillotson-basalt equations of state.
- Direct pair gravity and a Barnes–Hut octree, both with fixed Plummer softening.
- A second-order predictor/corrector, adaptive global timestep limits, and rejected-step handling without silently flooring internal energy.
- A batch CLI with strict experiment files, conservation logs, full-precision restart state, CSV particle tables, and VTK time series for ParaView.
- A desktop viewer with orbit/pan/zoom, particle inspection, scalar color maps, run/pause/step/reset, energy monitoring, checkpoint loading, and recording/export.
- Numerical, restart, failure-handling, and CLI workflow tests.

## Build

Requirements: CMake 3.21+, a C++20 compiler, and Qt 5.15 or Qt 6 with Widgets/OpenGLWidgets for the GUI. The library and CLI require only the C++ standard library. Dependencies are never downloaded automatically.

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
ctest --test-dir build --output-on-failure
```

On macOS, open `build/impact-lab.app` in Finder or run:

```sh
open build/impact-lab.app
```

On Linux, run `./build/impact-lab`. With a Visual Studio generator on Windows, executables normally appear under `build/Release/`.

If Qt is installed outside CMake's search path, pass its installation prefix. On this development machine, Qt 5 is available at:

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/qt@5
```

The macOS `.app` currently references the installed Qt frameworks. Use Qt's deployment tooling before distributing a standalone application. The core has been tested on Apple Silicon with AppleClang 21; Linux, Windows, and Qt 6 builds have not been exercised here.

For a server or a machine without Qt:

```sh
cmake -S . -B build-headless -DCMAKE_BUILD_TYPE=Release -DIMPACT_BUILD_GUI=OFF
cmake --build build-headless --parallel
ctest --test-dir build-headless --output-on-failure
```

## Run a reproducible encounter

```sh
./build/impact-cli --config examples/basalt-impact.ini \
  --until 120 --snapshot-every 20 --out runs/basalt-001

./build/impact-cli --resume runs/basalt-001/latest.impact \
  --until 180 --out runs/basalt-001-continuation
```

Output directories must be new or empty. Resuming creates a new run segment and preserves the checkpoint's numerical settings. `--until` is an absolute simulation time in seconds. `--steps` limits additional steps; when both are supplied, the first limit reached stops the run. With neither, the default is 200 steps. Ctrl+C finishes the current step, saves a checkpoint, and exits with code 130.

```sh
./build/impact-cli --scenario grazing --particles 4000 \
  --gravity direct --until 120 --format vtk --out runs/direct-reference

./build/impact-cli --config examples/binary-orbit.ini \
  --until 10000 --snapshot-every 20 --out runs/orbit

./build/impact-cli --help
```

`--particles` changes the approximate target count and rederives `h` and impact softening from the lattice spacing. Use explicit `h`/`softening` in an experiment file to study these independently. The actual target count is determined by the sphere/lattice intersection; the impactor adds particles. The orbit preset always has two point masses.

## Desktop workflow

1. Choose an encounter, edit the initial conditions, and click **Build initial conditions**. Edits do not alter a running experiment.
2. Use **Run**, **Pause**, or **Step**. The solver runs on a background worker; display rate does not determine physical timestep.
3. Drag to orbit, Shift-drag to pan, scroll to zoom, and click a particle to inspect it. Color by body, density, internal energy, speed, or pressure. Scalar maps automatically rescale to the current frame; log maps use a `1e-12` lower display floor.
4. **Record run** creates a new directory under the selected folder, logs every accepted step, and exports snapshots every 20 steps. Stop recording to flush the final state. **Export snapshot** saves the current state separately.
5. Load `.ini` experiments or `.impact` checkpoints from the File menu. **Reset** returns to the active experiment's initial conditions or the loaded checkpoint. **Save config** saves the active experiment, excluding edits that have not been built.

Keyboard: Space = run/pause, S = step, R = reset, F = reset camera. On small displays, scroll the left panel for data controls. Rendering uses sphere-like point sprites; their size is a display choice, not a physical particle boundary.

## Data and library use

Each batch run records settings/provenance, an initial checkpoint, a latest checkpoint, diagnostics, and snapshots. Open `frames.vtk.series` in ParaView, click **Apply**, then use points or a sphere glyph representation and select a physical scalar. All numerical data is in SI units. See [file formats and configuration](docs/formats.md).

```cpp
#include <impact/io.hpp>

int main() {
    auto experiment = impact::preset("impact");
    impact::Simulation simulation(
        experiment.solver,
        impact::makeScenario(experiment.scenario, experiment.solver));

    while (simulation.time() < 120.0)
        simulation.step(120.0 - simulation.time());

    impact::writeVtk(simulation, "final.vtk");
    impact::writeCheckpoint(simulation, "final.impact");
}
```

Pass your own `std::vector<impact::Particle>` to `Simulation` for custom initial conditions, unequal masses, mixed material IDs, or pure N-body experiments. Particle IDs must be unique; masses must be positive; specific internal energies must be nonnegative. Disable `SolverConfig::hydrodynamics` for collisionless dynamics. Each simulation owns its state; callers must synchronize access to a single instance.

Use `add_subdirectory` and link `Impact::impact`, or install the library and consume its CMake package:

```sh
cmake --install build --prefix "$PWD/build/install"
cmake -S examples/consumer -B build/consumer \
  -DCMAKE_PREFIX_PATH="$PWD/build/install"
cmake --build build/consumer
```

```cmake
find_package(Impact CONFIG REQUIRED)
target_link_libraries(your_application PRIVATE Impact::impact)
```

## Validation and development

See [the validation record](docs/validation.md) for tests, measured errors, and unresolved scientific validation. Run the numerical executable directly for measurements:

```sh
./build/impact-tests
cmake -S . -B build-sanitize -DCMAKE_BUILD_TYPE=Debug \
  -DIMPACT_BUILD_GUI=OFF -DIMPACT_SANITIZE=ON
cmake --build build-sanitize --parallel
ctest --test-dir build-sanitize --output-on-failure
```

On a desktop with a working OpenGL session, the GUI can test itself and save screenshots:

```sh
./build/impact-lab.app/Contents/MacOS/impact-lab --smoke-test build/gui-check
```

The solver is single-threaded CPU code. GPU rendering is separate from physics. Direct gravity is O(N²); tree gravity and neighbor search normally scale better, but dense coincident clusters can still approach quadratic work. Start with a few thousand particles. Large production planetary-impact studies will need adaptive resolution, equilibrium preparation, stronger material models, parallelism, and additional benchmarks.

Source layout: `include/impact` is the public API, `src` implements physics and I/O, `app` contains the CLI/GUI, `tests` contains verification, and `examples` contains experiments and a standalone library consumer.
