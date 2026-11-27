#pragma once
#include "impact/eos.hpp"
#include "impact/vec3.hpp"
#include <cstdint>

namespace impact {
struct ShearStress {
    Vec3 diagonal, offDiagonal; // xy, xz, yz
    Vec3 apply(Vec3 v) const {
        return {diagonal.x*v.x+offDiagonal.x*v.y+offDiagonal.y*v.z,
                offDiagonal.x*v.x+diagonal.y*v.y+offDiagonal.z*v.z,
                offDiagonal.y*v.x+offDiagonal.z*v.y+diagonal.z*v.z};
    }
    ShearStress operator+(ShearStress other) const {
        return {diagonal+other.diagonal,offDiagonal+other.offDiagonal};
    }
    ShearStress operator*(double factor) const {
        return {diagonal*factor,offDiagonal*factor};
    }
    bool finite() const { return diagonal.finite()&&offDiagonal.finite(); }
};

struct Particle {
    std::uint64_t id{};
    std::uint32_t body{};
    Material material=Material::Basalt;
    Vec3 position, velocity, acceleration;
    double mass=1;
    double internalEnergy=0; // specific energy [J/kg]
    double density=0, pressure=0, soundSpeed=0;
    double energyRate=0, potential=0, signalSpeed=0;
    ShearStress stress, stressRate;
};
}
