#include "impact/scenario.hpp"
#include <algorithm>
#include <cmath>
#include <numbers>
#include <stdexcept>

namespace impact {
void ScenarioConfig::validate() const {
    if(name!="impact"&&name!="grazing"&&name!="orbit") throw std::invalid_argument("Scenario must be impact, grazing or orbit");
    if(targetParticles<32 || targetParticles>2000000) throw std::invalid_argument("target_particles must be between 32 and 2000000");
    auto positive=[](double x){return x>0&&std::isfinite(x);};
    if(!positive(targetRadius)||!positive(radiusRatio)||radiusRatio>1||!positive(density)||
       !(impactSpeed>=0)||!std::isfinite(impactSpeed)||!(impactParameter>=0)||impactParameter>1||
       !std::isfinite(impactParameter)||!positive(separation)||separation<=1||
       !(internalEnergy>=0)||!std::isfinite(internalEnergy)) throw std::invalid_argument("Invalid body parameters");
    (void)materialName(material);
    if(name!="orbit" && radiusRatio*targetRadius < 0.51*latticeSpacing(*this))
        throw std::invalid_argument("Impactor is unresolved: increase particle count or radius ratio");
}
double latticeSpacing(const ScenarioConfig& c) {
    return std::cbrt(4*std::numbers::pi/(3*static_cast<double>(c.targetParticles)))*c.targetRadius;
}
Experiment preset(const std::string& name) {
    Experiment e; e.scenario.name=name;
    if(name=="grazing") e.scenario.impactParameter=0.75;
    else if(name=="orbit") { e.solver.hydrodynamics=false; e.solver.gravity=GravityMode::Direct;
        e.solver.maxTimeStep=5; e.solver.softening=1000; e.scenario.impactParameter=0; }
    else if(name!="impact") throw std::invalid_argument("Unknown preset: "+name);
    e.solver.smoothingLength=1.2*latticeSpacing(e.scenario);
    if(name!="orbit") e.solver.softening=0.5*e.solver.smoothingLength;
    return e;
}
std::vector<Particle> makeScenario(const ScenarioConfig& c,const SolverConfig& solver) {
    c.validate(); solver.validate();
    if(c.name=="orbit") {
        if(solver.hydrodynamics) throw std::invalid_argument("Orbit preset requires hydrodynamics=false");
        if(solver.gravity==GravityMode::None || solver.G<=0) throw std::invalid_argument("Orbit preset requires gravity");
        const double m=4*std::numbers::pi/3*std::pow(c.targetRadius,3)*c.density;
        const double distance=c.separation*2*c.targetRadius;
        const double speed=std::sqrt(solver.G*m*distance*distance/
            (2*std::pow(distance*distance+solver.softening*solver.softening,1.5)));
        Particle a,b; a.id=0; b.id=1; b.body=1;
        a.mass=b.mass=m; a.material=b.material=c.material;
        a.position={-distance/2,0,0}; b.position={distance/2,0,0};
        a.velocity={0,-speed,0}; b.velocity={0,speed,0};
        return {a,b};
    }
    std::vector<Particle> particles;
    const double dx=latticeSpacing(c), mass=c.density*dx*dx*dx;
    const double sumRadius=c.targetRadius*(1+c.radiusRatio), y=c.impactParameter*sumRadius;
    const double distance=c.separation*sumRadius;
    const Vec3 offset{std::sqrt(distance*distance-y*y),y,0};
    auto sphere=[&](double radius,Vec3 center,Vec3 velocity,std::uint32_t body) {
        const int n=static_cast<int>(std::ceil(radius/dx));
        const auto start=particles.size();
        for(int x=-n;x<=n;++x) for(int y=-n;y<=n;++y) for(int z=-n;z<=n;++z) {
            const Vec3 r{x*dx,y*dx,z*dx};
            if(r.norm2()>radius*radius) continue;
            Particle p; p.id=particles.size(); p.body=body; p.material=c.material;
            p.position=center+r; p.velocity=velocity; p.mass=mass; p.internalEnergy=c.internalEnergy;
            particles.push_back(p);
        }
        if(particles.size()==start) throw std::invalid_argument("No particles in body");
    };
    sphere(c.targetRadius,{}, {},0);
    sphere(c.targetRadius*c.radiusRatio,offset,{-c.impactSpeed,0,0},1);
    Vec3 center,momentum; double total=0;
    for(const auto& p:particles) {center+=p.position*p.mass; momentum+=p.velocity*p.mass; total+=p.mass;}
    for(auto& p:particles) {p.position-=center/total; p.velocity-=momentum/total;}
    return particles;
}
}
