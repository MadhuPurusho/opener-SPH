#pragma once
#include "impact/io.hpp"
#include <QMainWindow>
#include <future>
#include <fstream>
#include <memory>
#include <optional>

class Viewport;
class QLabel;
class QPushButton;
class QComboBox;
class QSpinBox;
class QDoubleSpinBox;
class QTimer;
class EnergyPlot;

class Window final : public QMainWindow {
public:
    Window();
    ~Window() override;
    void loadConfig(const QString& path);
    void loadCheckpoint(const QString& path);
    void smokeTest(const QString& directory);
private:
    struct StepResult {std::unique_ptr<impact::Simulation> simulation;QString error;};
    std::unique_ptr<impact::Simulation> simulation_;
    std::future<StepResult> future_;
    impact::Experiment experiment_;
    impact::Diagnostics initial_;
    std::optional<std::uint64_t> selectedId_;
    std::filesystem::path checkpointSource_;
    bool running_=false;
    std::unique_ptr<impact::RunWriter> recording_;
    std::ofstream recordDiagnostics_;
    std::size_t lastRecordedStep_=0,lastSnapshotStep_=0;
    Viewport* viewport_{};
    EnergyPlot* plot_{};
    QTimer* timer_{};
    QComboBox *scenario_{},*material_{},*gravity_{},*color_{};
    QSpinBox* count_{};
    QDoubleSpinBox *radius_{},*ratio_{},*speed_{},*offset_{},*dt_{},*cfl_{};
    QLabel *state_{},*subtitle_{},*time_{},*steps_{},*particles_{},*energy_{},*pressure_{},*solverInfo_{},*selection_{},*status_{};
    QPushButton *play_{},*step_{},*record_{};
    void setupUi();
    void setFields(const impact::Experiment& e);
    void rebuild();
    void reset();
    void startStep();
    void harvest(bool wait=false);
    void tick();
    void refresh(bool reset=false);
    void setRunning(bool running);
    void exportSnapshot();
    void toggleRecording();
    void beginRecording(const std::filesystem::path& directory);
    void stopRecording();
    void showError(const QString& text);
    void saveConfig();
};
