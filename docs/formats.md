# Configuration and data formats

## Experiment files

`.ini` files contain one `key=value` per line. `#` begins a comment. Duplicate keys, unknown keys, trailing junk in numbers, and invalid physical ranges fail explicitly. Settings omitted from a file come from its `scenario` preset. The reader derives defaults for `h` and impact `softening` from body size and particle count. Explicit values override those defaults. Files and the native macOS setup form use SI units. The legacy Qt viewer displays radius in km and encounter speed in km/s.

| Key | Meaning / default for impact |
| --- | --- |
| `scenario` | `impact`, `grazing`, `orbit`, or `accretion` |
| `target_particles` | Approximate target lattice count, 2000; allowed 32–2,000,000 |
| `target_radius` | Target radius, 100000 m |
| `radius_ratio` | Impactor radius / target radius, 0.5; greater than 0, at most 1 |
| `density` | Lattice mass density, 2700 kg/m³ |
| `impact_speed` | Initial relative speed, 3000 m/s |
| `impact_parameter` | Transverse offset / sum of radii, 0.25; range 0–1 |
| `separation` | Center separation / sum of radii, 2.2; greater than 1 |
| `internal_energy` | Uniform initial specific internal energy, 10000 J/kg |
| `material` | `basalt` or `gas` |
| `hydrodynamics` | `true` or `false` |
| `solid_strength` | Enable elastic shear and yielding for basalt. Defaults to `false` when omitted from older files. |
| `gravity` | `tree`, `direct`, or `none` |
| `G` | 6.67430e-11 m³/(kg s²) |
| `h` | Fixed smoothing length, derived as 1.2 lattice spacings |
| `softening` | Plummer length, default h/2 for impacts |
| `theta` | Barnes–Hut opening angle, 0.5; range 0–1 |
| `gamma` | Ideal-gas adiabatic index, 5/3; greater than 1 |
| `alpha`, `beta` | Artificial-viscosity coefficients, 1 and 2 |
| `cfl` | Courant factor, 0.25; greater than 0, at most 1 |
| `acceleration_factor` | Acceleration timestep factor, 0.2 |
| `max_dt`, `min_dt` | Maximum 0.5 s; minimum 1e-12 s |

The grazing preset changes the initial impact parameter to 0.75. Orbit disables hydrodynamics, uses direct gravity, ε=1000 m, and max_dt=5 s. Orbit requires nonzero gravity. Very small impactors are rejected if the lattice cannot resolve their radius.

Custom scenes store one `body.<id>` line per object. The value is eight space separated fields: radius, X/Y/Z position, X/Y/Z velocity, and a `true` or `false` point mass flag. These lines replace the preset geometry. Positions and velocities use the supplied reference frame. For spheres, `target_particles` is the approximate lattice count for the largest sphere. All spheres share the configured material, density, and initial specific energy. Point masses require hydrodynamics to be off, and their radius and scene density determine mass.

## Run directories

| File | Contents |
| --- | --- |
| `resolved.ini` | All resolved experiment settings; omitted when resuming arbitrary checkpoint state |
| `initial.impact` | Exact initial state for a batch run or GUI recording |
| `latest.impact` | Most recently exported restart state |
| `diagnostics.csv` | One row per accepted step, plus the initial row |
| `frame_000000.csv` | Particle table; frame number counts exports, not integration steps |
| `frame_000000.vtk` | Legacy ASCII VTK POLYDATA point set, with vertex cells and particle fields |
| `frames.vtk.series` | ParaView JSON time-series index using actual simulation timestamps |
| `run.txt` | CLI options, application/compiler version, initial count/step (batch runs) |
| `status.txt` | `completed`, `interrupted`, or `failed` (batch runs) |

The native macOS app exports one selected format at a time as a checkpoint, CSV, or VTK file. The legacy Qt viewer writes a snapshot directory with a checkpoint, CSV and VTK, one diagnostics row, and experiment settings when available. Experiment settings describe the originating initial conditions. Use the checkpoint to restore the exported time.

All floating-point files use 17 significant digits. CSV headers name units explicitly. Material IDs are `0=ideal gas`, `1=basalt`. Body IDs identify origin and remain unchanged through the encounter; they are not bound-remnant labels. Arrays include position, velocity, acceleration, mass, density, pressure, specific internal energy, smoothing length, specific gravitational potential, and sound speed.

VTK uses numeric scalar arrays for identifiers; the generated IDs are well within double-precision exact integer range. For library-supplied IDs above 2^53, use CSV/checkpoint IDs to preserve integer identity in downstream analysis. The VTK `TIME` field and `.series` file carry physical time. Point size and camera state are not physical data and are not exported.

## Checkpoints

Version 2 is a text format:

```text
IMPACT_CHECKPOINT 2
<14 solver key=value settings>
STATE
<time> <accepted step count> <particle count>
<id> <body> <material> <mass> <u> <x> <y> <z> <vx> <vy> <vz> <Sxx> <Syy> <Szz> <Sxy> <Sxz> <Syz>
...
```

It stores the evolving particle state and solver settings. Version 1 checkpoints load with solid strength off and zero shear stress. Derived density, force, pressure, and sound speed are deterministically recomputed on load. Initial-condition generator parameters are separate, because arbitrary library-created particles may not come from a sphere preset. Last-step `dt`, cumulative rejected-trial count, camera state, plotted history, and energy-reference baseline are diagnostic/UI values and restart from zero/new reference.

Checkpoint writes first complete a sibling `.tmp` file, then rename it into place. Replacement is atomic on POSIX filesystems with normal same-filesystem rename semantics; the Windows implementation removes the previous checkpoint before rename and does not provide that guarantee. I/O failures propagate as errors. Nonempty output directories are rejected; there is no multi-process locking, so multiple writers must not share a run directory.

Reproducibility means identical continuation with the same binary, state, settings, and particle ordering. Bitwise results across different compilers, architectures, or floating-point optimization modes are not promised. Compile without fast-math for validation.
