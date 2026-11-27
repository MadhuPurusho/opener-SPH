#include "impact/simulation.hpp"
#include "impact/kernel.hpp"
#include "parallel.hpp"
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
constexpr double basaltShearModulus=22.7e9;
constexpr double basaltYield=100e6;
constexpr double coldEnergy=1e3; // J/kg

double availableCooling(const Particle& particle) {
    return particle.material==Material::Basalt ? std::min(1.0,particle.internalEnergy/coldEnergy) : 1.0;
}

double strengthFraction(double energy) {
    return std::clamp(1-energy/4.72e6,0.0,1.0);
}
ShearStress yieldLimited(ShearStress stress,double energy) {
    const double mean=(stress.diagonal.x+stress.diagonal.y+stress.diagonal.z)/3;
    stress.diagonal-=Vec3{mean,mean,mean};
    const double limit=basaltYield*strengthFraction(energy);
    const double equivalent=std::sqrt(1.5*(stress.diagonal.norm2()+2*stress.offDiagonal.norm2()));
    if(equivalent>limit) return stress*(limit/equivalent);
    return stress;
}
ShearStress elasticRate(const Particle& p,const std::array<Vec3,3>& gradient) {
    const auto& [x,y,z]=gradient;
    const double mean=(x.x+y.y+z.z)/3;
    const double mu=basaltShearModulus*strengthFraction(p.internalEnergy);
    // The skew part of the velocity gradient rotates the existing stress with the material.
    const double xy=0.5*(x.y-y.x), xz=0.5*(x.z-z.x), yz=0.5*(y.z-z.y);
    const Vec3 spinX=p.stress.apply({0,xy,xz});
    const Vec3 spinY=p.stress.apply({-xy,0,yz});
    const Vec3 spinZ=p.stress.apply({-xz,-yz,0});
    return {{2*(mu*(x.x-mean)+spinX.x),2*(mu*(y.y-mean)+spinY.y),2*(mu*(z.z-mean)+spinZ.z)},
            {mu*(x.y+y.x)+spinX.y+spinY.x,mu*(x.z+z.x)+spinX.z+spinZ.x,mu*(y.z+z.y)+spinY.z+spinZ.y}};
}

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
void findNeighbors(const std::vector<Particle>& p,double h,std::vector<std::vector<std::size_t>>& neighbors) {
    std::unordered_map<Cell,std::vector<std::size_t>,CellHash> grid;
    std::vector<Cell> cells;
    cells.reserve(p.size());
    for(std::size_t i=0;i<p.size();++i) {
        cells.push_back(cellOf(p[i].position,2*h));
        grid[cells.back()].push_back(i);
    }
    const auto& buckets=grid;
    neighbors.resize(p.size());
    parallelParticles(p.size(),[&](std::size_t i) {
        const auto c=cells[i];
        auto& list=neighbors[i];
        list.clear();
        for(int x=-1;x<=1;++x) for(int y=-1;y<=1;++y) for(int z=-1;z<=1;++z) {
            auto it=buckets.find({c.x+x,c.y+y,c.z+z});
            if(it==buckets.end()) continue;
            for(auto j:it->second) if(j!=i && (p[i].position-p[j].position).norm2()<4*h*h)
                list.push_back(j);
        }
        // Accumulate incoming pairs by particle index and preserve the cell traversal order of outgoing pairs.
        const auto incoming=std::stable_partition(list.begin(),list.end(),[i](auto j) { return j<i; });
        std::sort(list.begin(),incoming);
    });
}
bool validDynamicState(const std::vector<Particle>& p) {
    return std::all_of(p.begin(),p.end(),[](const Particle& a) {
        return a.position.finite() && a.velocity.finite() && a.acceleration.finite() &&
               a.internalEnergy>=0 && std::isfinite(a.internalEnergy) && std::isfinite(a.energyRate) && a.stress.finite();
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
           !(a.internalEnergy>=0)||!std::isfinite(a.internalEnergy)||!a.stress.finite()||!ids.insert(a.id).second)
            throw std::invalid_argument("Particles require unique ids and finite state, mass > 0, u >= 0");
        (void)materialName(a.material);
        totalMass+=a.mass;
    }
    if(!std::isfinite(totalMass)) throw std::invalid_argument("Total particle mass exceeds floating-point range");
    evaluate();
}
void Simulation::evaluate() {
    evaluate(true,false);
}
void Simulation::evaluate(bool rebuildNeighbors,bool reuseGravity) {
    const double h=config_.smoothingLength;
    CubicSpline kernel(h);
    const bool strength=config_.solidStrength&&config_.hydrodynamics;
    for(auto& p:particles_) {
        p.acceleration={}; p.energyRate=0; p.potential=0;
        p.density=0; p.pressure=0; p.soundSpeed=0; p.signalSpeed=0;
        p.stressRate={};
    }
    pairCount_=0;
    if(config_.hydrodynamics) {
        if(rebuildNeighbors) findNeighbors(particles_,h,neighbors_);
        for(const auto& list:neighbors_) pairCount_+=list.size();
        pairCount_/=2;
        pressureTerms_.resize(particles_.size());
        parallelParticles(particles_.size(),[&](std::size_t i) {
            auto& p=particles_[i];
            p.density=p.mass*kernel.value(0);
            for(auto j:neighbors_[i]) {
                const auto& other=particles_[j];
                p.density+=other.mass*kernel.value((p.position-other.position).norm());
            }
            const auto eos=equationOfState(p.material,p.density,p.internalEnergy,config_.gamma);
            p.pressure=eos.pressure; p.soundSpeed=eos.soundSpeed;
            if(strength&&p.material==Material::Basalt)
                p.soundSpeed=std::hypot(p.soundSpeed,std::sqrt(4.0/3*basaltShearModulus*strengthFraction(p.internalEnergy)/p.density));
            p.signalSpeed=2*p.soundSpeed;
            pressureTerms_[i]=p.pressure/(p.density*p.density);
        });
        parallelParticles(particles_.size(),[&](std::size_t i) {
            auto& p=particles_[i];
            const bool solid=strength&&p.material==Material::Basalt;
            const double inverseDensity=solid?1/p.density:0;
            const auto stress=p.stress*(inverseDensity*inverseDensity);
            std::array<Vec3,3> gradient{};
            for(auto j:neighbors_[i]) {
                const auto& other=particles_[j];
                const Vec3 r=p.position-other.position, v=p.velocity-other.velocity, grad=kernel.gradient(r);
                const double vr=v.dot(r), denominator=r.norm2()+0.01*h*h;
                double visc=0, signal=p.soundSpeed+other.soundSpeed;
                if(vr<0) {
                    const double mu=h*vr/denominator;
                    visc=(-config_.viscosityAlpha*0.5*signal*mu+
                           config_.viscosityBeta*mu*mu)/(0.5*(p.density+other.density));
                    signal+=3*(-vr/std::sqrt(denominator));
                }
                p.signalSpeed=std::max(p.signalSpeed,signal);
                const double work=v.dot(grad);
                // Below the cold cutoff, taper extracting work and its matching force together.
                const double pressureI=pressureTerms_[i]*(work<0?availableCooling(p):1);
                const double pressureJ=pressureTerms_[j]*(work<0?availableCooling(other):1);
                const Vec3 force=grad*(pressureI+pressureJ+visc);
                p.acceleration-=force*other.mass;
                p.energyRate+=other.mass*(pressureI+0.5*visc)*work;
                if(strength) {
                    Vec3 shear;
                    if(solid) {
                        shear=stress.apply(grad);
                        const double shearWork=v.dot(shear);
                        const double factor=shearWork>0?availableCooling(p):1;
                        shear=shear*factor;
                        p.energyRate-=other.mass*shearWork*factor;
                        const Vec3 weighted=grad*(-other.mass/other.density);
                        gradient[0]+=weighted*v.x;
                        gradient[1]+=weighted*v.y;
                        gradient[2]+=weighted*v.z;
                    }
                    if(other.material==Material::Basalt) {
                        const auto traction=other.stress.apply(grad)/(other.density*other.density);
                        shear+=traction*(v.dot(traction)>0?availableCooling(other):1);
                    }
                    p.acceleration+=shear*other.mass;
                }
            }
            if(solid) p.stressRate=elasticRate(p,gradient);
        });
    }
    const bool canReuseGravity=reuseGravity && gravityAccelerations_.size()==particles_.size() &&
                               gravityPotentials_.size()==particles_.size();
    if(canReuseGravity) {
        for(std::size_t i=0;i<particles_.size();++i) {
            particles_[i].acceleration+=gravityAccelerations_[i];
            particles_[i].potential=gravityPotentials_[i];
        }
    } else {
        std::vector<Vec3> hydrodynamicAccelerations;
        hydrodynamicAccelerations.reserve(particles_.size());
        for(const auto& p:particles_) hydrodynamicAccelerations.push_back(p.acceleration);
        for(auto& p:particles_) p.acceleration={};
        addGravity(particles_,config_.gravity,config_.G,config_.softening,config_.openingAngle);
        gravityAccelerations_.resize(particles_.size());
        gravityPotentials_.resize(particles_.size());
        for(std::size_t i=0;i<particles_.size();++i) {
            gravityAccelerations_[i]=particles_[i].acceleration;
            gravityPotentials_[i]=particles_[i].potential;
            particles_[i].acceleration+=hydrodynamicAccelerations[i];
        }
    }
    for(const auto& p:particles_) {
        if(!p.acceleration.finite()||!std::isfinite(p.energyRate)||!std::isfinite(p.potential)||
           !std::isfinite(p.density)||!std::isfinite(p.pressure)||!std::isfinite(p.soundSpeed)||!p.stressRate.finite())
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
            if(config_.solidStrength&&config_.hydrodynamics&&p.material==Material::Basalt)
                p.stress=yieldLimited(b.stress+b.stressRate*dt,p.internalEnergy);
        }
        bool valid=validDynamicState(particles_);
        if(valid) {
            evaluate();
            for(std::size_t i=0;i<particles_.size();++i) {
                auto& p=particles_[i]; const auto& b=before[i];
                p.velocity=b.velocity+(b.acceleration+p.acceleration)*(0.5*dt);
                p.internalEnergy=b.internalEnergy+(b.energyRate+p.energyRate)*(0.5*dt);
                if(config_.solidStrength&&config_.hydrodynamics&&p.material==Material::Basalt)
                    p.stress=yieldLimited(b.stress+(b.stressRate+p.stressRate)*(0.5*dt),p.internalEnergy);
            }
            valid=validDynamicState(particles_);
        }
        if(valid) {
            // The corrected pass changes velocity and energy, but not position.
            evaluate(false,true); // positions match the predicted pass; reuse its neighbor and gravity data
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
