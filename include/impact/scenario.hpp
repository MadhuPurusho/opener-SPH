#pragma once
#include "impact/simulation.hpp"
#include <string>

namespace impact {
struct BodyConfig {
    std::uint32_t id{};
    double radius{};
    Vec3 position, velocity;
    bool pointMass{};
};
inline constexpr std::size_t maxSceneBodies=64;

struct ScenarioConfig {
    std::string name="impact"; // impact, grazing, orbit, accretion
    std::size_t targetParticles=2000; // approximate lattice count
    double targetRadius=100000, radiusRatio=0.5, density=2700;
    double impactSpeed=3000, impactParameter=0.25;
    double separation=2.2; // initial separation / sum of radii
    double internalEnergy=1e4;
    Material material=Material::Basalt;
    std::vector<BodyConfig> bodies; // empty uses the named preset's geometry
    void validate() const;
};
struct Experiment { SolverConfig solver; ScenarioConfig scenario; };
// Presets fill suitable solver scales; the explicit Experiment is never silently changed by makeScenario.
Experiment preset(const std::string& name="impact");
std::vector<BodyConfig> initialBodies(const ScenarioConfig& config, const SolverConfig& solver);
std::vector<Particle> makeScenario(const ScenarioConfig& config, const SolverConfig& solver);
double latticeSpacing(const ScenarioConfig& config);
}
