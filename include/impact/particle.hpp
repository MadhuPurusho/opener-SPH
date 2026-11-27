#pragma once
#include "impact/eos.hpp"
#include "impact/vec3.hpp"
#include <cstdint>

namespace impact {
struct Particle {
    std::uint64_t id{};
    std::uint32_t body{};
    Material material=Material::Basalt;
    Vec3 position, velocity, acceleration;
    double mass=1;
    double internalEnergy=0; // specific energy [J/kg]
    double density=0, pressure=0, soundSpeed=0;
    double energyRate=0, potential=0, signalSpeed=0;
};
}
