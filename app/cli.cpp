#include "impact/io.hpp"
#include <algorithm>
#include <chrono>
#include <csignal>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <memory>
#include <sstream>
#include <stdexcept>

namespace {
volatile std::sig_atomic_t interrupted=0;
void stop(int) { interrupted=1; }
void help() {
    std::cout<<R"(Impact Lab — research-oriented SPH and N-body experiments (SI units)

Usage: impact-cli [options]
  --config FILE          Load a key=value experiment file
  --scenario NAME        impact | grazing | orbit | accretion (default: impact)
  --particles N          Approximate target-body particle count
  --gravity MODE         direct | tree | none
  --material NAME        basalt | gas
  --speed M/S            Relative encounter speed [m/s]
  --impact-parameter B   Initial transverse offset / sum of radii [0,1]
  --max-dt SECONDS       Maximum integration timestep
  --until SECONDS        Absolute simulation stop time (clipped exactly)
  --steps N              Additional step limit (default: 200 without --until)
  --snapshot-every N     Snapshot interval in steps (default: 20)
  --format FORMAT       both | vtk | csv (default: both)
  --out DIRECTORY       New/empty output directory (default: runs/experiment)
  --resume FILE          Resume a .impact checkpoint; physics overrides forbidden
  --help                Show this help
  --version             Show version

Outputs: resolved.ini, initial.impact, latest.impact, diagnostics.csv,
         frame_*.csv/vtk, frames.vtk.series, run.txt, status.txt.
SIGINT stops after the current step and writes a final checkpoint.
)";
}
double numeric(const std::string& s) {
    std::size_t used=0; double x=std::stod(s,&used);
    if(used!=s.size()||!std::isfinite(x)) throw std::invalid_argument("Invalid number: "+s); return x;
}
std::size_t count(const std::string& s) {
    const double n=numeric(s);
    if(n<1 || n>1e9 || n!=std::floor(n)) throw std::invalid_argument("Expected integer in [1, 1000000000]: "+s);
    return static_cast<std::size_t>(n);
}
}
int main(int argc,char** argv) {
    using namespace impact;
    try {
        std::map<std::string,std::string> options;
        for(int i=1;i<argc;++i) {
            const std::string k=argv[i];
            if(k=="--help"||k=="-h") {help();return 0;}
            if(k=="--version") {std::cout<<"Impact Lab "<<IMPACT_VERSION<<'\n';return 0;}
            if(k!="--config"&&k!="--scenario"&&k!="--particles"&&k!="--gravity"&&k!="--material"&&
               k!="--speed"&&k!="--impact-parameter"&&k!="--max-dt"&&k!="--until"&&k!="--steps"&&
               k!="--snapshot-every"&&k!="--format"&&k!="--out"&&k!="--resume")
                throw std::invalid_argument("Unknown option: "+k);
            if(i+1==argc) throw std::invalid_argument("Missing value for "+k);
            if(!options.emplace(k,argv[++i]).second) throw std::invalid_argument("Duplicate option: "+k);
        }
        const auto get=[&](const std::string& k,const std::string& fallback){return options.contains(k)?options.at(k):fallback;};
        const auto steps=options.contains("--steps")?count(options.at("--steps")):
            (options.contains("--until")?std::numeric_limits<std::size_t>::max():std::size_t{200});
        const auto every=count(get("--snapshot-every","20"));
        const double until=options.contains("--until")?numeric(options.at("--until")):std::numeric_limits<double>::infinity();
        Experiment experiment;
        std::unique_ptr<Simulation> sim;
        if(options.contains("--resume")) {
            for(const auto* k:{"--config","--scenario","--particles","--gravity","--material","--speed","--impact-parameter","--max-dt"})
                if(options.contains(k)) throw std::invalid_argument(std::string("Cannot combine --resume with ")+k);
            sim=std::make_unique<Simulation>(readCheckpoint(options.at("--resume")));
        } else {
            if(options.contains("--config")&&options.contains("--scenario"))
                throw std::invalid_argument("Choose --config or --scenario; set scenario in the config file");
            experiment=options.contains("--config")?readExperiment(options.at("--config")):preset(get("--scenario","impact"));
            if(!experiment.scenario.bodies.empty() && (options.contains("--speed")||options.contains("--impact-parameter")))
                throw std::invalid_argument("Edit object velocities and positions in the scene file; --speed and --impact-parameter apply to presets");
            if(options.contains("--particles")) {
                experiment.scenario.targetParticles=count(options.at("--particles"));
                experiment.solver.smoothingLength=1.2*latticeSpacing(experiment.scenario);
                if(experiment.scenario.name!="orbit") experiment.solver.softening=0.5*experiment.solver.smoothingLength;
            }
            if(options.contains("--gravity")) experiment.solver.gravity=parseGravity(options.at("--gravity"));
            if(options.contains("--material")) experiment.scenario.material=parseMaterial(options.at("--material"));
            if(options.contains("--speed")) experiment.scenario.impactSpeed=numeric(options.at("--speed"));
            if(options.contains("--impact-parameter")) experiment.scenario.impactParameter=numeric(options.at("--impact-parameter"));
            if(options.contains("--max-dt")) experiment.solver.maxTimeStep=numeric(options.at("--max-dt"));
            sim=std::make_unique<Simulation>(experiment.solver,makeScenario(experiment.scenario,experiment.solver));
        }
        if(!(until>sim->time())) throw std::invalid_argument("--until must exceed the initial/checkpoint time");
        RunWriter writer(get("--out","runs/experiment"),get("--format","both"));
        const auto dir=writer.directory();
        if(!options.contains("--resume")) writeExperiment(experiment,dir/"resolved.ini");
        writeCheckpoint(*sim,dir/"initial.impact");
        auto stream=[&](const char* file) {
            std::ofstream f(dir/file); if(!f) throw std::runtime_error(std::string("Cannot write ")+file);
            f.exceptions(std::ios::badbit|std::ios::failbit); return f;
        };
        {auto run=stream("run.txt"); run<<"Impact Lab "<<IMPACT_VERSION<<"\nUnits: SI\n";
            for(const auto& [k,v]:options) run<<k<<'='<<v<<'\n';
            run<<"compiler="<<
#ifdef __clang__
                "Clang "<<__clang_version__
#elif defined(__GNUC__)
                "GCC "<<__VERSION__
#else
                "C++20 compiler"
#endif
                <<"\ninitial_particles="<<sim->particles().size()<<"\ninitial_step="<<sim->stepCount()<<'\n';}
        auto diagnostics=stream("diagnostics.csv");
        writeDiagnosticsHeader(diagnostics); writeDiagnostics(diagnostics,sim->diagnostics());
        writer.snapshot(*sim);
        const auto initial=sim->diagnostics();
        std::signal(SIGINT,stop); std::signal(SIGTERM,stop);
        const auto start=std::chrono::steady_clock::now(); std::size_t performed=0,lastSnapshot=sim->stepCount();
        std::cout<<"Impact Lab "<<IMPACT_VERSION<<" | "<<sim->particles().size()<<" particles | "
                 <<gravityName(sim->config().gravity)<<" gravity\nOutput: "<<std::filesystem::absolute(dir)<<'\n';
        try {
            while(performed<steps && sim->time()<until && !interrupted) {
                sim->step(until-sim->time()); ++performed;
                writeDiagnostics(diagnostics,sim->diagnostics());
                if(performed%every==0) {
                    writer.snapshot(*sim); diagnostics.flush(); lastSnapshot=sim->stepCount();
                    std::cout<<"step "<<sim->stepCount()<<"  t="<<std::fixed<<std::setprecision(4)<<sim->time()
                             <<" s  dt="<<sim->diagnostics().dt<<" s\n";
                }
            }
        } catch(const std::exception& error) {
            writeCheckpoint(*sim,dir/"latest.impact");
            auto status=stream("status.txt"); status<<"failed\n"<<error.what()<<'\n'; throw;
        }
        if(lastSnapshot!=sim->stepCount()) writer.snapshot(*sim);
        auto status=stream("status.txt"); status<<(interrupted?"interrupted":"completed")<<'\n';
        const auto d=sim->diagnostics();
        const double scale=std::max({std::abs(initial.kinetic)+std::abs(initial.thermal)+std::abs(initial.potential),1e-300});
        const double seconds=std::chrono::duration<double>(std::chrono::steady_clock::now()-start).count();
        std::cout<<(interrupted?"Interrupted":"Completed")<<": "<<performed<<" steps, t="<<d.time
                 <<" s, "<<seconds<<" wall seconds\nNormalized energy change: "<<std::scientific
                 <<(d.totalEnergy()-initial.totalEnergy())/scale<<"\n";
        return interrupted?130:0;
    } catch(const std::exception& error) {std::cerr<<"impact-cli: "<<error.what()<<'\n';return 1;}
}
