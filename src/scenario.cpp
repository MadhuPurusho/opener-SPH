#include "impact/scenario.hpp"
#include <algorithm>
#include <cmath>
#include <numbers>
#include <stdexcept>
#include <unordered_set>

namespace impact {
void ScenarioConfig::validate() const {
    if(name!="impact"&&name!="grazing"&&name!="orbit"&&name!="accretion")
        throw std::invalid_argument("Scenario must be impact, grazing, orbit or accretion");
    if(targetParticles<32 || targetParticles>2000000) throw std::invalid_argument("target_particles must be between 32 and 2000000");
    auto positive=[](double x){return x>0&&std::isfinite(x);};
    if(!positive(density)||!(internalEnergy>=0)||!std::isfinite(internalEnergy))
        throw std::invalid_argument("Density must be positive and initial energy must be finite and nonnegative");
    (void)materialName(material);
    if(!bodies.empty()) {
        if(bodies.size()>maxSceneBodies) throw std::invalid_argument("A scene supports up to 64 objects");
        std::unordered_set<std::uint32_t> ids;
        for(const auto& body:bodies) {
            if(!positive(body.radius)||!body.position.finite()||!body.velocity.finite())
                throw std::invalid_argument("Objects need a positive radius and finite position and velocity");
            if(!ids.insert(body.id).second) throw std::invalid_argument("Object identifiers must be unique");
        }
        return;
    }
    if(!positive(targetRadius)||!positive(radiusRatio)||radiusRatio>1||
       !(impactSpeed>=0)||!std::isfinite(impactSpeed)||!(impactParameter>=0)||impactParameter>1||
       !std::isfinite(impactParameter)||!positive(separation)||separation<=1)
        throw std::invalid_argument("Invalid body parameters");
    if(name!="orbit" && radiusRatio*targetRadius < 0.51*latticeSpacing(*this))
        throw std::invalid_argument("Impactor is unresolved: increase particle count or radius ratio");
}
double latticeSpacing(const ScenarioConfig& c) {
    double radius=c.bodies.empty()?c.targetRadius:0;
    for(const auto& body:c.bodies) if(!body.pointMass) radius=std::max(radius,body.radius);
    if(radius==0) for(const auto& body:c.bodies) radius=std::max(radius,body.radius);
    return std::cbrt(4*std::numbers::pi/(3*static_cast<double>(c.targetParticles)))*radius;
}
Experiment preset(const std::string& name) {
    Experiment e; e.scenario.name=name;
    e.solver.solidStrength=name!="orbit";
    if(name=="grazing") e.scenario.impactParameter=0.75;
    else if(name=="accretion") {
        e.scenario.impactSpeed=45;
        e.scenario.impactParameter=0.42;
        e.scenario.separation=1.13;
        e.solver.maxTimeStep=2;
    }
    else if(name=="orbit") { e.solver.hydrodynamics=false; e.solver.gravity=GravityMode::Direct;
        e.solver.maxTimeStep=5; e.solver.softening=1000; e.scenario.impactParameter=0; }
    else if(name!="impact") throw std::invalid_argument("Unknown preset: "+name);
    e.solver.smoothingLength=1.2*latticeSpacing(e.scenario);
    if(name!="orbit") e.solver.softening=0.5*e.solver.smoothingLength;
    return e;
}
std::vector<BodyConfig> initialBodies(const ScenarioConfig& c,const SolverConfig& solver) {
    c.validate(); solver.validate();
    if(!c.bodies.empty()) return c.bodies;
    if(c.name=="orbit") {
        if(solver.hydrodynamics) throw std::invalid_argument("Orbit preset requires hydrodynamics=false");
        if(solver.gravity==GravityMode::None || solver.G<=0) throw std::invalid_argument("Orbit preset requires gravity");
        const double m=4*std::numbers::pi/3*std::pow(c.targetRadius,3)*c.density;
        const double distance=c.separation*2*c.targetRadius;
        const double speed=std::sqrt(solver.G*m*distance*distance/
            (2*std::pow(distance*distance+solver.softening*solver.softening,1.5)));
        return {{0,c.targetRadius,{-distance/2,0,0},{0,-speed,0},true},
                {1,c.targetRadius,{distance/2,0,0},{0,speed,0},true}};
    }
    const double sumRadius=c.targetRadius*(1+c.radiusRatio), y=c.impactParameter*sumRadius;
    const double distance=c.separation*sumRadius;
    const Vec3 offset{std::sqrt(distance*distance-y*y),y,0};
    return {{0,c.targetRadius,{}, {},false},
            {1,c.targetRadius*c.radiusRatio,offset,{-c.impactSpeed,0,0},false}};
}
std::vector<Particle> makeScenario(const ScenarioConfig& c,const SolverConfig& solver) {
    const auto bodies=initialBodies(c,solver);
    std::vector<Particle> particles;
    const double dx=latticeSpacing(c), mass=c.density*dx*dx*dx;
    constexpr std::size_t maxParticles=4'000'000;
    if(!c.bodies.empty()) {
        double estimate=0;
        for(const auto& body:bodies) {
            if(!body.pointMass) estimate+=4*std::numbers::pi/3*std::pow(body.radius/dx,3);
        }
        if(!std::isfinite(estimate)||estimate>maxParticles)
            throw std::invalid_argument("Scene exceeds four million particles. Reduce the target count.");
    }
    for(const auto& body:bodies) {
        const auto append=[&](Vec3 offset,double particleMass,double energy) {
            if(particles.size()==maxParticles) throw std::invalid_argument("Scene exceeds four million particles");
            Particle p;
            p.id=particles.size(); p.body=body.id; p.material=c.material;
            p.position=body.position+offset; p.velocity=body.velocity; p.mass=particleMass; p.internalEnergy=energy;
            particles.push_back(p);
        };
        if(body.pointMass) {
            if(solver.hydrodynamics) throw std::invalid_argument("Point masses require hydrodynamics to be off");
            append({},4*std::numbers::pi/3*std::pow(body.radius,3)*c.density,0);
            continue;
        }
        const double cells=body.radius/dx;
        if(!std::isfinite(cells)||cells>100||cells<0.51)
            throw std::invalid_argument("Object radius is unresolved at this particle count. Increase the count or radius.");
        const int n=static_cast<int>(std::ceil(cells));
        for(int x=-n;x<=n;++x) for(int y=-n;y<=n;++y) for(int z=-n;z<=n;++z) {
            const Vec3 r{x*dx,y*dx,z*dx};
            if(r.norm2()<=body.radius*body.radius) append(r,mass,c.internalEnergy);
        }
    }
    if(!c.bodies.empty()||c.name=="orbit") return particles;
    Vec3 center,momentum; double total=0;
    for(const auto& p:particles) {center+=p.position*p.mass; momentum+=p.velocity*p.mass; total+=p.mass;}
    for(auto& p:particles) {p.position-=center/total; p.velocity-=momentum/total;}
    return particles;
}
}
