#pragma once
#include <string>

namespace impact {
enum class Material { IdealGas=0, Basalt=1 };
struct Thermodynamics { double pressure{}, soundSpeed{}; };
struct TillotsonParameters {
    double rho0=2700, A=26.7e9, B=26.7e9, u0=487e6;
    double uIncipient=4.72e6, uComplete=18.2e6;
    double a=0.5, b=1.5, alpha=5, beta=5;
};
// SI units. The pressure law clips negative pressure; optional shear strength is evaluated by Simulation.
double tillotsonPressure(double rho, double u, const TillotsonParameters& p={});
Thermodynamics equationOfState(Material material, double rho, double u, double gamma=5.0/3.0);
std::string materialName(Material m);
Material parseMaterial(const std::string& name);
}
