#pragma once
#include "impact/simulation.hpp"
#include <QMatrix4x4>
#include <QOpenGLBuffer>
#include <QOpenGLFunctions_3_2_Core>
#include <QOpenGLShaderProgram>
#include <QOpenGLVertexArrayObject>
#include <QOpenGLWidget>
#include <array>
#include <functional>
#include <optional>
class ViewportOverlay;
class QPainter;

class Viewport final : public QOpenGLWidget, protected QOpenGLFunctions_3_2_Core {
public:
    explicit Viewport(QWidget* parent=nullptr);
    ~Viewport() override;
    void setSimulation(const impact::Simulation& simulation,bool reset=false);
    void setColorMode(int mode);
    void setLogarithmic(bool enabled);
    void setPointScale(double value);
    void setTrails(bool enabled) { trails_=enabled; update(); }
    void home();
    bool rendererReady() const { return ready_; }
    std::function<void(const impact::Particle&)> onSelect;
protected:
    void initializeGL() override;
    void paintGL() override;
    void mousePressEvent(QMouseEvent*) override;
    void mouseMoveEvent(QMouseEvent*) override;
    void mouseReleaseEvent(QMouseEvent*) override;
    void wheelEvent(QWheelEvent*) override;
    void resizeEvent(QResizeEvent*) override;
    void mouseDoubleClickEvent(QMouseEvent*) override {home();}
private:
    struct Vertex {float x,y,z,r,g,b,size;};
    std::vector<impact::Particle> particles_;
    std::vector<Vertex> vertices_;
    std::array<std::vector<QVector3D>,2> paths_;
    impact::Diagnostics diagnostics_;
    QOpenGLShaderProgram program_;
    QOpenGLBuffer buffer_{QOpenGLBuffer::VertexBuffer};
    QOpenGLBuffer gridBuffer_{QOpenGLBuffer::VertexBuffer};
    QOpenGLVertexArrayObject vao_;
    QMatrix4x4 matrix_,view_;
    QPoint lastMouse_,pressMouse_;
    bool ready_=false,dirty_=true,logarithmic_=false,trails_=true;
    int colorMode_=0;
    double worldScale_=100000,h_=10000,pointScale_=1,minimum_=0,maximum_=1;
    float yaw_=-12,pitch_=18,distance_=6;
    QVector3D target_;
    std::optional<std::uint64_t> selected_;
    QString error_;
    QWidget* overlay_{};
    void updateVertices();
    void updateCamera();
    QPointF project(QVector3D p,bool* visible=nullptr) const;
    void cleanup();
    void paintOverlay(QPainter& painter);
    friend class ViewportOverlay;
};
