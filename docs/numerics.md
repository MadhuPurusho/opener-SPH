# Numerical model

This document describes the implemented model, including approximations. Every solver quantity is SI: position in m, time in s, mass in kg, pressure in Pa, and specific internal energy in J/kg. State and reductions use C++ `double`. Rendering converts positions to scaled `float` values without changing simulation state.

## Fixed-h SPH

All particles share a constant smoothing length `h`. Define `q = |r|/h` and

```text
W(r,h) = (1 / (π h³)) ×
    1 − 3q²/2 + 3q³/4       for 0 ≤ q < 1
    (2 − q)³/4               for 1 ≤ q < 2
    0                        otherwise.
```

Density includes the self term: `ρᵢ = Σⱼ mⱼ W(rᵢ − rⱼ,h)`. The gradient at coincident positions is zero. A spatial hash uses cells of width `2h`, examines the 27 neighboring cells, and evaluates each unordered pair once. Iteration order is deterministic for an unchanged particle ordering.

With `Aᵢ = Pᵢ / ρᵢ²`, the pair contributions are

```text
dvᵢ/dt += −mⱼ (Aᵢ + Aⱼ + Πᵢⱼ) ∇ᵢWᵢⱼ
dvⱼ/dt += +mᵢ (Aᵢ + Aⱼ + Πᵢⱼ) ∇ᵢWᵢⱼ
duᵢ/dt +=  mⱼ (Aᵢ + Πᵢⱼ/2) (vᵢ − vⱼ) · ∇ᵢWᵢⱼ
duⱼ/dt +=  mᵢ (Aⱼ + Πᵢⱼ/2) (vᵢ − vⱼ) · ∇ᵢWᵢⱼ.
```

Central antisymmetric pressure and viscosity forces conserve linear and angular momentum at the semidiscrete level. The compatible pressure work and viscous heating balance kinetic/internal energy transfer at that level. Time integration still introduces error. No `grad-h` corrections are necessary because `h` is fixed. Variable-h SPH is not implemented.

This density–energy formulation and cubic-spline kernel follow standard SPH treatments; [Price's review](https://arxiv.org/abs/1012.1885) discusses their derivation and numerical behavior.

## Shock viscosity

For approaching particles, `(vᵢ − vⱼ) · (rᵢ − rⱼ) < 0`, use

```text
μᵢⱼ = h (vᵢ − vⱼ) · (rᵢ − rⱼ) / (|rᵢ − rⱼ|² + 0.01h²)
Πᵢⱼ = (−α c̄ᵢⱼ μᵢⱼ + β μᵢⱼ²) / ρ̄ᵢⱼ.
```

Bars denote arithmetic averages. Otherwise `Πᵢⱼ = 0`. Defaults are `α=1`, `β=2`. There is no Balsara switch, conductivity, or physical viscosity. Artificial viscosity can therefore dissipate shear motion. The formulation and this behavior are discussed in [Price, section 6.3](https://users.monash.edu.au/~dprice/pubs/spmhd/price-spmhd-jcp.pdf).

## Equations of state

The ideal gas uses `P = (γ−1)ρu`, `c² = γ(γ−1)u`, with default `γ=5/3`.

For basalt, define `η=ρ/ρ₀`, `μ=η−1`, `z=1/η−1`, and `q=u/(u₀η²)`. Tillotson's condensed and expanded branches are

```text
Pcondensed = [a + b/(1+q)]ρu + Aμ + Bμ²
Pexpanded  = aρu + [bρu/(1+q) + Aμ exp(−βT z)] exp(−αT z²).
```

Use the condensed branch for `η≥1` or `u≤uiv`. For `η<1` and `u≥ucv`, use the expanded branch. Between the two energies, linearly interpolate in `u`. The pressure law clips negative pressures. Here `αT, βT` are EOS constants, distinct from artificial-viscosity coefficients.

| Basalt parameter | Value in SI |
| --- | ---: |
| ρ₀ | 2700 kg/m³ |
| A, B | 26.7 × 10⁹ Pa |
| u₀ | 487 × 10⁶ J/kg |
| uiv | 4.72 × 10⁶ J/kg |
| ucv | 18.2 × 10⁶ J/kg |
| a, b | 0.5, 1.5 |
| αT, βT | 5, 5 |

These values and the branch equations are documented by [Schäfer et al. (2016), A&A 590 A19](https://www.aanda.org/articles/aa/pdf/2016/06/aa28060-15.pdf).

The sound-speed estimate uses the thermodynamic identity `c²=(∂P/∂ρ)u + P/ρ² (∂P/∂u)ρ`, also discussed in [SWIFT's EOS documentation](https://astro.dur.ac.uk/ICC/swift/docs/EquationOfState/index.html). Here its derivatives are numerical finite differences of the unclipped pressure branches (relative density increment `1e-5`, energy increment `max(1 J/kg, |u|×1e-5)`). A conservative floor `c² ≥ A/ρ₀` controls timesteps near cold free surfaces. This is an approximation, particularly around branch boundaries and in dilute ejecta. No temperature or entropy inversion is supplied.

Below 1 kJ/kg, the solver tapers basalt pressure and shear contributions that would extract energy by the ratio of available energy to that cutoff. Matching work and force terms are scaled together. This prevents the remaining energy from reaching zero at a finite rate and collapsing the adaptive timestep. Compression and viscous heating still act. The cutoff is a numerical treatment of the cold end of the model, not a temperature threshold.

## Basalt shear strength

With `solid_strength` enabled, basalt particles integrate a deviatoric stress tensor from the local SPH velocity gradient. The rate uses Hookean shear and a Jaumann rotation term. A von Mises limiter caps stress at a nominal yield of 100 MPa. Shear modulus (22.7 GPa before softening) and yield decrease linearly with internal energy to zero at 4.72 MJ/kg. The symmetric stress force adds a matching term to the work calculation. Shear forces are not generally central. This is a simplified solid model without a separately evolved plastic strain, fracture, or damage field.

## Gravity

Both methods use Plummer softening:

```text
aᵢ = G Σⱼ≠ᵢ mⱼ (rⱼ−rᵢ) / (|rⱼ−rᵢ|²+ε²)^(3/2)
φᵢ = −G Σⱼ≠ᵢ mⱼ / sqrt(|rⱼ−rᵢ|²+ε²).
```

Direct summation evaluates the forces and potential for each target independently. The octree aggregates monopole mass and center of mass; a node is accepted if `node width / distance to node COM < θ` and its spatial box does not contain the target particle. Groups with the same geometry exert more gravity when they contain more mass. Leaf buckets hold up to eight particles, with a depth/size limit to handle coincident positions. Self-force is excluded. `θ=0` opens every internal node.

Tree forces are approximate and not pairwise antisymmetric. Tree potential energy is also approximate; node-opening changes can produce small diagnostic jumps. Use direct gravity as a reference and decrease `θ` when assessing tree error. No force correction that artificially removes net acceleration is applied. The same fixed softening is used for force and potential. No periodic boundaries, external potentials, adaptive softening, cosmological expansion, or collisions between N-body point masses are imposed.

## Integration and timestep

Each step predicts

```text
r* = rⁿ + vⁿΔt + ½aⁿΔt²
v* = vⁿ + aⁿΔt
u* = uⁿ + (du/dt)ⁿΔt.
```

Forces and energy rates are evaluated at that prediction, then velocity and internal energy receive trapezoidal corrections. Forces are recomputed at the corrected state for the next step and for diagnostics. For purely position-dependent acceleration this reduces to velocity Verlet. In SPH it is a second-order predictor/evaluate/correct method, not an exactly symplectic or exactly energy-conserving scheme.

The global step is the minimum of:

- `max_dt`;
- `cfl × h / max(pair signal speed, cᵢ + |vᵢ−vCOM|)` when hydrodynamics is active;
- `acceleration_factor × sqrt(l / |aᵢ|)`, with `l=min(h,ε)` for SPH and `l=ε` for N-body;
- `0.2uᵢ / |duᵢ/dt|` for particles losing internal energy.

Pair signal speed is `cᵢ+cⱼ + 3 max(0, −vᵢⱼ·rᵢⱼ / sqrt(rᵢⱼ²+0.01h²))`. A caller-supplied remaining interval clips the step to the requested final time. A stability limit below `min_dt` causes an explicit error. Negative-energy/nonfinite predicted or corrected states cause timestep halving, up to 24 attempts. Force-evaluation exceptions are fatal for that step. Any failed step restores the last accepted particle state. Internal energy is not silently clamped. Adaptive stepping does not estimate local truncation error.

## Initial conditions and diagnostics

Impact presets use a deterministic simple-cubic lattice clipped to spherical radii, with spacing `dx = (4πR³/(3 Ntarget))^(1/3)` and equal masses `ρinitial dx³`. Both bodies use the same spacing. Default `h=1.2dx` and `ε=h/2`. Body mass is the sum of retained particle masses, not analytically forced to `4πρR³/3`. Finite resolution and free surfaces affect the initial SPH density.

Initial center separation is `separation × (Rtarget+Rimpactor)`. The transverse displacement is `impact_parameter × (Rtarget+Rimpactor)`; relative velocity points along the separation's x component. This parameter describes the initial geometry, not the contact angle after gravitational focusing. The exact sampled center of mass and bulk momentum are removed. Spheres are **not hydrostatically relaxed**. Free-surface density deficits, early transients, and material expansion are expected.

The orbit preset initializes two equal point masses on a circular orbit of the softened force law. Its sphere radius/density settings set mass only. No hydrodynamics is evaluated, so density, pressure, and sound-speed export fields are zero.

Diagnostics contain mass, kinetic energy `K`, thermal energy `U=Σmᵢuᵢ`, gravitational energy `W=½Σmᵢφᵢ`, total energy, momentum, angular momentum about the origin, center of mass, density extrema, speeds, neighbor pairs, and rejected trials. The displayed energy change is `(E−Einitial)/(Kinitial+Uinitial+|Winitial|)`, avoiding a singular normalization when total energy is near zero. On checkpoint loading the GUI chooses that checkpoint as its new reference.

## Scientific limits

Fixed `h` undersamples dense compressed regions and loses neighbors in expanding ejecta. A cubic-spline kernel can pair at unsuitable neighbor counts. Multi-material contact discontinuities have no specialized treatment. Clipped tensile pressure and the shear limiter do not model fracture. Tillotson transition energies are not a calibrated fragment/vapor classification. Self-gravity can gather debris, while object IDs continue to identify its origin. There is no remnant finder, thermodynamic phase table, cooling, or damage evolution. Relaxed-body stability, spatial convergence, and cross-code validation remain necessary before quantitative use.
