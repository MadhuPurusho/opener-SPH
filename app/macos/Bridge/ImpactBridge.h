#ifndef IMPACT_BRIDGE_H
#define IMPACT_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ImpactEngine ImpactEngine;

typedef struct ImpactBridgeError {
    char message[1024];
} ImpactBridgeError;

typedef struct ImpactExperimentSettings {
    uint32_t preset;   // 0 impact, 1 grazing, 2 orbit, 3 accretion
    uint32_t material; // 0 basalt, 1 ideal gas
    uint32_t gravity;  // 0 tree, 1 direct, 2 off
    bool hydrodynamics;
    bool solidStrength;
    uint64_t targetParticles;
    double targetRadius;
    double radiusRatio;
    double density;
    double impactSpeed;
    double impactParameter;
    double separation;
    double internalEnergy;
    double gravitationalConstant;
    double smoothingLength;
    double softening;
    double openingAngle;
    double gamma;
    double viscosityAlpha;
    double viscosityBeta;
    double cfl;
    double accelerationFactor;
    double maxTimeStep;
    double minTimeStep;
} ImpactExperimentSettings;

typedef struct ImpactSceneBody {
    uint32_t id;
    bool pointMass;
    double radius;
    double x, y, z;
    double vx, vy, vz;
} ImpactSceneBody;

typedef struct ImpactRenderParticle {
    uint64_t id;
    uint32_t body;
    uint32_t material;
    double x;
    double y;
    double z;
    double velocityX;
    double velocityY;
    double velocityZ;
    double mass;
    double density;
    double internalEnergy;
    double speed;
    double pressure;
    double soundSpeed;
} ImpactRenderParticle;

typedef struct ImpactFrameInfo {
    size_t particleCount;
    uint64_t step;
    uint64_t neighborPairs;
    uint64_t rejectedSteps;
    double time;
    double dt;
    double mass;
    double kinetic;
    double thermal;
    double potential;
    double totalEnergy;
    double energyChange;
    double minDensity;
    double maxDensity;
    double maxPressure;
    double maxSpeed;
    double maxSoundSpeed;
    double smoothingLength;
    double softening;
    double openingAngle;
    double viscosityAlpha;
    double viscosityBeta;
    uint32_t gravity;
    bool hydrodynamics;
    bool solidStrength;
} ImpactFrameInfo;

// Every engine operation must run serially on the caller's worker.
// Settings, samples, and diagnostics use SI units.
const char *impact_error_message(const ImpactBridgeError *error);
ImpactEngine *impact_engine_create(ImpactBridgeError *error);
void impact_engine_destroy(ImpactEngine *engine);

bool impact_experiment_preset(uint32_t preset, ImpactExperimentSettings *settings, ImpactBridgeError *error);
bool impact_engine_build(ImpactEngine *engine, ImpactExperimentSettings settings, ImpactBridgeError *error);
bool impact_engine_build_scene(ImpactEngine *engine, ImpactExperimentSettings settings,
                               const ImpactSceneBody *bodies, size_t count, ImpactBridgeError *error);
// A named preset always has two objects. Writes exactly two entries on success.
bool impact_experiment_preset_bodies(ImpactExperimentSettings settings, ImpactSceneBody *bodies);
size_t impact_engine_scene_body_count(const ImpactEngine *engine);
size_t impact_engine_copy_scene_bodies(const ImpactEngine *engine, ImpactSceneBody *bodies, size_t capacity);
bool impact_engine_open_experiment(ImpactEngine *engine, const char *path, ImpactBridgeError *error);
bool impact_engine_open_checkpoint(ImpactEngine *engine, const char *path, ImpactBridgeError *error);
bool impact_engine_reset(ImpactEngine *engine, ImpactBridgeError *error);
bool impact_engine_step(ImpactEngine *engine, ImpactBridgeError *error);

bool impact_engine_has_experiment(const ImpactEngine *engine);
// A checkpoint retains the last experiment settings for the editor. Read active solver values from its frame.
ImpactExperimentSettings impact_engine_settings(const ImpactEngine *engine);
bool impact_engine_read_frame(const ImpactEngine *engine, ImpactFrameInfo *frame, ImpactBridgeError *error);
// Copy up to capacity particles from the current frame. Read info and copy without an intervening mutation.
size_t impact_engine_copy_particles(const ImpactEngine *engine, ImpactRenderParticle *particles, size_t capacity);

bool impact_engine_save_experiment(const ImpactEngine *engine, const char *path, ImpactBridgeError *error);
// Export format is 0 checkpoint, 1 CSV, or 2 VTK.
bool impact_engine_export_snapshot(const ImpactEngine *engine, const char *path, uint32_t format, ImpactBridgeError *error);
bool impact_engine_start_recording(ImpactEngine *engine, const char *directory, ImpactBridgeError *error);
bool impact_engine_stop_recording(ImpactEngine *engine, ImpactBridgeError *error);
bool impact_engine_is_recording(const ImpactEngine *engine);

#ifdef __cplusplus
}
#endif

#endif
