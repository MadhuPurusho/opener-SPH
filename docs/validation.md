# Validation record

Validated on 27 November 2026 using Apple Silicon, AppleClang 21.0.0, CMake 4.5, Qt 5.15.19, and a Release build without fast-math. These checks establish implementation behavior on this machine. They do not establish model accuracy for real asteroid or planetary impacts.

## Automated numerical checks

Run `./build/impact-tests`. Ten test groups cover:

| Check | Criterion | Observed result |
| --- | --- | --- |
| 3D cubic-spline normalization | Radial quadrature error < 1e-9 | Pass |
| Kernel gradient | Central-difference agreement < 1e-8 | Pass |
| EOS branches | Ideal-gas values, cold basalt pressure, finite sound speed, transition continuity | Pass |
| Tree vs direct gravity | RMS acceleration error < 1% at θ=0.4, 400 fixed-seed particles | 0.0963% |
| Fully opened tree | θ=0 matches direct acceleration within 1e-12 | Pass |
| Coincident positions | Tree terminates; softened acceleration remains finite | Pass |
| Hashed neighbors | Density matches all-pairs summation within 1e-13 | Pass |
| SPH conservation | Pair momentum/torque and semidiscrete energy balance near roundoff | Pass |
| Integrated ideal-gas cloud | 50 steps, relative energy drift < 2e-4 | 8.26e-11 |
| Artificial viscosity | Heating in compression; no heating in pressureless expansion | Pass |
| One full binary orbit | Position return error < 1e-4 in dimensionless test units | 5.82e-6 |
| Binary energy | Relative change < 1e-8 | 3.00e-15 |
| Timestep refinement | Velocity error decreases by >3.5× when Δt is halved | 4.048× |
| Checkpoint continuation | Identical subsequent positions and internal energies in the same binary | Pass |
| Configuration / output handling | Unknown/duplicate keys, truncated checkpoints, nonempty output directories rejected | Pass |
| Coarse basalt impact | 60 s through contact, direct gravity; thermal energy increases; normalized energy drift < 2% | 9.90e-6 |
| Failure rollback | Force-evaluation failure leaves time, position, and energy at last accepted state | Pass |

The CTest `cli-workflow` test additionally runs a fresh experiment, checks expected output files, resumes its checkpoint, rejects overwriting a populated output directory, rejects a negative particle count, and rejects physics overrides on resume.

The `export-consistency` test, enabled when a Python interpreter is present, independently parses legacy VTK with Python's standard library, checks every exported scalar/vector against CSV, validates the time-series index and diagnostics, and checks exact final-time clipping. This is a format/data consistency check, not a test inside ParaView.

All three CTest targets pass in Release and in a Debug build with AddressSanitizer plus UndefinedBehaviorSanitizer. The exported CMake package was installed to a local prefix, found by the independent `examples/consumer` project, linked, and used to integrate a two-particle orbit to 100 s.

## Default-resolution encounter

Command:

```sh
./build/impact-cli --config examples/basalt-impact.ini \
  --until 120 --snapshot-every 40 --format vtk \
  --out build/validation-impact
```

This sampled 2,258 total particles and completed 310 accepted steps to exactly 120 s, including contact and subsequent evolution. The final normalized energy change `(E−E₀)/(K₀+U₀+|W₀|)` was **1.4861e-5**, about **0.00149%**. The measured integration/export loop took approximately 4.45 wall seconds on this machine; this is an observation, not a portable performance guarantee. Tree gravity was used, so its potential-energy and momentum errors are part of the result.

## Legacy Qt desktop verification

The Qt macOS application was launched against a real window server. Its smoke test verified a valid OpenGL context and compiled shaders, recorded a run, started and paused the worker, confirmed accepted steps, switched scalar coloring, exported CSV/VTK/checkpoint state, exercised single-step/reset/checkpoint loading, captured the workspace and framebuffer, and exited successfully. The workspace screenshot was visually inspected for layout, particles, reference grid, scalar legend, units, and conservation plot. An OpenGL-context destruction issue found during this test was fixed and the test rerun.

The desktop requires a graphical OpenGL session. The numerical and CLI tests run without one. GUI smoke tests are opt-in rather than part of default headless CTest.

## Remaining scientific validation

No comparison with measured impact outcomes or a production impact code has been performed. There are no current accuracy claims for fragment distributions, ejecta velocities, crater sizes, remnant masses, or vapor fractions. Formal shock-tube/Sedov benchmarks, spatial-resolution studies, free-surface/multi-material tests, equilibrium relaxation, long-duration stability, and material-model validation remain open work. The timestep convergence test is temporal convergence of a smooth gas cloud; it is not spatial convergence of a shock.
