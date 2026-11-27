#include "impact/simulation.hpp"
#include "impact/kernel.hpp"
#include <algorithm>
#include <array>
#include <cstdint>
#include <stdexcept>
#include <unordered_map>
#include <unordered_set>

namespace impact {
void SolverConfig::validate() const {
    const auto positive=[](double x){return x>0&&std::isfinite(x);};
    const auto nonnegative=[](double x){return x>=0&&std::isfinite(x);};
    if(!positive(smoothingLength)||!positive(softening)||!positive(maxTimeStep)||
       !positive(minTimeStep)||minTimeStep>maxTimeStep||!positive(cfl)||cfl>1||
       !positive(accelerationFactor)||!nonnegative(G)||!nonnegative(openingAngle)||openingAngle>1||
       !positive(gamma-1)||!nonnegative(viscosityAlpha)||!nonnegative(viscosityBeta))
        throw std::invalid_argument("Invalid solver settings: check positive scales, 0 < CFL <= 1, 0 <= theta <= 1, gamma > 1");
    (void)gravityName(gravity);
}
namespace {
struct Cell {
    std::int64_t x,y,z;
    bool operator==(const Cell&) const=default;
};
struct CellHash {
    std::size_t operator()(const Cell& k) const {
        // Unsigned arithmetic makes wrapping well-defined, including negative cells.
        return static_cast<std::uint64_t>(k.x)*73856093ULL ^
               static_cast<std::uint64_t>(k.y)*19349663ULL ^
               static_cast<std::uint64_t>(k.z)*83492791ULL;
    }
};
Cell cellOf(Vec3 p,double size) {
    auto component=[size](double v) {
        const double c=std::floor(v/size);
        if(!std::isfinite(c)||std::abs(c)>9e18) throw std::runtime_error("Particle position exceeds neighbor-grid range");
        return static_cast<std::int64_t>(c);
    };
    return {component(p.x),component(p.y),component(p.z)};
}
using Pair=std::pair<std::size_t,std::size_t>;
std::vector<Pair> neighbors(const std::vector<Particle>& p,double h) {
    std::unordered_map<Cell,std::vector<std::size_t>,CellHash> grid;
    grid.reserve(p.size());
    for(std::size_t i=0;i<p.size();++i) grid[cellOf(p[i].position,2*h)].push_back(i);
    std::vector<Pair> pairs; pairs.reserve(p.size()*32);
    for(std::size_t i=0;i<p.size();++i) {
        const Cell c=cellOf(p[i].position,2*h);
        for(int x=-1;x<=1;++x) for(int y=-1;y<=1;++y) for(int z=-1;z<=1;++z) {
            auto it=grid.find({c.x+x,c.y+y,c.z+z});
            if(it==grid.end()) continue;
            for(auto j:it->second) if(j>i && (p[i].position-p[j].position).norm2()<4*h*h)
                pairs.emplace_back(i,j);
        }
    }
    return pairs;
}
bool validDynamicState(const std::vector<Particle>& p) {
    return std::all_of(p.begin(),p.end(),[](const Particle& a) {
        return a.position.finite() && a.velocity.finite() && a.acceleration.finite() &&
               a.internalEnergy>=0 && std::isfinite(a.internalEnergy) && std::isfinite(a.energyRate);
    });
}
}
Simulation::Simulation(SolverConfig c,std::vector<Particle> p,double t,std::size_t s)
    :config_(c),particles_(std::move(p)),time_(t),step_(s) {
    config_.validate();
    if(particles_.empty()) throw std::invalid_argument("Simulation requires at least one particle");
    if(!(time_>=0)||!std::isfinite(time_)) throw std::invalid_argument("Invalid simulation time");
    std::unordered_set<std::uint64_t> ids;
    double totalMass=0;
    for(const auto& a:particles_) {
        if(!a.position.finite()||!a.velocity.finite()||!(a.mass>0)||!std::isfinite(a.mass)||
           !(a.internalEnergy>=0)||!std::isfinite(a.internalEnergy)||!ids.insert(a.id).second)
            throw std::invalid_argument("Particles require unique ids and finite state, mass > 0, u >= 0");
        (void)materialName(a.material);
        totalMass+=a.mass;
    }
    if(!std::isfinite(totalMass)) throw std::invalid_argument("Total particle mass exceeds floating-point range");
    evaluate();
}
void Simulation::evaluate() {
    const double h=config_.smoothingLength;
    CubicSpline kernel(h);
    for(auto& p:particles_) {
        p.acceleration={}; p.energyRate=0; p.potential=0;
        p.density=0; p.pressure=0; p.soundSpeed=0; p.signalSpeed=0;
    }
    pairCount_=0;
    if(config_.hydrodynamics) {
        auto pairs=neighbors(particles_,h); pairCount_=pairs.size();
        for(auto& p:particles_) p.density=p.mass*kernel.value(0);
        for(const auto& [i,j]:pairs) {
            const double w=kernel.value((particles_[i].position-particles_[j].position).norm());
            particles_[i].density+=particles_[j].mass*w;
            particles_[j].density+=particles_[i].mass*w;
        }
        for(auto& p:particles_) {
            const auto eos=equationOfState(p.material,p.density,p.internalEnergy,config_.gamma);
            p.pressure=eos.pressure; p.soundSpeed=eos.soundSpeed; p.signalSpeed=2*eos.soundSpeed;
        }
        for(const auto& [i,j]:pairs) {
            auto& a=particles_[i]; auto& b=particles_[j];
            const Vec3 r=a.position-b.position, v=a.velocity-b.velocity, grad=kernel.gradient(r);
            const double vr=v.dot(r), r2=r.norm2();
            double visc=0;
            if(vr<0) {
                const double mu=h*vr/(r2+0.01*h*h);
                visc=(-config_.viscosityAlpha*0.5*(a.soundSpeed+b.soundSpeed)*mu+
                       config_.viscosityBeta*mu*mu)/(0.5*(a.density+b.density));
            }
            const double signal=a.soundSpeed+b.soundSpeed+
                3*std::max(0.0,-vr/std::sqrt(r2+0.01*h*h));
            a.signalSpeed=std::max(a.signalSpeed,signal); b.signalSpeed=std::max(b.signalSpeed,signal);
            const double pa=a.pressure/(a.density*a.density), pb=b.pressure/(b.density*b.density);
            const Vec3 force=grad*(pa+pb+visc);
            a.acceleration-=force*b.mass; b.acceleration+=force*a.mass;
            const double work=v.dot(grad);
            a.energyRate+=b.mass*(pa+0.5*visc)*work;
            b.energyRate+=a.mass*(pb+0.5*visc)*work;
        }
    }
    addGravity(particles_,config_.gravity,config_.G,config_.softening,config_.openingAngle);
    for(const auto& p:particles_) {
        if(!p.acceleration.finite()||!std::isfinite(p.energyRate)||!std::isfinite(p.potential)||
           !std::isfinite(p.density)||!std::isfinite(p.pressure)||!std::isfinite(p.soundSpeed))
            throw std::runtime_error("Non-finite force or thermodynamic state");
    }
}
double Simulation::stableTimeStep() const {
    double dt=config_.maxTimeStep, mass=0; Vec3 momentum;
    for(const auto& p:particles_) {mass+=p.mass; momentum+=p.velocity*p.mass;}
    const Vec3 vcom=momentum/mass;
    for(const auto& p:particles_) {
        if(config_.hydrodynamics) {
            const double speed=std::max(p.signalSpeed,p.soundSpeed+(p.velocity-vcom).norm());
            if(speed>0) dt=std::min(dt,config_.cfl*config_.smoothingLength/speed);
            if(p.energyRate<0 && p.internalEnergy>0)
                dt=std::min(dt,0.2*p.internalEnergy/(-p.energyRate));
        }
        const double a=p.acceleration.norm();
        const double scale=config_.hydrodynamics?std::min(config_.smoothingLength,config_.softening):config_.softening;
        if(a>0) dt=std::min(dt,config_.accelerationFactor*std::sqrt(scale/a));
    }
    if(!(dt>=config_.minTimeStep)||!std::isfinite(dt))
        throw std::runtime_error("Stable timestep is below min_dt; reduce min_dt or revise the initial conditions");
    return dt;
}
double Simulation::step(double maximumInterval) {
    if(!(maximumInterval>0)) throw std::invalid_argument("Step interval must be positive");
    double dt=std::min(stableTimeStep(),maximumInterval);
    const auto before=particles_;
    const auto previousPairs=pairCount_;
    try {
    // Velocity-Verlet position update with predicted endpoint velocity/energy;
    // trapezoidal correction handles velocity-dependent artificial viscosity.
    for(int attempt=0;attempt<24;++attempt) {
        if(time_+dt==time_) throw std::runtime_error("Timestep is below floating-point time resolution");
        particles_=before;
        for(std::size_t i=0;i<particles_.size();++i) {
            auto& p=particles_[i]; const auto& b=before[i];
            p.position=b.position+b.velocity*dt+b.acceleration*(0.5*dt*dt);
            p.velocity=b.velocity+b.acceleration*dt;
            p.internalEnergy=b.internalEnergy+b.energyRate*dt;
        }
        bool valid=validDynamicState(particles_);
        if(valid) {
            evaluate();
            for(std::size_t i=0;i<particles_.size();++i) {
                auto& p=particles_[i]; const auto& b=before[i];
                p.velocity=b.velocity+(b.acceleration+p.acceleration)*(0.5*dt);
                p.internalEnergy=b.internalEnergy+(b.energyRate+p.energyRate)*(0.5*dt);
            }
            valid=validDynamicState(particles_);
        }
        if(valid) {
            evaluate(); // forces always correspond to the corrected, externally visible state
            time_+=dt; lastDt_=dt; ++step_;
            return dt;
        }
        ++rejected_; dt*=0.5;
        if(dt<config_.minTimeStep) break;
    }
    throw std::runtime_error("Step rejected: invalid state or negative internal energy; no energy floor was applied");
    } catch(...) {
        // Preserve the last accepted state even if force evaluation or allocation
        // fails, so callers can safely inspect and checkpoint after an exception.
        particles_=before; pairCount_=previousPairs;
        throw;
    }
}
Diagnostics Simulation::diagnostics() const {
    Diagnostics d; d.time=time_; d.dt=lastDt_; d.step=step_; d.particles=particles_.size();
    d.neighborPairs=pairCount_; d.rejectedSteps=rejected_; d.minDensity=std::numeric_limits<double>::infinity();
    for(const auto& p:particles_) {
        d.mass+=p.mass; d.kinetic+=0.5*p.mass*p.velocity.norm2();
        d.thermal+=p.mass*p.internalEnergy; d.potential+=0.5*p.mass*p.potential;
        d.momentum+=p.velocity*p.mass; d.angularMomentum+=p.position.cross(p.velocity)*p.mass;
        d.centerOfMass+=p.position*p.mass;
        d.minDensity=std::min(d.minDensity,p.density); d.maxDensity=std::max(d.maxDensity,p.density);
        d.maxSpeed=std::max(d.maxSpeed,p.velocity.norm()); d.maxSoundSpeed=std::max(d.maxSoundSpeed,p.soundSpeed);
    }
    d.centerOfMass=d.centerOfMass/d.mass;
    return d;
}
}
