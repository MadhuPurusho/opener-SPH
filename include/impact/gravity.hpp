#pragma once
#include "impact/particle.hpp"
#include <span>
#include <string>

namespace impact {
inline constexpr double gravitationalConstant=6.67430e-11;
enum class GravityMode { None, Direct, Tree };
std::string gravityName(GravityMode mode);
GravityMode parseGravity(const std::string& name);
// Add accelerations and set specific potentials. Plummer softening, no self-interaction.
void addGravity(std::span<Particle> particles, GravityMode mode, double G,
                double softening, double openingAngle);
}
