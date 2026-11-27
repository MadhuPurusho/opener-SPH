#pragma once
#include "impact/gravity.hpp"
#include <cstddef>
#include <limits>
#include <vector>

namespace impact {
struct SolverConfig {
    bool hydrodynamics=true;
    GravityMode gravity=GravityMode::Tree;
    double G=gravitationalConstant;
    double smoothingLength=12000; // fixed, global h [m]
    double softening=6000; // fixed Plummer epsilon [m]
    double openingAngle=0.5;
    double gamma=5.0/3.0;
    double viscosityAlpha=1, viscosityBeta=2;
    double cfl=0.25, accelerationFactor=0.2;
    double maxTimeStep=0.5, minTimeStep=1e-12;
    bool solidStrength=false;
    void validate() const;
};
struct Diagnostics {
    double time{}, dt{}, mass{}, kinetic{}, thermal{}, potential{};
    double minDensity{}, maxDensity{}, maxSpeed{}, maxSoundSpeed{};
    Vec3 momentum, angularMomentum, centerOfMass;
    std::size_t step{}, particles{}, neighborPairs{}, rejectedSteps{};
    double totalEnergy() const { return kinetic+thermal+potential; }
};
class Simulation {
public:
    Simulation(SolverConfig config, std::vector<Particle> particles,
               double initialTime=0, std::size_t initialStep=0);
    // Returns the actual stable timestep, never exceeding the requested interval.
    double step(double maximumInterval=std::numeric_limits<double>::infinity());
    void evaluate();
    double stableTimeStep() const;
    Diagnostics diagnostics() const;
    const std::vector<Particle>& particles() const { return particles_; }
    const SolverConfig& config() const { return config_; }
    double time() const { return time_; }
    std::size_t stepCount() const { return step_; }
private:
    SolverConfig config_;
    std::vector<Particle> particles_;
    double time_=0, lastDt_=0;
    std::size_t step_=0, pairCount_=0, rejected_=0;
    std::vector<std::vector<std::size_t>> neighbors_;
    std::vector<double> pressureTerms_;
    std::vector<Vec3> gravityAccelerations_;
    std::vector<double> gravityPotentials_;
    void evaluate(bool rebuildNeighbors, bool reuseGravity);
};
}
