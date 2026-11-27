#include "impact/io.hpp"
#include <algorithm>
#include <fstream>
#include <charconv>
#include <iomanip>
#include <locale>
#include <map>
#include <sstream>
#include <stdexcept>

namespace impact {
namespace {
std::ofstream output(const std::filesystem::path& path) {
    std::ofstream s(path); s.imbue(std::locale::classic());
    if(!s) throw std::runtime_error("Cannot write "+path.string());
    s.exceptions(std::ios::badbit|std::ios::failbit); s<<std::setprecision(17); return s;
}
std::ifstream input(const std::filesystem::path& path) {
    std::ifstream s(path); s.imbue(std::locale::classic());
    if(!s) throw std::runtime_error("Cannot read "+path.string());
    return s;
}
std::string trim(const std::string& s) {
    const auto a=s.find_first_not_of(" \t\r\n");
    if(a==std::string::npos) return {};
    return s.substr(a,s.find_last_not_of(" \t\r\n")-a+1);
}
template<class T> void unsignedInteger(std::istream& stream,T& destination) {
    std::string token;
    if(!(stream>>token)) throw std::runtime_error("Missing checkpoint integer");
    const auto result=std::from_chars(token.data(),token.data()+token.size(),destination);
    if(result.ec!=std::errc{} || result.ptr!=token.data()+token.size())
        throw std::runtime_error("Invalid checkpoint integer: "+token);
}
double number(const std::string& s) {
    std::istringstream in(s); in.imbue(std::locale::classic()); double x;
    if(!(in>>x)||!std::isfinite(x)) throw std::invalid_argument("Invalid finite number: "+s);
    in>>std::ws; if(!in.eof()) throw std::invalid_argument("Trailing data in number: "+s); return x;
}
void solverOut(std::ostream& s,const SolverConfig& c) {
    s<<"hydrodynamics="<<(c.hydrodynamics?"true":"false")<<"\ngravity="<<gravityName(c.gravity)
     <<"\nG="<<c.G<<"\nh="<<c.smoothingLength<<"\nsoftening="<<c.softening
     <<"\ntheta="<<c.openingAngle<<"\ngamma="<<c.gamma<<"\nalpha="<<c.viscosityAlpha
     <<"\nbeta="<<c.viscosityBeta<<"\ncfl="<<c.cfl<<"\nacceleration_factor="<<c.accelerationFactor
     <<"\nmax_dt="<<c.maxTimeStep<<"\nmin_dt="<<c.minTimeStep
     <<"\nsolid_strength="<<(c.solidStrength?"true":"false")<<'\n';
}
bool solverKey(SolverConfig& c,const std::string& key,const std::string& value) {
    if(key=="hydrodynamics") {
        if(value!="true"&&value!="false") throw std::invalid_argument("hydrodynamics must be true or false");
        c.hydrodynamics=value=="true";
    } else if(key=="solid_strength") {
        if(value!="true"&&value!="false") throw std::invalid_argument("solid_strength must be true or false");
        c.solidStrength=value=="true";
    } else if(key=="gravity") c.gravity=parseGravity(value);
    else if(key=="G") c.G=number(value);
    else if(key=="h") c.smoothingLength=number(value);
    else if(key=="softening") c.softening=number(value);
    else if(key=="theta") c.openingAngle=number(value);
    else if(key=="gamma") c.gamma=number(value);
    else if(key=="alpha") c.viscosityAlpha=number(value);
    else if(key=="beta") c.viscosityBeta=number(value);
    else if(key=="cfl") c.cfl=number(value);
    else if(key=="acceleration_factor") c.accelerationFactor=number(value);
    else if(key=="max_dt") c.maxTimeStep=number(value);
    else if(key=="min_dt") c.minTimeStep=number(value);
    else return false;
    return true;
}
std::pair<std::string,std::string> keyValue(const std::string& line) {
    const auto eq=line.find('=');
    if(eq==std::string::npos) throw std::invalid_argument("Expected key=value: "+line);
    return {trim(line.substr(0,eq)),trim(line.substr(eq+1))};
}
BodyConfig readBody(const std::string& key,const std::string& value) {
    BodyConfig body;
    const auto id=key.substr(5);
    const auto result=std::from_chars(id.data(),id.data()+id.size(),body.id);
    if(result.ec!=std::errc{}||result.ptr!=id.data()+id.size())
        throw std::invalid_argument("Invalid object key: "+key);
    std::istringstream fields(value);
    fields.imbue(std::locale::classic());
    if(!(fields>>body.radius>>body.position.x>>body.position.y>>body.position.z
               >>body.velocity.x>>body.velocity.y>>body.velocity.z>>std::boolalpha>>body.pointMass))
        throw std::invalid_argument("Expected radius, XYZ position, XYZ velocity and point-mass flag for "+key);
    fields>>std::ws;
    if(!fields.eof()) throw std::invalid_argument("Trailing object data for "+key);
    return body;
}
}
Experiment readExperiment(const std::filesystem::path& path) {
    auto s=input(path); std::map<std::string,std::string> entries; std::string line;
    while(std::getline(s,line)) {
        line=trim(line.substr(0,line.find('#'))); if(line.empty()) continue;
        const auto [key,value]=keyValue(line);
        if(!entries.emplace(key,value).second) throw std::invalid_argument("Duplicate config key: "+key);
    }
    Experiment e=preset(entries.contains("scenario")?entries.at("scenario"):"impact");
    e.solver.solidStrength=false; // Legacy experiment files predate the solid model.
    // Body parameters first, then derive a resolution-dependent default h.
    for(const auto& [key,v]:entries) {
        if(key=="scenario") e.scenario.name=v;
        else if(key=="target_particles") {
            double n=number(v); if(n<32||n>2000000||n!=std::floor(n)) throw std::invalid_argument("Invalid target_particles");
            e.scenario.targetParticles=static_cast<std::size_t>(n);
        } else if(key=="target_radius") e.scenario.targetRadius=number(v);
        else if(key=="radius_ratio") e.scenario.radiusRatio=number(v);
        else if(key=="density") e.scenario.density=number(v);
        else if(key=="impact_speed") e.scenario.impactSpeed=number(v);
        else if(key=="impact_parameter") e.scenario.impactParameter=number(v);
        else if(key=="separation") e.scenario.separation=number(v);
        else if(key=="internal_energy") e.scenario.internalEnergy=number(v);
        else if(key=="material") e.scenario.material=parseMaterial(v);
        else if(key.starts_with("body.")) {
            if(e.scenario.bodies.size()==maxSceneBodies) throw std::invalid_argument("A scene supports up to 64 objects");
            e.scenario.bodies.push_back(readBody(key,v));
        }
        else { SolverConfig probe; if(!solverKey(probe,key,v)) throw std::invalid_argument("Unknown config key: "+key); }
    }
    std::sort(e.scenario.bodies.begin(),e.scenario.bodies.end(),[](const auto& a,const auto& b){return a.id<b.id;});
    e.scenario.validate();
    e.solver.smoothingLength=1.2*latticeSpacing(e.scenario);
    if(e.scenario.name!="orbit") e.solver.softening=0.5*e.solver.smoothingLength;
    for(const auto& [key,v]:entries) solverKey(e.solver,key,v);
    e.solver.validate(); return e;
}
void writeExperiment(const Experiment& e,const std::filesystem::path& path) {
    auto s=output(path); const auto& c=e.scenario;
    s<<"# Impact Lab "<<IMPACT_VERSION<<"; all quantities SI (m, kg, s, J/kg, Pa)\n"
     <<"scenario="<<c.name<<"\ntarget_particles="<<c.targetParticles<<"\ntarget_radius="<<c.targetRadius
     <<"\nradius_ratio="<<c.radiusRatio<<"\ndensity="<<c.density<<"\nimpact_speed="<<c.impactSpeed
     <<"\nimpact_parameter="<<c.impactParameter<<"\nseparation="<<c.separation
     <<"\ninternal_energy="<<c.internalEnergy<<"\nmaterial="<<materialName(c.material)<<'\n';
    solverOut(s,e.solver);
    if(!c.bodies.empty()) s<<"# Objects: radius, XYZ position, XYZ velocity, point mass\n";
    for(const auto& body:c.bodies)
        s<<"body."<<body.id<<'='<<body.radius<<' '<<body.position<<' '<<body.velocity
         <<' '<<std::boolalpha<<body.pointMass<<'\n';
    s.close();
}
void writeCsv(const Simulation& sim,const std::filesystem::path& path) {
    auto s=output(path);
    s<<"id,body,material,time_s,x_m,y_m,z_m,vx_m_s,vy_m_s,vz_m_s,mass_kg,density_kg_m3,pressure_Pa,u_J_kg,h_m,ax_m_s2,ay_m_s2,az_m_s2,potential_J_kg,sound_speed_m_s\n";
    for(const auto& p:sim.particles())
        s<<p.id<<','<<p.body<<','<<static_cast<int>(p.material)<<','<<sim.time()<<','
         <<p.position.x<<','<<p.position.y<<','<<p.position.z<<','<<p.velocity.x<<','<<p.velocity.y<<','<<p.velocity.z<<','
         <<p.mass<<','<<p.density<<','<<p.pressure<<','<<p.internalEnergy<<','<<sim.config().smoothingLength<<','
         <<p.acceleration.x<<','<<p.acceleration.y<<','<<p.acceleration.z<<','<<p.potential<<','<<p.soundSpeed<<'\n';
    s.close();
}
void writeVtk(const Simulation& sim,const std::filesystem::path& path) {
    auto s=output(path); const auto& ps=sim.particles(); const auto n=ps.size();
    s<<"# vtk DataFile Version 3.0\nImpact Lab SI units; t="<<sim.time()<<" s\nASCII\nDATASET POLYDATA\n"
     <<"FIELD FieldData 1\nTIME 1 1 double\n"<<sim.time()<<"\nPOINTS "<<n<<" double\n";
    for(const auto& p:ps) s<<p.position<<'\n';
    s<<"VERTICES "<<n<<' '<<n*2<<'\n'; for(std::size_t i=0;i<n;++i) s<<"1 "<<i<<'\n';
    s<<"POINT_DATA "<<n<<"\nVECTORS velocity_m_s double\n"; for(const auto& p:ps) s<<p.velocity<<'\n';
    s<<"VECTORS acceleration_m_s2 double\n"; for(const auto& p:ps) s<<p.acceleration<<'\n';
    auto scalar=[&](const char* name,auto getter) {
        s<<"SCALARS "<<name<<" double 1\nLOOKUP_TABLE default\n";
        for(const auto& p:ps) s<<getter(p)<<'\n';
    };
    scalar("particle_id",[](const Particle& p){return p.id;});
    scalar("body_id",[](const Particle& p){return p.body;});
    scalar("material_id",[](const Particle& p){return static_cast<int>(p.material);});
    scalar("mass_kg",[](const Particle& p){return p.mass;});
    scalar("density_kg_m3",[](const Particle& p){return p.density;});
    scalar("pressure_Pa",[](const Particle& p){return p.pressure;});
    scalar("internal_energy_J_kg",[](const Particle& p){return p.internalEnergy;});
    scalar("potential_J_kg",[](const Particle& p){return p.potential;});
    scalar("sound_speed_m_s",[](const Particle& p){return p.soundSpeed;});
    scalar("smoothing_length_m",[&](const Particle&){return sim.config().smoothingLength;});
    s.close();
}
void writeCheckpoint(const Simulation& sim,const std::filesystem::path& path) {
    const auto temporary=std::filesystem::path(path.string()+".tmp");
    { auto s=output(temporary); s<<"IMPACT_CHECKPOINT 2\n"; solverOut(s,sim.config());
      s<<"STATE\n"<<sim.time()<<' '<<sim.stepCount()<<' '<<sim.particles().size()<<'\n';
      for(const auto& p:sim.particles()) s<<p.id<<' '<<p.body<<' '<<static_cast<int>(p.material)<<' '
          <<p.mass<<' '<<p.internalEnergy<<' '<<p.position<<' '<<p.velocity<<' '
          <<p.stress.diagonal<<' '<<p.stress.offDiagonal<<'\n';
      s.close(); }
    // Replace via rename on POSIX; on Windows remove the previous checkpoint first.
#ifdef _WIN32
    std::filesystem::remove(path);
#endif
    std::filesystem::rename(temporary,path);
}
Simulation readCheckpoint(const std::filesystem::path& path) {
    auto s=input(path); std::string line;
    std::getline(s,line);
    const bool hasStress=line=="IMPACT_CHECKPOINT 2";
    if(!hasStress&&line!="IMPACT_CHECKPOINT 1") throw std::runtime_error("Unsupported checkpoint header/version");
    SolverConfig c; std::map<std::string,bool> seen;
    while(std::getline(s,line)&&line!="STATE") {
        const auto [key,v]=keyValue(line);
        if(!seen.emplace(key,true).second || !solverKey(c,key,v)) throw std::runtime_error("Invalid checkpoint setting: "+key);
    }
    if(line!="STATE"||seen.size()!=(hasStress?14u:13u)||seen.contains("solid_strength")!=hasStress)
        throw std::runtime_error("Incomplete checkpoint settings");
    double t; std::size_t step,n;
    if(!(s>>t)) throw std::runtime_error("Invalid checkpoint time");
    unsignedInteger(s,step);unsignedInteger(s,n);
    if(n==0||n>4000000) throw std::runtime_error("Invalid checkpoint particle count");
    std::vector<Particle> ps(n);
    for(auto& p:ps) {
        int material;
        unsignedInteger(s,p.id);unsignedInteger(s,p.body);
        if(!(s>>material>>p.mass>>p.internalEnergy>>p.position.x>>p.position.y>>p.position.z
            >>p.velocity.x>>p.velocity.y>>p.velocity.z)) throw std::runtime_error("Truncated checkpoint");
        if(material<0||material>1) throw std::runtime_error("Unknown checkpoint material");
        p.material=static_cast<Material>(material);
        if(hasStress) {
            auto& [a,b]=p.stress;
            if(!(s>>a.x>>a.y>>a.z>>b.x>>b.y>>b.z)) throw std::runtime_error("Truncated checkpoint stress");
        }
    }
    s>>std::ws; if(!s.eof()) throw std::runtime_error("Unexpected trailing checkpoint data");
    return Simulation(c,std::move(ps),t,step);
}
void writeDiagnosticsHeader(std::ostream& s) {
    s<<"step,time_s,dt_s,particles,mass_kg,kinetic_J,thermal_J,potential_J,total_J,px_kg_m_s,py_kg_m_s,pz_kg_m_s,Lx_kg_m2_s,Ly_kg_m2_s,Lz_kg_m2_s,com_x_m,com_y_m,com_z_m,min_density_kg_m3,max_density_kg_m3,max_speed_m_s,max_sound_speed_m_s,neighbor_pairs,rejected_steps\n";
}
void writeDiagnostics(std::ostream& s,const Diagnostics& d) {
    s<<std::setprecision(17)<<d.step<<','<<d.time<<','<<d.dt<<','<<d.particles<<','<<d.mass<<','
     <<d.kinetic<<','<<d.thermal<<','<<d.potential<<','<<d.totalEnergy()<<','
     <<d.momentum.x<<','<<d.momentum.y<<','<<d.momentum.z<<','<<d.angularMomentum.x<<','<<d.angularMomentum.y<<','<<d.angularMomentum.z<<','
     <<d.centerOfMass.x<<','<<d.centerOfMass.y<<','<<d.centerOfMass.z<<','<<d.minDensity<<','<<d.maxDensity<<','
     <<d.maxSpeed<<','<<d.maxSoundSpeed<<','<<d.neighborPairs<<','<<d.rejectedSteps<<'\n';
}
RunWriter::RunWriter(std::filesystem::path directory,std::string format):directory_(std::move(directory)),format_(std::move(format)) {
    if(format_!="csv"&&format_!="vtk"&&format_!="both") throw std::invalid_argument("Format must be csv, vtk or both");
    if(std::filesystem::exists(directory_) && (!std::filesystem::is_directory(directory_)||!std::filesystem::is_empty(directory_)))
        throw std::runtime_error("Output directory must be new or empty: "+directory_.string());
    std::filesystem::create_directories(directory_);
}
void RunWriter::snapshot(const Simulation& sim) {
    std::ostringstream name; name<<"frame_"<<std::setfill('0')<<std::setw(6)<<frames_.size();
    if(format_=="csv"||format_=="both") writeCsv(sim,directory_/(name.str()+".csv"));
    if(format_=="vtk"||format_=="both") writeVtk(sim,directory_/(name.str()+".vtk"));
    frames_.emplace_back(name.str()+".vtk",sim.time());
    if(format_!="csv") {
        auto s=output(directory_/"frames.vtk.series"); s<<"{\"file-series-version\": \"1.0\", \"files\": [\n";
        for(std::size_t i=0;i<frames_.size();++i) {
            s<<"  {\"name\": \""<<frames_[i].first<<"\", \"time\": "<<frames_[i].second<<'}';
            s<<(i+1<frames_.size()?",\n":"\n");
        }
        s<<"]}\n";
        s.close();
    }
    writeCheckpoint(sim,directory_/"latest.impact");
}
}
