#include "impact/eos.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace impact {
namespace {
double rawPressure(double rho, double u, const TillotsonParameters& p) {
    const double eta=rho/p.rho0, mu=eta-1, q=u/(p.u0*eta*eta);
    const double cold=(p.a+p.b/(1+q))*rho*u+p.A*mu+p.B*mu*mu;
    if (eta>=1 || u<=p.uIncipient) return cold;
    const double z=1/eta-1;
    const double hot=p.a*rho*u+(p.b*rho*u/(1+q)+p.A*mu*std::exp(-p.beta*z))*std::exp(-p.alpha*z*z);
    if (u>=p.uComplete) return hot;
    const double f=(u-p.uIncipient)/(p.uComplete-p.uIncipient);
    return (1-f)*cold+f*hot;
}
void checkState(double rho, double u) {
    if (!(rho>0) || !std::isfinite(rho) || !(u>=0) || !std::isfinite(u))
        throw std::invalid_argument("EOS requires finite rho > 0 and u >= 0");
}
}
double tillotsonPressure(double rho, double u, const TillotsonParameters& p) {
    checkState(rho,u);
    const std::array<double,11> parameters{p.rho0,p.A,p.B,p.u0,p.uIncipient,p.uComplete,p.a,p.b,p.alpha,p.beta,rho};
    if(!std::all_of(parameters.begin(),parameters.end(),[](double v){return std::isfinite(v);}))
        throw std::invalid_argument("Tillotson parameters must be finite");
    if (!(p.rho0>0 && p.A>0 && p.B>=0 && p.u0>0 && p.uIncipient>=0 &&
          p.uComplete>p.uIncipient && p.a>=0 && p.b>=0 && p.alpha>=0 && p.beta>=0))
        throw std::invalid_argument("Invalid Tillotson parameters");
    const double pressure=rawPressure(rho,u,p);
    if(!std::isfinite(pressure)) throw std::overflow_error("Tillotson pressure exceeds floating-point range");
    return std::max(0.0,pressure);
}
Thermodynamics equationOfState(Material material, double rho, double u, double gamma) {
    checkState(rho,u);
    if (material==Material::IdealGas) {
        if (!(gamma>1) || !std::isfinite(gamma)) throw std::invalid_argument("gamma must exceed 1");
        const double pressure=(gamma-1)*rho*u;
        return {pressure,std::sqrt(gamma*(gamma-1)*u)};
    }
    if (material!=Material::Basalt) throw std::invalid_argument("Unknown material id");
    const TillotsonParameters p;
    const double pressure=tillotsonPressure(rho,u,p);
    // c_s^2 = (dP/drho)_u + P/rho^2 (dP/du)_rho. Differentiate the
    // unclipped branches; a bulk-modulus floor also controls cold free surfaces.
    const double dr=rho*1e-5, du=std::max(1.0,std::abs(u)*1e-5);
    const double dR=(rawPressure(rho+dr,u,p)-rawPressure(rho-dr,u,p))/(2*dr);
    const double lower=std::max(0.0,u-du);
    const double dU=(rawPressure(rho,u+du,p)-rawPressure(rho,lower,p))/(u+du-lower);
    const double c2=std::max(p.A/p.rho0,dR+pressure/(rho*rho)*dU);
    return {pressure,std::sqrt(c2)};
}
std::string materialName(Material m) {
    if (m==Material::IdealGas) return "gas";
    if (m==Material::Basalt) return "basalt";
    throw std::invalid_argument("Unknown material id");
}
Material parseMaterial(const std::string& s) {
    if (s=="gas") return Material::IdealGas;
    if (s=="basalt") return Material::Basalt;
    throw std::invalid_argument("Material must be gas or basalt");
}
}
