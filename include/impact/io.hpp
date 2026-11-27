#pragma once
#include "impact/scenario.hpp"
#include <filesystem>
#include <iosfwd>
#include <string>

namespace impact {
Experiment readExperiment(const std::filesystem::path& path);
void writeExperiment(const Experiment& experiment,const std::filesystem::path& path);
void writeCsv(const Simulation& simulation,const std::filesystem::path& path);
void writeVtk(const Simulation& simulation,const std::filesystem::path& path);
void writeCheckpoint(const Simulation& simulation,const std::filesystem::path& path);
Simulation readCheckpoint(const std::filesystem::path& path);
void writeDiagnosticsHeader(std::ostream& stream);
void writeDiagnostics(std::ostream& stream,const Diagnostics& diagnostics);
// Creates a new run directory, refuses any existing nonempty directory.
class RunWriter {
public:
    RunWriter(std::filesystem::path directory,std::string format="both");
    void snapshot(const Simulation& simulation);
    const std::filesystem::path& directory() const { return directory_; }
private:
    std::filesystem::path directory_;
    std::string format_;
    std::vector<std::pair<std::string,double>> frames_;
};
}
