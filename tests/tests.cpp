#include "impact/io.hpp"
#include "impact/kernel.hpp"
#include <algorithm>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <numbers>
#include <random>
#include <stdexcept>

using namespace impact;
namespace {
void require(bool condition,const std::string& message) {if(!condition) throw std::runtime_error(message);}
void close(double a,double b,double tolerance,const std::string& message) {
    require(std::isfinite(a)&&std::isfinite(b)&&std::abs(a-b)<=tolerance,message+" ("+std::to_string(a)+", "+std::to_string(b)+")");
}
void rejects(const std::function<void()>& fn) {bool threw=false;try {fn();}catch(const std::exception&) {threw=true;} require(threw,"Expected rejection");}
std::vector<Particle> cloud(std::size_t n) {
    std::mt19937 rng(1729); std::uniform_real_distribution<double> dist(-1,1);
    std::vector<Particle> ps(n);
    for(std::size_t i=0;i<n;++i) {auto& p=ps[i];p.id=i;p.position={dist(rng),dist(rng),dist(rng)};
        p.velocity={dist(rng)*0.1,dist(rng)*0.1,dist(rng)*0.1};p.mass=1.0/n;
        p.internalEnergy=2; p.material=Material::IdealGas;}
    return ps;
}
SolverConfig gasConfig() {SolverConfig c;c.gravity=GravityMode::None;c.smoothingLength=0.5;c.softening=0.1;c.maxTimeStep=0.001;return c;}
void kernelTest() {
    CubicSpline w(0.7); const int n=20000; const double dr=1.4/n; double integral=0;
    for(int i=0;i<n;++i) {double r=(i+0.5)*dr;integral+=4*std::numbers::pi*r*r*w.value(r)*dr;}
    close(integral,1,1e-9,"Kernel normalization");
    close(w.value(1.4),0,0,"Compact support"); close(w.gradient({}).norm(),0,0,"Gradient at zero");
    for(double r:{0.2,0.7,1.1}) {
        const double eps=1e-6,fd=(w.value(r+eps)-w.value(r-eps))/(2*eps);
        close(w.gradient({r,0,0}).x,fd,1e-8,"Kernel derivative");
    }
    rejects([]{CubicSpline bad(0);});
}
void eosTest() {
    auto gas=equationOfState(Material::IdealGas,3,2,1.4);
    close(gas.pressure,2.4,1e-14,"Gas pressure");close(gas.soundSpeed,std::sqrt(1.12),1e-14,"Gas sound speed");
    close(tillotsonPressure(2700,0),0,0,"Basalt reference pressure");
    close(tillotsonPressure(2970,0),26.7e9*0.11,1e-4,"Cold compression branch");
    require(tillotsonPressure(2500,0)>=0,"Tensile pressure floor");
    for(double rho:{100.,2000.,2700.,5000.}) for(double u:{0.,4.72e6,1e7,18.2e6,5e7}) {
        const auto t=equationOfState(Material::Basalt,rho,u);
        require(std::isfinite(t.soundSpeed)&&t.soundSpeed>0&&t.pressure>=0,"Finite Tillotson branches");
    }
    for(double boundary:{4.72e6,18.2e6}) {
        const auto a=tillotsonPressure(2000,boundary-0.1),b=tillotsonPressure(2000,boundary+0.1);
        require(std::abs(a-b)/std::max(a,1.)<1e-6,"Tillotson transition continuity");
    }
    rejects([]{equationOfState(Material::Basalt,0,1);});
}
void gravityTest() {
    std::vector<Particle> p(2);p[0].id=0;p[1].id=1;p[0].mass=2;p[1].mass=3;
    p[0].position={-1,0,0};p[1].position={1,0,0};
    addGravity(p,GravityMode::Direct,1,0.1,0.5);
    close(p[0].acceleration.x,6/std::pow(4.01,1.5),1e-14,"Softened gravity");
    close((p[0].acceleration*2+p[1].acceleration*3).norm(),0,1e-14,"Pair gravity momentum");
    close(p[0].potential,-3/std::sqrt(4.01),1e-14,"Potential");
    auto direct=cloud(400),tree=direct,exactTree=direct;
    addGravity(direct,GravityMode::Direct,1,0.05,0.4);
    addGravity(tree,GravityMode::Tree,1,0.05,0.4);
    addGravity(exactTree,GravityMode::Tree,1,0.05,0);
    double error=0,norm=0;
    for(std::size_t i=0;i<direct.size();++i) {
        close((direct[i].acceleration-exactTree[i].acceleration).norm(),0,1e-12,"Theta zero tree matches direct");
        error+=(direct[i].acceleration-tree[i].acceleration).norm2(); norm+=direct[i].acceleration.norm2();
    }
    require(std::sqrt(error/norm)<0.01,"Tree RMS force error < 1%");
    std::cout<<"      tree relative RMS force error = "<<std::sqrt(error/norm)<<'\n';
    auto coincident=cloud(32); for(auto& a:coincident) a.position={};
    addGravity(coincident,GravityMode::Tree,1,0.05,0.5);
    close(coincident[0].acceleration.norm(),0,0,"Coincident particles terminate safely");
}
void sphTest() {
    auto c=gasConfig();Simulation sim(c,cloud(120));
    CubicSpline kernel(c.smoothingLength);
    Vec3 force,torque; double energyRate=0,scale=0;
    const auto& ps=sim.particles();
    for(const auto& a:ps) {
        double rho=0;for(const auto& b:ps) rho+=b.mass*kernel.value((a.position-b.position).norm());
        close(a.density,rho,1e-13,"Hash neighbors match brute-force density");
        force+=a.acceleration*a.mass;torque+=a.position.cross(a.acceleration)*a.mass;
        energyRate+=a.mass*(a.velocity.dot(a.acceleration)+a.energyRate);
        scale+=a.mass*std::abs(a.energyRate);
    }
    close(force.norm(),0,1e-13,"SPH pair momentum");close(torque.norm(),0,1e-13,"SPH angular momentum");
    close(energyRate,0,1e-12*scale,"Semidiscrete SPH energy balance");
    const auto initial=sim.diagnostics(); for(int i=0;i<50;++i) sim.step(); const auto final=sim.diagnostics();
    close(final.mass,initial.mass,0,"Mass conservation");close((final.momentum-initial.momentum).norm(),0,1e-13,"Integrated momentum");
    require(std::abs(final.totalEnergy()-initial.totalEnergy())/initial.totalEnergy()<2e-4,"Integrated gas energy drift");
    std::cout<<"      gas relative energy change = "<<(final.totalEnergy()-initial.totalEnergy())/initial.totalEnergy()<<'\n';
}
void viscosityTest() {
    auto c=gasConfig();c.smoothingLength=1;std::vector<Particle> p(2);
    for(std::size_t i=0;i<2;++i) {p[i].id=i;p[i].material=Material::IdealGas;p[i].internalEnergy=0;p[i].position={i?0.25:-0.25,0,0};p[i].velocity={i?-1.:1.,0,0};}
    Simulation sim(c,p);require(sim.particles()[0].energyRate>0,"Approaching particles heat");
    for(auto& a:p) a.velocity=-a.velocity;
    Simulation expansion(c,p);close(expansion.particles()[0].energyRate,0,0,"No viscosity in expansion");
}
void orbitTest() {
    auto e=preset("orbit"); e.solver.G=1;e.solver.softening=0.01;e.solver.maxTimeStep=0.005;
    e.scenario.targetRadius=1;e.scenario.density=3/(4*std::numbers::pi);e.scenario.separation=1.5;
    Simulation sim(e.solver,makeScenario(e.scenario,e.solver));
    const auto initial=sim.diagnostics();const Vec3 start=sim.particles()[0].position;
    const double period=2*std::numbers::pi*start.norm()/sim.particles()[0].velocity.norm();
    while(sim.time()<period) sim.step(period-sim.time());
    const auto d=sim.diagnostics();
    require((sim.particles()[0].position-start).norm()<1e-4,"One-period orbital return");
    require(std::abs((d.totalEnergy()-initial.totalEnergy())/initial.totalEnergy())<1e-8,"Orbit energy");
    close((d.angularMomentum-initial.angularMomentum).norm(),0,1e-12,"Orbit angular momentum");
    std::cout<<"      orbit return error = "<<(sim.particles()[0].position-start).norm()
             <<", relative energy change = "<<(d.totalEnergy()-initial.totalEnergy())/std::abs(initial.totalEnergy())<<'\n';
}
void convergenceTest() {
    auto ps=cloud(32);auto c=gasConfig();c.viscosityAlpha=0;c.viscosityBeta=0;
    auto integrate=[&](double dt) {c.maxTimeStep=dt;Simulation s(c,ps);while(s.time()<0.04-1e-14)s.step(0.04-s.time());return s.particles();};
    auto reference=integrate(0.000125),fine=integrate(0.001),coarse=integrate(0.002);
    double ef=0,ec=0;
    for(std::size_t i=0;i<ps.size();++i) {ef+=(fine[i].velocity-reference[i].velocity).norm2();ec+=(coarse[i].velocity-reference[i].velocity).norm2();}
    require(std::sqrt(ec/ef)>3.5,"Second-order timestep convergence");
    std::cout<<"      timestep-halving error ratio = "<<std::sqrt(ec/ef)<<'\n';
}
void ioTest() {
    const auto dir=std::filesystem::temp_directory_path()/("impact-tests-"+std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    std::filesystem::create_directories(dir);
    struct Cleanup {std::filesystem::path path;~Cleanup(){std::error_code e;std::filesystem::remove_all(path,e);}} cleanup{dir};
    Simulation a(gasConfig(),cloud(40));for(int i=0;i<5;++i)a.step();
    writeCheckpoint(a,dir/"state.impact"); auto b=readCheckpoint(dir/"state.impact");
    close(a.time(),b.time(),0,"Checkpoint time"); require(a.stepCount()==b.stepCount(),"Checkpoint step");
    a.step();b.step();for(std::size_t i=0;i<a.particles().size();++i) {
        close((a.particles()[i].position-b.particles()[i].position).norm(),0,0,"Deterministic resumed position");
        close(a.particles()[i].internalEnergy,b.particles()[i].internalEnergy,0,"Deterministic resumed energy");
    }
    auto e=preset();writeExperiment(e,dir/"config.ini");auto parsed=readExperiment(dir/"config.ini");
    close(e.solver.smoothingLength,parsed.solver.smoothingLength,0,"Config roundtrip");
    {std::ofstream s(dir/"bad.ini");s<<"typo=3\n";}rejects([&]{readExperiment(dir/"bad.ini");});
    {std::ofstream s(dir/"bad.ini");s<<"max_dt=0.1\nmax_dt=1\n";}rejects([&]{readExperiment(dir/"bad.ini");});
    {std::ofstream s(dir/"bad.impact");s<<"IMPACT_CHECKPOINT 1\nSTATE\n0 0 2\n";}rejects([&]{readCheckpoint(dir/"bad.impact");});
    RunWriter writer(dir/"run");writer.snapshot(a);require(std::filesystem::exists(dir/"run/frames.vtk.series"),"VTK series created");
    rejects([&]{RunWriter again(dir/"run");});
}
void impactTest() {
    auto e=preset();e.scenario.targetParticles=160;e.scenario.separation=1.1;e.scenario.impactParameter=0;
    e.solver.smoothingLength=1.2*latticeSpacing(e.scenario);e.solver.softening=0.5*e.solver.smoothingLength;
    e.solver.gravity=GravityMode::Direct;
    Simulation sim(e.solver,makeScenario(e.scenario,e.solver));const auto initial=sim.diagnostics();
    while(sim.time()<60)sim.step(60-sim.time());
    const auto d=sim.diagnostics();require(d.thermal>initial.thermal*2,"Collision deposits thermal energy");
    require(std::abs(d.totalEnergy()-initial.totalEnergy())/(initial.kinetic+initial.thermal+std::abs(initial.potential))<0.02,"Low-resolution impact energy drift < 2%");
    require(d.momentum.norm()/(d.mass*3000)<1e-13,"Impact momentum conservation");
    for(const auto& p:sim.particles())require(p.position.finite()&&p.internalEnergy>=0,"Finite collision state");
    std::cout<<"      coarse impact normalized energy change = "<<(d.totalEnergy()-initial.totalEnergy())/(initial.kinetic+initial.thermal+std::abs(initial.potential))<<'\n';
}
void failureTest() {
    auto c=gasConfig();c.hydrodynamics=false;c.maxTimeStep=1;
    auto ps=cloud(1);ps[0].velocity={1e30,0,0};
    // Ballistic motion remains legal in N-body mode; use a hydro grid overflow
    // to verify the strong exception guarantee without manufacturing NaNs.
    c.hydrodynamics=true;c.smoothingLength=1;c.cfl=1;
    Simulation s(c,ps);const auto before=s.particles()[0];
    rejects([&]{s.step();});
    close(s.time(),0,0,"Failed step leaves time unchanged");
    close((s.particles()[0].position-before.position).norm(),0,0,"Failed step restores positions");
    close(s.particles()[0].internalEnergy,before.internalEnergy,0,"Failed step restores energy");
    rejects([&]{s.step(0);});
    auto duplicates=cloud(2);duplicates[1].id=duplicates[0].id;
    rejects([&]{Simulation bad(gasConfig(),duplicates);});
}
}
int main() {
    const std::vector<std::pair<std::string,std::function<void()>>> tests={
        {"Cubic-spline normalization and gradient",kernelTest},{"Equations of state",eosTest},
        {"Direct and tree gravity",gravityTest},{"SPH density and conservation",sphTest},
        {"Shock viscosity",viscosityTest},{"Circular binary orbit",orbitTest},
        {"Second-order timestep convergence",convergenceTest},{"Reproducible I/O and validation",ioTest},
        {"Basalt collision through contact",impactTest},{"Failure rollback and invalid inputs",failureTest}};
    int failures=0;
    for(const auto& [name,fn]:tests) {try{fn();std::cout<<"PASS  "<<name<<'\n';}
        catch(const std::exception& e){++failures;std::cerr<<"FAIL  "<<name<<": "<<e.what()<<'\n';}}
    return failures?1:0;
}
