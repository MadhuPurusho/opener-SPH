#include "window.hpp"
#include "viewport.hpp"
#include <QApplication>
#include <QCheckBox>
#include <QComboBox>
#include <QDateTime>
#include <QDoubleSpinBox>
#include <QFileDialog>
#include <QFormLayout>
#include <QFrame>
#include <QHBoxLayout>
#include <QLabel>
#include <QMenuBar>
#include <QMessageBox>
#include <QPainter>
#include <QPainterPath>
#include <QPushButton>
#include <QScrollArea>
#include <QShortcut>
#include <QSlider>
#include <QSpinBox>
#include <QStatusBar>
#include <QTimer>
#include <QVBoxLayout>
#include <algorithm>
#include <chrono>
#include <cmath>

using namespace impact;
namespace {
QLabel* label(const QString& text,const QString& object={}) {
    auto* l=new QLabel(text);if(!object.isEmpty())l->setObjectName(object);return l;
}
QDoubleSpinBox* spin(double low,double high,double value,int decimals,const QString& suffix={}) {
    auto* s=new QDoubleSpinBox;s->setRange(low,high);s->setDecimals(decimals);s->setValue(value);
    s->setSuffix(suffix);s->setButtonSymbols(QAbstractSpinBox::PlusMinus);s->setMinimumWidth(112);return s;
}
void heading(QVBoxLayout* layout,const QString& title) {
    auto* h=label(title,"section");layout->addSpacing(10);layout->addWidget(h);layout->addSpacing(2);
}
QFormLayout* form(QVBoxLayout* layout) {
    auto* f=new QFormLayout;f->setHorizontalSpacing(12);f->setVerticalSpacing(10);
    f->setFieldGrowthPolicy(QFormLayout::AllNonFixedFieldsGrow);layout->addLayout(f);return f;
}
QString scientific(double x) {return QString::number(x,'e',3);}
std::filesystem::path childDirectory(const QString& parent,const QString& kind) {
    return std::filesystem::path(parent.toStdString())/(kind+QDateTime::currentDateTime().toString("yyyyMMdd-HHmmss-zzz")).toStdString();
}
}
class EnergyPlot final : public QWidget {
    std::vector<QPointF> points_;
public:
    explicit EnergyPlot(QWidget* p=nullptr):QWidget(p){setMinimumHeight(112);}
    void clear(){points_.clear();update();}
    void append(double t,double change){points_.emplace_back(t,change);if(points_.size()>2400)points_.erase(points_.begin(),points_.begin()+400);update();}
protected:
    void paintEvent(QPaintEvent*) override {
        QPainter p(this);p.setRenderHint(QPainter::Antialiasing);
        const QRectF area(64,16,width()-86,height()-44);
        double extent=1e-7;for(auto xy:points_)extent=std::max(extent,std::abs(xy.y())*1.2);
        const double first=points_.empty()?0:points_.front().x(),last=points_.empty()?1:std::max(first+1,points_.back().x());
        auto project=[&](QPointF xy){return QPointF(area.left()+(xy.x()-first)/(last-first)*area.width(),area.center().y()-xy.y()/extent*area.height()/2);};
        p.setFont(QFont("Menlo",9));
        for(int i=-1;i<=1;++i){const double y=area.center().y()-i*area.height()/2;
            p.setPen(QPen(QColor(i==0?"#34434c":"#24313b"),1,i==0?Qt::DashLine:Qt::SolidLine));p.drawLine(QPointF(area.left(),y),QPointF(area.right(),y));
            p.setPen(QColor("#738995"));p.drawText(QRectF(0,y-8,55,18),Qt::AlignRight,QString::number(i*extent,'e',1));}
        if(points_.size()>1){QPainterPath path;path.moveTo(project(points_.front()));for(auto xy:points_)path.lineTo(project(xy));p.setPen(QPen(QColor("#79cbbf"),1.6));p.drawPath(path);}
        p.setPen(QColor("#738995"));p.drawText(QRectF(area.left(),height()-22,100,18),Qt::AlignLeft,QString::number(first,'f',1)+" s");
        p.drawText(QRectF(area.right()-100,height()-22,100,18),Qt::AlignRight,QString::number(last,'f',1)+" s");
    }
};
Window::Window() {
    setupUi();experiment_=preset();setFields(experiment_);reset();
    timer_=new QTimer(this);connect(timer_,&QTimer::timeout,this,[this]{tick();});timer_->start(16);
}
Window::~Window() {
    running_=false;if(timer_)timer_->stop();
    try {harvest(true);stopRecording();}catch(...) {}
}
void Window::setupUi() {
    setWindowTitle("Impact Lab — SPH & N-body");resize(1390,940);setMinimumSize(1050,740);
    setStyleSheet(R"CSS(
        QMainWindow, QWidget { background:#101820; color:#c4d1d9; font-family:"Helvetica Neue"; font-size:12px; }
        QLabel {background:transparent;}
        QFrame#header {background:#121d26; border-bottom:1px solid #293943;}
        QLabel#brand {font-size:21px;font-weight:600;letter-spacing:2px;color:#eff5f6;}
        QLabel#subtle {color:#7e939f;font-size:11px;}
        QLabel#section {color:#84a0ad;font-size:10px;font-weight:600;letter-spacing:1.5px;}
        QLabel#state {color:#90d8c9;background:#203a38;border:1px solid #365c55;border-radius:4px;padding:5px 10px;font-size:10px;}
        QFrame#sidebar {background:#131e27;border-right:1px solid #2a3943;}
        QFrame#telemetry {background:#14202a;border:1px solid #283944;border-radius:6px;}
        QLabel#metric {font-family:Menlo;font-size:20px;color:#e7f0f2;}
        QPushButton {background:#202e38;border:1px solid #354752;border-radius:5px;padding:7px 12px;color:#c8d6de;}
        QPushButton:hover {background:#2a3b46;border-color:#57717f;}
        QPushButton:pressed {background:#17262e;}
        QPushButton:disabled {color:#536771;border-color:#263742;}
        QPushButton#primary {background:#8cd5c5;color:#112b2a;border:1px solid #8cd5c5;font-weight:600;}
        QPushButton#primary:hover {background:#a3e5d6;}
        QPushButton#build {background:#253e45;border-color:#3b6067;color:#b7dedc;}
        QComboBox,QSpinBox,QDoubleSpinBox {background:#0e1821;border:1px solid #33454f;border-radius:4px;padding:5px 8px;color:#d1dfe6;min-height:18px;}
        QComboBox:focus,QSpinBox:focus,QDoubleSpinBox:focus {border-color:#75afa8;}
        QComboBox QAbstractItemView {background:#1b2b35;color:#e1eaed;selection-background-color:#36535c;}
        QComboBox::drop-down {border:0;width:20px;}
        QAbstractSpinBox::up-button,QAbstractSpinBox::down-button {width:15px;}
        QScrollArea {border:0;background:#131e27;}
        QScrollBar:vertical {background:#16232c;width:7px;}
        QScrollBar::handle:vertical {background:#405965;border-radius:3px;min-height:24px;}
        QScrollBar::add-line:vertical,QScrollBar::sub-line:vertical {height:0;}
        QSlider::groove:horizontal {height:3px;background:#354954;}
        QSlider::handle:horizontal {width:10px;margin:-4px 0;background:#83c8bc;border-radius:5px;}
        QCheckBox {color:#90a8b4;spacing:6px;}
        QStatusBar {background:#101b24;color:#829eab;border-top:1px solid #283944;font-size:11px;}
        QMenuBar {background:#131e27;}
        QMenu {background:#1d2d37;}
        QMenu::item:selected {background:#34515b;}
        QToolTip {background:#223642;color:#e4eef2;border:1px solid #4a6673;padding:6px;}
    )CSS");
    auto* root=new QWidget;auto* outer=new QVBoxLayout(root);outer->setContentsMargins(0,0,0,0);outer->setSpacing(0);setCentralWidget(root);
    auto* header=new QFrame;header->setObjectName("header");header->setFixedHeight(72);
    auto* bar=new QHBoxLayout(header);bar->setContentsMargins(24,12,22,12);
    auto* mark=label("◉");mark->setStyleSheet("font-size:34px;color:#8bd2c4;");bar->addWidget(mark);bar->addSpacing(12);
    auto* branding=new QVBoxLayout;branding->setSpacing(2);branding->addWidget(label("IMPACT LAB","brand"));
    branding->addWidget(label("COMPUTATIONAL ASTROPHYSICS","subtle"));bar->addLayout(branding);bar->addStretch();
    bar->addWidget(label("SPH  /  SELF-GRAVITY  /  3D","subtle"));bar->addSpacing(20);state_=label("READY","state");bar->addWidget(state_);outer->addWidget(header);
    auto* body=new QHBoxLayout;body->setSpacing(0);outer->addLayout(body,1);
    auto* sidebar=new QFrame;sidebar->setObjectName("sidebar");sidebar->setFixedWidth(290);auto* side=new QVBoxLayout(sidebar);side->setContentsMargins(0,0,0,0);
    auto* scroll=new QScrollArea;scroll->setWidgetResizable(true);scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    auto* controls=new QWidget;controls->setStyleSheet("background:#131e27;");auto* settings=new QVBoxLayout(controls);settings->setContentsMargins(18,10,18,16);settings->setSpacing(7);
    heading(settings,"01  EXPERIMENT");scenario_=new QComboBox;scenario_->addItems({"Basalt impact","Grazing encounter","Binary orbit","Slow accretion"});settings->addWidget(scenario_);
    auto* description=label("Uniform spheres in their center-of-mass frame.","subtle");description->setWordWrap(true);settings->addWidget(description);
    heading(settings,"02  INITIAL CONDITIONS");auto* initial=form(settings);
    count_=new QSpinBox;count_->setRange(32,2000000);count_->setSingleStep(500);count_->setValue(2000);count_->setGroupSeparatorShown(true);
    count_->setToolTip("Approximate target particle count. Actual count follows the lattice; the impactor adds particles.");
    radius_=spin(1,10000,100,1," km");ratio_=spin(0.1,1,0.5,2);ratio_->setSingleStep(0.05);
    speed_=spin(0,50,3,3," km/s");speed_->setSingleStep(0.25);offset_=spin(0,1,0.25,2);offset_->setSingleStep(0.05);
    offset_->setToolTip("Initial transverse offset divided by the sum of body radii; gravitational focusing can change the contact geometry.");
    material_=new QComboBox;material_->addItems({"Tillotson basalt","Ideal gas"});
    initial->addRow("Target particles",count_);initial->addRow("Target radius",radius_);initial->addRow("Radius ratio",ratio_);
    initial->addRow("Impact speed",speed_);initial->addRow("Impact parameter",offset_);initial->addRow("Material",material_);
    heading(settings,"03  SOLVER");auto* solver=form(settings);
    gravity_=new QComboBox;gravity_->addItems({"Barnes–Hut tree","Direct summation","Gravity off"});
    dt_=spin(0.00001,100,0.5,5," s");dt_->setSingleStep(0.1);cfl_=spin(0.01,0.8,0.25,2);cfl_->setSingleStep(0.05);
    solver->addRow("Self-gravity",gravity_);solver->addRow("Maximum Δt",dt_);solver->addRow("CFL factor",cfl_);
    solverInfo_=label("","subtle");solverInfo_->setWordWrap(true);settings->addWidget(solverInfo_);
    auto* build=new QPushButton("Build initial conditions");build->setObjectName("build");settings->addSpacing(6);settings->addWidget(build);
    settings->addWidget(label("Parameter edits apply when you rebuild.","subtle"));
    heading(settings,"04  DATA");auto* dataButtons=new QHBoxLayout;auto* load=new QPushButton("Load config");auto* save=new QPushButton("Save config");
    dataButtons->addWidget(load);dataButtons->addWidget(save);settings->addLayout(dataButtons);
    record_=new QPushButton("Record run…");settings->addWidget(record_);
    auto* exportButton=new QPushButton("Export snapshot…");settings->addWidget(exportButton);
    auto* note=label("CSV + VTK / ParaView\nCheckpoints preserve solver state.","subtle");note->setWordWrap(true);settings->addWidget(note);
    settings->addStretch();scroll->setWidget(controls);side->addWidget(scroll,1);
    auto* transport=new QVBoxLayout;transport->setContentsMargins(18,12,18,16);auto* actions=new QHBoxLayout;
    play_=new QPushButton("▶  Run");play_->setObjectName("primary");play_->setMinimumHeight(34);step_=new QPushButton("Step");
    auto* resetButton=new QPushButton("Reset");actions->addWidget(play_,2);actions->addWidget(step_);actions->addWidget(resetButton);transport->addLayout(actions);
    transport->addWidget(label("SPACE  run / pause     S  step     R  reset","subtle"));side->addLayout(transport);body->addWidget(sidebar);
    auto* main=new QVBoxLayout;main->setContentsMargins(20,16,20,16);main->setSpacing(12);body->addLayout(main,1);
    auto* viewTitle=new QHBoxLayout;auto* titleBlock=new QVBoxLayout;titleBlock->setSpacing(3);
    auto* title=label("Encounter workspace");title->setStyleSheet("font-size:19px;color:#e4ecef;font-weight:500;");titleBlock->addWidget(title);
    subtitle_=label("","subtle");titleBlock->addWidget(subtitle_);viewTitle->addLayout(titleBlock);viewTitle->addStretch();
    auto* fit=new QPushButton("Reset view  F");viewTitle->addWidget(fit);main->addLayout(viewTitle);
    auto* viewControls=new QHBoxLayout;viewControls->addWidget(label("COLOR BY","section"));color_=new QComboBox;
    color_->addItems({"Body identity","Density","Specific internal energy","Speed","Pressure"});color_->setMinimumWidth(175);viewControls->addWidget(color_);
    auto* log=new QCheckBox("Log");auto* trails=new QCheckBox("COM trails");trails->setChecked(true);viewControls->addWidget(log);viewControls->addWidget(trails);viewControls->addStretch();
    viewControls->addWidget(label("Point size","subtle"));auto* size=new QSlider(Qt::Horizontal);size->setRange(35,200);size->setValue(100);size->setFixedWidth(80);viewControls->addWidget(size);main->addLayout(viewControls);
    viewport_=new Viewport;main->addWidget(viewport_,1);
    auto* metrics=new QHBoxLayout;metrics->setSpacing(10);
    auto card=[&](const QString& title,QLabel*& value,const QString& caption) {
        auto* box=new QFrame;box->setObjectName("telemetry");auto* l=new QVBoxLayout(box);l->setContentsMargins(14,11,14,11);l->setSpacing(5);
        l->addWidget(label(title,"section"));value=label("—","metric");l->addWidget(value);l->addWidget(label(caption,"subtle"));metrics->addWidget(box,1);
    };
    card("SIMULATION TIME",time_,"seconds elapsed");card("PARTICLES",particles_,"Lagrangian mass elements");
    card("ENERGY CHANGE",energy_,"ΔE / (K₀ + U₀ + |W₀|)");card("PEAK PRESSURE",pressure_,"gigapascals");main->addLayout(metrics);
    auto* chart=new QFrame;chart->setObjectName("telemetry");auto* chartLayout=new QVBoxLayout(chart);chartLayout->setContentsMargins(14,12,14,7);chartLayout->setSpacing(0);
    auto* chartTitle=new QHBoxLayout;chartTitle->addWidget(label("CONSERVATION MONITOR","section"));chartTitle->addStretch();steps_=label("","subtle");chartTitle->addWidget(steps_);chartLayout->addLayout(chartTitle);
    plot_=new EnergyPlot;chartLayout->addWidget(plot_);main->addWidget(chart);
    selection_=label("Click a particle to inspect its physical state.","subtle");selection_->setWordWrap(true);selection_->setMinimumHeight(28);main->addWidget(selection_);
    status_=label("Ready");statusBar()->addWidget(status_,1);statusBar()->addPermanentWidget(label("C++20   ·   FLOAT64   ·   v" IMPACT_VERSION,"subtle"));
    auto* file=menuBar()->addMenu("File");
    auto* openAction=file->addAction("Open experiment…");openAction->setShortcut(QKeySequence::Open);
    auto openConfig=[this]{const auto p=QFileDialog::getOpenFileName(this,"Open experiment",{},"Experiment (*.ini)");if(!p.isEmpty())loadConfig(p);};
    connect(openAction,&QAction::triggered,this,openConfig);connect(load,&QPushButton::clicked,this,openConfig);
    auto* checkpoint=file->addAction("Open checkpoint…");connect(checkpoint,&QAction::triggered,this,[this]{const auto p=QFileDialog::getOpenFileName(this,"Open checkpoint",{},"Checkpoint (*.impact)");if(!p.isEmpty())loadCheckpoint(p);});
    auto* saveAction=file->addAction("Save experiment…");saveAction->setShortcut(QKeySequence::Save);connect(saveAction,&QAction::triggered,this,[this]{saveConfig();});
    auto* exportAction=file->addAction("Export snapshot…");connect(exportAction,&QAction::triggered,this,[this]{exportSnapshot();});
    file->addSeparator();auto* quit=file->addAction("Quit");quit->setShortcut(QKeySequence::Quit);connect(quit,&QAction::triggered,this,&QWidget::close);
    auto* help=menuBar()->addMenu("Help");auto* about=help->addAction("About the model");connect(about,&QAction::triggered,this,[this]{
        QMessageBox::information(this,"Model scope","Impact Lab " IMPACT_VERSION "\n\n3D fixed-h density–energy SPH, Monaghan viscosity, and Plummer-softened gravity.\n\nBasalt uses the Tillotson EOS with optional elastic shear and yielding. Initial spheres are unrelaxed. The model has no explicit fracture, porosity, or adaptive resolution.\n\nUse convergence studies and benchmark validation before quantitative impact research. See docs/numerics.md in the source workspace.");});
    connect(build,&QPushButton::clicked,this,[this]{rebuild();});connect(save,&QPushButton::clicked,this,[this]{saveConfig();});
    connect(play_,&QPushButton::clicked,this,[this]{setRunning(!running_);});connect(step_,&QPushButton::clicked,this,[this]{if(!running_)startStep();});
    connect(resetButton,&QPushButton::clicked,this,[this]{reset();});connect(fit,&QPushButton::clicked,viewport_,[this]{viewport_->home();});
    connect(exportButton,&QPushButton::clicked,this,[this]{exportSnapshot();});connect(record_,&QPushButton::clicked,this,[this]{toggleRecording();});
    connect(color_,QOverload<int>::of(&QComboBox::currentIndexChanged),viewport_,[this](int i){viewport_->setColorMode(i);});
    connect(log,&QCheckBox::toggled,viewport_,[this](bool b){viewport_->setLogarithmic(b);});connect(trails,&QCheckBox::toggled,viewport_,[this](bool b){viewport_->setTrails(b);});
    connect(size,&QSlider::valueChanged,viewport_,[this](int i){viewport_->setPointScale(i/100.);});
    connect(scenario_,QOverload<int>::of(&QComboBox::activated),this,[this](int i){setFields(preset(i==2?"orbit":i==1?"grazing":"impact"));});
    auto shortcut=[&](const QString& key,auto callback){auto* s=new QShortcut(QKeySequence(key),this);connect(s,&QShortcut::activated,this,callback);};
    shortcut("Space",[this]{setRunning(!running_);});shortcut("S",[this]{if(!running_)startStep();});shortcut("R",[this]{reset();});shortcut("F",[this]{viewport_->home();});
    viewport_->onSelect=[this](const Particle& p){selectedId_=p.id;selection_->setText(QString("Particle %1  ·  body %2  ·  ρ %3 kg/m³  ·  P %4 Pa  ·  u %5 J/kg  ·  m %6 kg")
        .arg(qulonglong(p.id)).arg(p.body).arg(scientific(p.density),scientific(p.pressure),scientific(p.internalEnergy),scientific(p.mass)));};
}
void Window::setFields(const Experiment& e) {
    scenario_->setCurrentIndex(e.scenario.name=="accretion"?3:e.scenario.name=="orbit"?2:e.scenario.name=="grazing"?1:0);
    count_->setValue(int(e.scenario.targetParticles));radius_->setValue(e.scenario.targetRadius/1000);ratio_->setValue(e.scenario.radiusRatio);
    speed_->setValue(e.scenario.impactSpeed/1000);offset_->setValue(e.scenario.impactParameter);material_->setCurrentIndex(e.scenario.material==Material::Basalt?0:1);
    gravity_->setCurrentIndex(e.solver.gravity==GravityMode::Tree?0:e.solver.gravity==GravityMode::Direct?1:2);dt_->setValue(e.solver.maxTimeStep);cfl_->setValue(e.solver.cfl);
    const bool orbit=e.scenario.name=="orbit";
    const std::array<QWidget*,5> bodyControls{count_,ratio_,speed_,offset_,material_};
    for(auto* w:bodyControls)w->setEnabled(!orbit);
}
void Window::rebuild() {
    try {
        setRunning(false);harvest(true);stopRecording();
        const std::string name=scenario_->currentIndex()==3?"accretion":scenario_->currentIndex()==2?"orbit":scenario_->currentIndex()==1?"grazing":"impact";
        // Preserve file-only settings for the current scenario; preset selection starts from that preset.
        Experiment next=experiment_.scenario.name==name?experiment_:preset(name);
        const bool scaleChanged=next.scenario.targetParticles!=std::size_t(count_->value())||next.scenario.targetRadius!=radius_->value()*1000;
        next.scenario.name=name;next.scenario.targetParticles=count_->value();next.scenario.targetRadius=radius_->value()*1000;
        next.scenario.radiusRatio=ratio_->value();next.scenario.impactSpeed=speed_->value()*1000;next.scenario.impactParameter=offset_->value();
        next.scenario.material=material_->currentIndex()==0?Material::Basalt:Material::IdealGas;
        next.solver.hydrodynamics=name!="orbit";next.solver.gravity=gravity_->currentIndex()==0?GravityMode::Tree:gravity_->currentIndex()==1?GravityMode::Direct:GravityMode::None;
        next.solver.maxTimeStep=dt_->value();next.solver.cfl=cfl_->value();
        if(scaleChanged){next.solver.smoothingLength=1.2*latticeSpacing(next.scenario);if(name!="orbit")next.solver.softening=0.5*next.solver.smoothingLength;}
        auto rebuilt=std::make_unique<Simulation>(next.solver,makeScenario(next.scenario,next.solver));
        experiment_=next;checkpointSource_.clear();simulation_=std::move(rebuilt);refresh(true);status_->setText("Initial conditions built. Ready to integrate.");
    } catch(const std::exception& e){showError(e.what());}
}
void Window::reset() {
    try {
        setRunning(false);harvest(true);stopRecording();
        simulation_=checkpointSource_.empty()?std::make_unique<Simulation>(experiment_.solver,makeScenario(experiment_.scenario,experiment_.solver)):
            std::make_unique<Simulation>(readCheckpoint(checkpointSource_));
        refresh(true);status_->setText("Ready · edits to parameters apply when you rebuild.");
    } catch(const std::exception& e){showError(e.what());}
}
void Window::setRunning(bool run) {
    running_=run;play_->setText(run?"Ⅱ  Pause":"▶  Run");state_->setText(run?"INTEGRATING":"PAUSED");
    step_->setEnabled(!run&&!future_.valid());
}
void Window::startStep() {
    if(future_.valid()||!simulation_)return;
    step_->setEnabled(false);
    future_=std::async(std::launch::async,[sim=std::move(simulation_)]() mutable {
        StepResult result;try{sim->step();}catch(const std::exception& e){result.error=e.what();}
        result.simulation=std::move(sim);return result;
    });
}
void Window::harvest(bool wait) {
    if(!future_.valid())return;
    if(!wait&&future_.wait_for(std::chrono::milliseconds(0))!=std::future_status::ready)return;
    auto result=future_.get();simulation_=std::move(result.simulation);refresh();step_->setEnabled(!running_);
    if(!result.error.isEmpty())showError(result.error);
}
void Window::tick() {harvest();if(running_)startStep();}
void Window::refresh(bool resetState) {
    if(!simulation_)return;
    const auto d=simulation_->diagnostics();
    if(resetState){initial_=d;plot_->clear();selectedId_.reset();selection_->setText("Click a particle to inspect its physical state.");}
    if(selectedId_)for(const auto& p:simulation_->particles())if(p.id==*selectedId_)viewport_->onSelect(p);
    const double norm=std::max(initial_.kinetic+initial_.thermal+std::abs(initial_.potential),1e-300);
    const double change=(d.totalEnergy()-initial_.totalEnergy())/norm;
    viewport_->setSimulation(*simulation_,resetState);plot_->append(d.time,change);
    time_->setText(QString::number(d.time,'f',2));particles_->setText(QLocale().toString(qulonglong(d.particles)));
    energy_->setText(QString::number(change,'e',2));
    double maximum=0;for(const auto& p:simulation_->particles())maximum=std::max(maximum,p.pressure);
    pressure_->setText(QString::number(maximum/1e9,'f',3));
    steps_->setText(QString("Step %1   ·   Δt %2 s   ·   %3 neighbor pairs").arg(qulonglong(d.step)).arg(d.dt,0,'g',3).arg(qulonglong(d.neighborPairs)));
    const auto& c=simulation_->config();solverInfo_->setText(QString("Fixed h  %1 km  ·  ε  %2 km\nTree θ  %3  ·  viscosity α %4 / β %5")
        .arg(c.smoothingLength/1000,0,'g',3).arg(c.softening/1000,0,'g',3).arg(c.openingAngle).arg(c.viscosityAlpha).arg(c.viscosityBeta));
    subtitle_->setText(QString("%1  ·  %2 gravity  ·  %3").arg(checkpointSource_.empty()?QString::fromStdString(experiment_.scenario.name):"checkpoint",
        QString::fromStdString(gravityName(c.gravity)),c.hydrodynamics?"density–energy SPH":"collisionless N-body"));
    if(recording_&&d.step!=lastRecordedStep_) {
        try {writeDiagnostics(recordDiagnostics_,d);lastRecordedStep_=d.step;
            if(d.step-lastSnapshotStep_>=20){recording_->snapshot(*simulation_);recordDiagnostics_.flush();lastSnapshotStep_=d.step;}}
        catch(const std::exception& e){recording_.reset();recordDiagnostics_.close();record_->setText("Record run…");showError(e.what());}
    }
}
void Window::showError(const QString& text) {setRunning(false);status_->setText(text);QMessageBox::critical(this,"Impact Lab",text);}
void Window::loadConfig(const QString& path) {
    try {
        auto e=readExperiment(path.toStdString());auto sim=std::make_unique<Simulation>(e.solver,makeScenario(e.scenario,e.solver));
        setRunning(false);harvest(true);stopRecording();experiment_=e;checkpointSource_.clear();simulation_=std::move(sim);setFields(e);refresh(true);status_->setText("Loaded "+path);
    } catch(const std::exception& e){showError(e.what());}
}
void Window::loadCheckpoint(const QString& path) {
    try {
        auto sim=std::make_unique<Simulation>(readCheckpoint(path.toStdString()));
        setRunning(false);harvest(true);stopRecording();simulation_=std::move(sim);checkpointSource_=path.toStdString();refresh(true);
        status_->setText("Checkpoint restored. Reset returns here; rebuilding creates a new experiment.");
    } catch(const std::exception& e){showError(e.what());}
}
void Window::saveConfig() {
    if(!checkpointSource_.empty()){QMessageBox::information(this,"Checkpoint experiment","Use Export snapshot to preserve this checkpoint. Build initial conditions to create a new configurable experiment.");return;}
    const auto path=QFileDialog::getSaveFileName(this,"Save active experiment settings",{},"Experiment (*.ini)");if(path.isEmpty())return;
    try{writeExperiment(experiment_,path.toStdString());status_->setText("Saved active experiment settings; unbuilt edits are not included.");}catch(const std::exception& e){showError(e.what());}
}
void Window::exportSnapshot() {
    const bool wasRunning=running_;setRunning(false);harvest(true);
    const auto parent=QFileDialog::getExistingDirectory(this,"Choose parent folder for a new snapshot directory");
    if(!parent.isEmpty())try{
        RunWriter writer(childDirectory(parent,"impact-snapshot-"));writer.snapshot(*simulation_);
        if(checkpointSource_.empty())writeExperiment(experiment_,writer.directory()/"resolved.ini");
        std::ofstream diagnostics(writer.directory()/"diagnostics.csv");diagnostics.exceptions(std::ios::badbit|std::ios::failbit);
        writeDiagnosticsHeader(diagnostics);writeDiagnostics(diagnostics,simulation_->diagnostics());
        status_->setText("Exported "+QString::fromStdString(writer.directory().string()));
    }catch(const std::exception& e){showError(e.what());return;}
    setRunning(wasRunning);
}
void Window::toggleRecording() {
    try {
        if(recording_){harvest(true);stopRecording();return;}
        const bool wasRunning=running_;setRunning(false);harvest(true);
        const auto parent=QFileDialog::getExistingDirectory(this,"Choose parent folder for a new recorded run");
        if(!parent.isEmpty()){
            beginRecording(childDirectory(parent,"impact-run-"));
        }
        setRunning(wasRunning);
    } catch(const std::exception& e){showError(e.what());}
}
void Window::beginRecording(const std::filesystem::path& directory) {
    auto writer=std::make_unique<RunWriter>(directory);
    writer->snapshot(*simulation_);writeCheckpoint(*simulation_,writer->directory()/"initial.impact");
    if(checkpointSource_.empty())writeExperiment(experiment_,writer->directory()/"resolved.ini");
    recordDiagnostics_.open(writer->directory()/"diagnostics.csv");recordDiagnostics_.exceptions(std::ios::badbit|std::ios::failbit);
    writeDiagnosticsHeader(recordDiagnostics_);writeDiagnostics(recordDiagnostics_,simulation_->diagnostics());
    lastRecordedStep_=lastSnapshotStep_=simulation_->stepCount();recording_=std::move(writer);record_->setText("■  Stop recording");
    status_->setText("Recording every step; snapshots every 20 steps → "+QString::fromStdString(recording_->directory().string()));
}
void Window::stopRecording() {
    if(!recording_)return;
    if(simulation_&&simulation_->stepCount()!=lastSnapshotStep_)recording_->snapshot(*simulation_);
    recordDiagnostics_.close();const auto path=recording_->directory();recording_.reset();record_->setText("Record run…");status_->setText("Saved run → "+QString::fromStdString(path.string()));
}
void Window::smokeTest(const QString& directory) {
    const auto dir=std::filesystem::path(directory.toStdString());std::filesystem::create_directories(dir);
    QTimer::singleShot(350,this,[this,dir]{
        if(!viewport_->isValid()||!viewport_->rendererReady()){qCritical("OpenGL initialization failed");QApplication::exit(2);return;}
        try{beginRecording(childDirectory(QString::fromStdString(dir.string()),"recorded-"));}
        catch(const std::exception& e){qCritical("%s",e.what());QApplication::exit(3);return;}
        grab().save(QString::fromStdString((dir/"initial.png").string()));play_->click();
        QTimer::singleShot(1400,this,[this,dir]{
            play_->click();harvest(true);stopRecording();color_->setCurrentIndex(2);
            QTimer::singleShot(150,this,[this,dir]{
                try {
                    if(simulation_->stepCount()==0)throw std::runtime_error("GUI did not advance");
                    writeCsv(*simulation_,dir/"snapshot.csv");writeVtk(*simulation_,dir/"snapshot.vtk");writeCheckpoint(*simulation_,dir/"restart.impact");
                    if(!grab().save(QString::fromStdString((dir/"workspace.png").string())))throw std::runtime_error("Screenshot write failed");
                    if(!viewport_->grabFramebuffer().save(QString::fromStdString((dir/"viewport.png").string())))throw std::runtime_error("Framebuffer write failed");
                    const auto savedStep=simulation_->stepCount();
                    step_->click();harvest(true);
                    if(simulation_->stepCount()!=savedStep+1)throw std::runtime_error("Single-step control failed");
                    reset();
                    loadCheckpoint(QString::fromStdString((dir/"restart.impact").string()));
                    if(simulation_->stepCount()!=savedStep)throw std::runtime_error("Checkpoint load failed");
                    QApplication::exit(0);
                }catch(const std::exception& e){qCritical("%s",e.what());QApplication::exit(3);}
            });
        });
    });
}
