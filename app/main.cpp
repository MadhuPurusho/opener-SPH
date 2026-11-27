#include "window.hpp"
#include <QApplication>
#include <QCommandLineParser>
#include <QMessageBox>
#include <QSurfaceFormat>

int main(int argc,char** argv) {
    QSurfaceFormat format;format.setVersion(3,2);format.setProfile(QSurfaceFormat::CoreProfile);
    format.setDepthBufferSize(24);format.setSamples(4);QSurfaceFormat::setDefaultFormat(format);
    QApplication app(argc,argv);app.setApplicationName("Impact Lab");app.setApplicationVersion(IMPACT_VERSION);
    app.setOrganizationName("ImpactLab");app.setStyle("Fusion");
    QCommandLineParser parser;parser.setApplicationDescription("SPH impact and N-body research workspace");
    parser.addHelpOption();parser.addVersionOption();
    parser.addOption({"config","Load experiment settings","file"});
    parser.addOption({"checkpoint","Load a restart checkpoint","file"});
    parser.addOption({"smoke-test","Exercise the GUI and save screenshots, then exit","directory"});
    parser.process(app);
    try {
        Window window;
        if(parser.isSet("config"))window.loadConfig(parser.value("config"));
        if(parser.isSet("checkpoint"))window.loadCheckpoint(parser.value("checkpoint"));
        window.show();
        if(parser.isSet("smoke-test"))window.smokeTest(parser.value("smoke-test"));
        return app.exec();
    } catch(const std::exception& e) {QMessageBox::critical(nullptr,"Impact Lab",e.what());return 1;}
}
