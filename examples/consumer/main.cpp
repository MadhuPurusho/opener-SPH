#include <impact/io.hpp>
#include <iostream>

int main() {
    auto experiment=impact::preset("orbit");
    impact::Simulation simulation(experiment.solver,
        impact::makeScenario(experiment.scenario,experiment.solver));
    while(simulation.time()<100.0) simulation.step(100.0-simulation.time());
    std::cout<<simulation.particles().size()<<" particles at "<<simulation.time()<<" s\n";
    return simulation.time()==100.0?0:1;
}
