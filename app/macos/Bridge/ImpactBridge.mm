#include "ImpactBridge.h"
#include "impact/io.hpp"

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <locale>
#include <memory>
#include <optional>
#include <stdexcept>
#include <system_error>
#include <unistd.h>
#include <utility>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr std::size_t snapshotInterval = 20;

struct Recording {
    explicit Recording(const fs::path& directory) : writer(directory) {}

    impact::RunWriter writer;
    std::ofstream diagnostics;
    std::size_t lastSnapshotStep{};
};

const char* presetName(uint32_t preset) {
    switch (preset) {
    case 0: return "impact";
    case 1: return "grazing";
    case 2: return "orbit";
    case 3: return "accretion";
    default: throw std::invalid_argument("Unknown experiment preset");
    }
}

impact::Material materialFromCode(uint32_t material) {
    switch (material) {
    case 0: return impact::Material::Basalt;
    case 1: return impact::Material::IdealGas;
    default: throw std::invalid_argument("Unknown material");
    }
}

uint32_t materialCode(impact::Material material) {
    return material == impact::Material::Basalt ? 0 : 1;
}

impact::GravityMode gravityFromCode(uint32_t gravity) {
    switch (gravity) {
    case 0: return impact::GravityMode::Tree;
    case 1: return impact::GravityMode::Direct;
    case 2: return impact::GravityMode::None;
    default: throw std::invalid_argument("Unknown gravity mode");
    }
}

uint32_t gravityCode(impact::GravityMode gravity) {
    if (gravity == impact::GravityMode::Tree) return 0;
    if (gravity == impact::GravityMode::Direct) return 1;
    return 2;
}

ImpactExperimentSettings settingsFromExperiment(const impact::Experiment& experiment) {
    const auto& scenario = experiment.scenario;
    const auto& solver = experiment.solver;
    return {
        .preset = scenario.name == "accretion" ? 3u : scenario.name == "orbit" ? 2u : scenario.name == "grazing" ? 1u : 0u,
        .material = materialCode(scenario.material),
        .gravity = gravityCode(solver.gravity),
        .hydrodynamics = solver.hydrodynamics,
        .solidStrength = solver.solidStrength,
        .targetParticles = scenario.targetParticles,
        .targetRadius = scenario.targetRadius,
        .radiusRatio = scenario.radiusRatio,
        .density = scenario.density,
        .impactSpeed = scenario.impactSpeed,
        .impactParameter = scenario.impactParameter,
        .separation = scenario.separation,
        .internalEnergy = scenario.internalEnergy,
        .gravitationalConstant = solver.G,
        .smoothingLength = solver.smoothingLength,
        .softening = solver.softening,
        .openingAngle = solver.openingAngle,
        .gamma = solver.gamma,
        .viscosityAlpha = solver.viscosityAlpha,
        .viscosityBeta = solver.viscosityBeta,
        .cfl = solver.cfl,
        .accelerationFactor = solver.accelerationFactor,
        .maxTimeStep = solver.maxTimeStep,
        .minTimeStep = solver.minTimeStep,
    };
}

impact::Experiment experimentFromSettings(const ImpactExperimentSettings& settings) {
    impact::Experiment experiment;
    auto& scenario = experiment.scenario;
    scenario.name = presetName(settings.preset);
    scenario.material = materialFromCode(settings.material);
    scenario.targetParticles = settings.targetParticles;
    scenario.targetRadius = settings.targetRadius;
    scenario.radiusRatio = settings.radiusRatio;
    scenario.density = settings.density;
    scenario.impactSpeed = settings.impactSpeed;
    scenario.impactParameter = settings.impactParameter;
    scenario.separation = settings.separation;
    scenario.internalEnergy = settings.internalEnergy;

    auto& solver = experiment.solver;
    solver.gravity = gravityFromCode(settings.gravity);
    solver.hydrodynamics = settings.hydrodynamics;
    solver.solidStrength = settings.solidStrength;
    solver.G = settings.gravitationalConstant;
    solver.smoothingLength = settings.smoothingLength;
    solver.softening = settings.softening;
    solver.openingAngle = settings.openingAngle;
    solver.gamma = settings.gamma;
    solver.viscosityAlpha = settings.viscosityAlpha;
    solver.viscosityBeta = settings.viscosityBeta;
    solver.cfl = settings.cfl;
    solver.accelerationFactor = settings.accelerationFactor;
    solver.maxTimeStep = settings.maxTimeStep;
    solver.minTimeStep = settings.minTimeStep;
    return experiment;
}

impact::Simulation makeSimulation(const impact::Experiment& experiment) {
    return impact::Simulation(experiment.solver, impact::makeScenario(experiment.scenario, experiment.solver));
}

ImpactSceneBody bridgeBody(const impact::BodyConfig& body) {
    return {body.id, body.pointMass, body.radius, body.position.x, body.position.y, body.position.z,
            body.velocity.x, body.velocity.y, body.velocity.z};
}

fs::path filePath(const char* path) {
    if (!path || !*path) throw std::invalid_argument("Choose a file or folder");
    return fs::path(path);
}

class TemporaryExport {
public:
    explicit TemporaryExport(const fs::path& destination) {
        const auto parent = destination.has_parent_path() ? destination.parent_path() : fs::path(".");
        auto pattern = (parent / ".impact-export-XXXXXX").string();
        if (!mkdtemp(pattern.data())) {
            const auto code = std::error_code(errno, std::generic_category());
            throw fs::filesystem_error("Cannot prepare export", destination, code);
        }
        directory_ = std::move(pattern);
    }

    ~TemporaryExport() {
        std::error_code error;
        fs::remove_all(directory_, error);
    }

    fs::path file() const { return directory_ / "export"; }

private:
    fs::path directory_;
};

template <class Writer>
void writeAtomically(const fs::path& destination, Writer write) {
    const TemporaryExport temporary(destination);
    const auto file = temporary.file();
    write(file);
    fs::rename(file, destination);
}

template <class Result, class Operation>
Result translateExceptions(ImpactBridgeError* error, Operation operation) noexcept {
    if (error) error->message[0] = '\0';
    try {
        return operation();
    } catch (const std::exception& failure) {
        if (error) std::snprintf(error->message, sizeof(error->message), "%s", failure.what());
    } catch (...) {
        if (error) std::snprintf(error->message, sizeof(error->message), "Unexpected simulation error");
    }
    return Result{};
}

template <class Operation>
bool perform(ImpactBridgeError* error, Operation operation) noexcept {
    return translateExceptions<bool>(error, [&] {
        operation();
        return true;
    });
}

template <class Engine>
Engine& requireEngine(Engine* engine) {
    if (!engine) throw std::invalid_argument("No simulation is available");
    return *engine;
}

} // namespace

struct ImpactEngine {
    impact::Experiment experiment = impact::preset();
    impact::Simulation simulation = makeSimulation(experiment);
    impact::Diagnostics baseline = simulation.diagnostics();
    std::optional<impact::Simulation> loadedCheckpoint;
    std::unique_ptr<Recording> recording;

    void replaceWithExperiment(impact::Experiment next) {
        auto replacement = makeSimulation(next);
        const auto initial = replacement.diagnostics();
        finishRecording();
        experiment = std::move(next);
        loadedCheckpoint.reset();
        simulation = std::move(replacement);
        baseline = initial;
    }

    void replaceWithCheckpoint(impact::Simulation replacement) {
        auto resetState = replacement;
        const auto initial = replacement.diagnostics();
        finishRecording();
        loadedCheckpoint = std::move(resetState);
        simulation = std::move(replacement);
        baseline = initial;
    }

    void reset() {
        auto replacement = loadedCheckpoint ? *loadedCheckpoint : makeSimulation(experiment);
        const auto initial = replacement.diagnostics();
        finishRecording();
        simulation = std::move(replacement);
        baseline = initial;
    }

    void startRecording(const fs::path& directory) {
        if (recording) throw std::logic_error("A recording is already active");
        if (!fs::create_directory(directory)) {
            throw std::runtime_error("Choose a new recording folder");
        }
        auto next = std::make_unique<Recording>(directory);
        next->writer.snapshot(simulation);
        impact::writeCheckpoint(simulation, directory / "initial.impact");
        if (!loadedCheckpoint) impact::writeExperiment(experiment, directory / "resolved.ini");

        next->diagnostics.imbue(std::locale::classic());
        next->diagnostics.exceptions(std::ios::badbit | std::ios::failbit);
        next->diagnostics.open(directory / "diagnostics.csv");
        impact::writeDiagnosticsHeader(next->diagnostics);
        impact::writeDiagnostics(next->diagnostics, simulation.diagnostics());
        next->diagnostics.flush();
        next->lastSnapshotStep = simulation.stepCount();
        recording = std::move(next);
    }

    void finishRecording() {
        if (!recording) return;
        auto finished = std::move(recording);
        if (simulation.stepCount() != finished->lastSnapshotStep) {
            finished->writer.snapshot(simulation);
        }
        finished->diagnostics.close();
    }

    void step() {
        simulation.step();
        if (!recording) return;
        try {
            impact::writeDiagnostics(recording->diagnostics, simulation.diagnostics());
            recording->diagnostics.flush();
            if (simulation.stepCount() - recording->lastSnapshotStep >= snapshotInterval) {
                recording->writer.snapshot(simulation);
                recording->lastSnapshotStep = simulation.stepCount();
            }
        } catch (const std::exception& error) {
            recording.reset();
            throw std::runtime_error("The simulation advanced, but recording stopped: " + std::string(error.what()));
        } catch (...) {
            recording.reset();
            throw std::runtime_error("The simulation advanced, but recording stopped after an unexpected error");
        }
    }
};

const char* impact_error_message(const ImpactBridgeError* error) {
    return error ? error->message : "";
}

ImpactEngine* impact_engine_create(ImpactBridgeError* error) {
    return translateExceptions<ImpactEngine*>(error, [] { return new ImpactEngine; });
}

void impact_engine_destroy(ImpactEngine* engine) {
    if (!engine) return;
    perform(nullptr, [&] { engine->finishRecording(); });
    delete engine;
}

bool impact_experiment_preset(uint32_t preset, ImpactExperimentSettings* settings, ImpactBridgeError* error) {
    return perform(error, [&] {
        if (!settings) throw std::invalid_argument("Missing experiment settings");
        *settings = settingsFromExperiment(impact::preset(presetName(preset)));
    });
}

bool impact_engine_build(ImpactEngine* engine, ImpactExperimentSettings settings, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).replaceWithExperiment(experimentFromSettings(settings)); });
}

bool impact_engine_build_scene(ImpactEngine* engine, ImpactExperimentSettings settings,
                               const ImpactSceneBody* bodies, size_t count, ImpactBridgeError* error) {
    return perform(error, [&] {
        if (!bodies || count == 0 || count > impact::maxSceneBodies)
            throw std::invalid_argument("A scene requires between 1 and 64 objects");
        auto next = experimentFromSettings(settings);
        for (std::size_t i = 0; i < count; ++i) {
            const auto& b = bodies[i];
            next.scenario.bodies.push_back({b.id, b.radius, {b.x, b.y, b.z}, {b.vx, b.vy, b.vz}, b.pointMass});
        }
        std::sort(next.scenario.bodies.begin(), next.scenario.bodies.end(),
                  [](const auto& a, const auto& b) { return a.id < b.id; });
        requireEngine(engine).replaceWithExperiment(std::move(next));
    });
}

bool impact_experiment_preset_bodies(ImpactExperimentSettings settings, ImpactSceneBody* bodies) {
    return perform(nullptr, [&] {
        if (!bodies) throw std::invalid_argument("Missing object buffer");
        const auto experiment = experimentFromSettings(settings);
        const auto initial = impact::initialBodies(experiment.scenario, experiment.solver);
        std::transform(initial.begin(), initial.end(), bodies, bridgeBody);
    });
}

size_t impact_engine_scene_body_count(const ImpactEngine* engine) {
    return engine && !engine->loadedCheckpoint ? engine->experiment.scenario.bodies.size() : 0;
}

size_t impact_engine_copy_scene_bodies(const ImpactEngine* engine, ImpactSceneBody* bodies, size_t capacity) {
    const auto count = std::min(impact_engine_scene_body_count(engine), capacity);
    if (!bodies || count == 0) return 0;
    const auto& source = engine->experiment.scenario.bodies;
    std::transform(source.begin(), source.begin() + count, bodies, bridgeBody);
    return count;
}

bool impact_engine_open_experiment(ImpactEngine* engine, const char* path, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).replaceWithExperiment(impact::readExperiment(filePath(path))); });
}

bool impact_engine_open_checkpoint(ImpactEngine* engine, const char* path, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).replaceWithCheckpoint(impact::readCheckpoint(filePath(path))); });
}

bool impact_engine_reset(ImpactEngine* engine, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).reset(); });
}

bool impact_engine_step(ImpactEngine* engine, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).step(); });
}

bool impact_engine_has_experiment(const ImpactEngine* engine) {
    return engine && !engine->loadedCheckpoint;
}

ImpactExperimentSettings impact_engine_settings(const ImpactEngine* engine) {
    return engine ? settingsFromExperiment(engine->experiment) : ImpactExperimentSettings{};
}

bool impact_engine_read_frame(const ImpactEngine* engine, ImpactFrameInfo* frame, ImpactBridgeError* error) {
    return perform(error, [&] {
        if (!frame) throw std::invalid_argument("Missing frame destination");
        const auto& state = requireEngine(engine);
        const auto& simulation = state.simulation;
        const auto current = simulation.diagnostics();
        const auto& initial = state.baseline;
        const auto& solver = simulation.config();
        const double energyScale = std::max(initial.kinetic + initial.thermal + std::abs(initial.potential), 1e-300);
        double maxPressure = 0;
        for (const auto& particle : simulation.particles()) {
            maxPressure = std::max(maxPressure, particle.pressure);
        }
        *frame = {
            .particleCount = current.particles,
            .step = current.step,
            .neighborPairs = current.neighborPairs,
            .rejectedSteps = current.rejectedSteps,
            .time = current.time,
            .dt = current.dt,
            .mass = current.mass,
            .kinetic = current.kinetic,
            .thermal = current.thermal,
            .potential = current.potential,
            .totalEnergy = current.totalEnergy(),
            .energyChange = (current.totalEnergy() - initial.totalEnergy()) / energyScale,
            .minDensity = current.minDensity,
            .maxDensity = current.maxDensity,
            .maxPressure = maxPressure,
            .maxSpeed = current.maxSpeed,
            .maxSoundSpeed = current.maxSoundSpeed,
            .smoothingLength = solver.smoothingLength,
            .softening = solver.softening,
            .openingAngle = solver.openingAngle,
            .viscosityAlpha = solver.viscosityAlpha,
            .viscosityBeta = solver.viscosityBeta,
            .gravity = gravityCode(solver.gravity),
            .hydrodynamics = solver.hydrodynamics,
            .solidStrength = solver.hydrodynamics && solver.solidStrength,
        };
    });
}

size_t impact_engine_copy_particles(const ImpactEngine* engine, ImpactRenderParticle* particles, size_t capacity) {
    if (!engine || !particles) return 0;
    const auto& source = engine->simulation.particles();
    const auto count = std::min(capacity, source.size());
    std::transform(source.begin(), source.begin() + count, particles, [](const impact::Particle& particle) {
        return ImpactRenderParticle{
            .id = particle.id,
            .body = particle.body,
            .material = materialCode(particle.material),
            .x = particle.position.x,
            .y = particle.position.y,
            .z = particle.position.z,
            .velocityX = particle.velocity.x,
            .velocityY = particle.velocity.y,
            .velocityZ = particle.velocity.z,
            .mass = particle.mass,
            .density = particle.density,
            .internalEnergy = particle.internalEnergy,
            .speed = particle.velocity.norm(),
            .pressure = particle.pressure,
            .soundSpeed = particle.soundSpeed,
        };
    });
    return count;
}

bool impact_engine_save_experiment(const ImpactEngine* engine, const char* path, ImpactBridgeError* error) {
    return perform(error, [&] {
        const auto& state = requireEngine(engine);
        if (!impact_engine_has_experiment(engine)) {
            throw std::logic_error("Export a checkpoint to preserve the active simulation state");
        }
        writeAtomically(filePath(path), [&](const fs::path& temporary) { impact::writeExperiment(state.experiment, temporary); });
    });
}

bool impact_engine_export_snapshot(const ImpactEngine* engine, const char* path, uint32_t format, ImpactBridgeError* error) {
    return perform(error, [&] {
        const auto& simulation = requireEngine(engine).simulation;
        const auto destination = filePath(path);
        switch (format) {
        case 0:
            writeAtomically(destination, [&](const fs::path& temporary) { impact::writeCheckpoint(simulation, temporary); });
            break;
        case 1:
            writeAtomically(destination, [&](const fs::path& temporary) { impact::writeCsv(simulation, temporary); });
            break;
        case 2:
            writeAtomically(destination, [&](const fs::path& temporary) { impact::writeVtk(simulation, temporary); });
            break;
        default:
            throw std::invalid_argument("Unknown export format");
        }
    });
}

bool impact_engine_start_recording(ImpactEngine* engine, const char* directory, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).startRecording(filePath(directory)); });
}

bool impact_engine_stop_recording(ImpactEngine* engine, ImpactBridgeError* error) {
    return perform(error, [&] { requireEngine(engine).finishRecording(); });
}

bool impact_engine_is_recording(const ImpactEngine* engine) {
    return engine && engine->recording != nullptr;
}
