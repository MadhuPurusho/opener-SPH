#include "viewport.hpp"
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <limits>
#include <numbers>

namespace {
QVector3D vector(impact::Vec3 v,double scale) {return {float(v.x/scale),float(v.y/scale),float(v.z/scale)};}
QColor ramp(double f) {
    f=std::clamp(f,0.,1.);
    const QColor colors[]={QColor("#344c87"),QColor("#3aa8ad"),QColor("#c7d597"),QColor("#f2b15a"),QColor("#e65e4e")};
    const int i=std::min(3,int(f*4));const double t=f*4-i;
    return QColor::fromRgbF(colors[i].redF()*(1-t)+colors[i+1].redF()*t,
        colors[i].greenF()*(1-t)+colors[i+1].greenF()*t,colors[i].blueF()*(1-t)+colors[i+1].blueF()*t);
}
QString valueLabel(double v) {return QString::number(v,'g',3);}
}
class ViewportOverlay final : public QWidget {
    Viewport* viewport_;
public:
    explicit ViewportOverlay(Viewport* viewport):QWidget(viewport),viewport_(viewport) {
        setAttribute(Qt::WA_TransparentForMouseEvents);setAttribute(Qt::WA_NoSystemBackground);
        setAttribute(Qt::WA_TranslucentBackground);setStyleSheet("background:transparent;");
    }
protected:
    void paintEvent(QPaintEvent*) override {QPainter painter(this);viewport_->paintOverlay(painter);}
};
Viewport::Viewport(QWidget* parent):QOpenGLWidget(parent) {
    setMinimumSize(420,340);setFocusPolicy(Qt::StrongFocus);overlay_=new ViewportOverlay(this);
}
void Viewport::resizeEvent(QResizeEvent* e) {QOpenGLWidget::resizeEvent(e);overlay_->setGeometry(rect());}
Viewport::~Viewport() {cleanup();}
void Viewport::cleanup() {
    if(!context())return;
    disconnect(context(),nullptr,this,nullptr);
    makeCurrent();buffer_.destroy();gridBuffer_.destroy();vao_.destroy();program_.removeAllShaders();doneCurrent();ready_=false;
}
void Viewport::initializeGL() {
    initializeOpenGLFunctions();
    connect(context(),&QOpenGLContext::aboutToBeDestroyed,this,[this]{cleanup();},Qt::DirectConnection);
    const char* vertex=R"GLSL(#version 150
in vec3 position;
in vec3 color;
in float radius;
uniform mat4 mvp;
uniform mat4 view;
uniform float pixels;
out vec3 tint;
void main() {
    gl_Position=mvp*vec4(position,1.0);
    float depth=max(0.05,-(view*vec4(position,1.0)).z);
    gl_PointSize=clamp(radius*pixels/depth,2.0,96.0);
    tint=color;
}
)GLSL";
    const char* fragment=R"GLSL(#version 150
in vec3 tint;
uniform bool points;
out vec4 fragColor;
void main() {
    if(!points) { fragColor=vec4(tint,1.0); return; }
    vec2 uv=gl_PointCoord*2.0-1.0;
    float r2=dot(uv,uv);
    if(r2>1.0) discard;
    vec3 normal=vec3(uv.x,-uv.y,sqrt(1.0-r2));
    float light=0.40+0.60*max(0.0,dot(normal,normalize(vec3(-0.4,0.7,1.0))));
    fragColor=vec4(tint*light,1.0);
}
)GLSL";
    ready_=program_.addShaderFromSourceCode(QOpenGLShader::Vertex,vertex)&&
        program_.addShaderFromSourceCode(QOpenGLShader::Fragment,fragment)&&program_.link();
    if(!ready_) {error_=program_.log();return;}
    vao_.create();buffer_.create();gridBuffer_.create();
    std::vector<Vertex> grid;
    auto line=[&](QVector3D a,QVector3D b) {
        for(auto v:{a,b})grid.push_back({v.x(),v.y(),v.z(),0.10f,0.15f,0.19f,1});
    };
    for(int i=-6;i<=6;++i){line({float(i),-1.25f,-6},{float(i),-1.25f,6});line({-6,-1.25f,float(i)},{6,-1.25f,float(i)});}
    gridBuffer_.bind();gridBuffer_.allocate(grid.data(),int(grid.size()*sizeof(Vertex)));gridBuffer_.release();dirty_=true;
}
void Viewport::setSimulation(const impact::Simulation& s,bool reset) {
    particles_=s.particles();diagnostics_=s.diagnostics();h_=s.config().smoothingLength;
    if(reset) {
        selected_.reset();paths_={};
        double bound=1;for(const auto& p:particles_)bound=std::max(bound,p.position.norm());
        worldScale_=bound/3.2;home();
    }
    for(std::uint32_t body=0;body<2;++body) {
        impact::Vec3 center;double mass=0;
        for(const auto& p:particles_) if(p.body==body) {center+=p.position*p.mass;mass+=p.mass;}
        if(mass>0) {
            auto& path=paths_[body];path.push_back(vector(center/mass,worldScale_));
            if(path.size()>1200)path.erase(path.begin(),path.begin()+200);
        }
    }
    dirty_=true;update();
}
void Viewport::setColorMode(int m) {colorMode_=m;dirty_=true;update();}
void Viewport::setLogarithmic(bool enabled) {logarithmic_=enabled;dirty_=true;update();}
void Viewport::setPointScale(double v) {pointScale_=v;dirty_=true;update();}
void Viewport::home() {yaw_=-12;pitch_=18;distance_=6;target_={};update();}
void Viewport::updateVertices() {
    auto scalar=[this](const impact::Particle& p) {
        switch(colorMode_) {case 1:return p.density;case 2:return p.internalEnergy;case 3:return p.velocity.norm();case 4:return p.pressure;default:return double(p.body);}
    };
    minimum_=std::numeric_limits<double>::infinity();maximum_=-minimum_;
    for(const auto& p:particles_) {const auto s=scalar(p);minimum_=std::min(minimum_,s);maximum_=std::max(maximum_,s);}
    if(particles_.empty()){minimum_=0;maximum_=1;}
    auto transform=[this](double x){return logarithmic_?std::log10(std::max(x,1e-12)):x;};
    const double low=transform(minimum_),high=transform(maximum_);
    vertices_.clear();vertices_.reserve(particles_.size());
    for(const auto& p:particles_) {
        const auto pos=vector(p.position,worldScale_);
        const double f=high>low?(transform(scalar(p))-low)/(high-low):0.5;
        const QColor color=colorMode_==0?(p.body==0?QColor("#70c9c3"):QColor("#f3ac6d")):ramp(f);
        const float size=float((particles_.size()<=2?worldScale_*0.10:h_*0.62)*pointScale_/worldScale_);
        vertices_.push_back({pos.x(),pos.y(),pos.z(),float(color.redF()),float(color.greenF()),float(color.blueF()),size});
    }
    buffer_.bind();buffer_.allocate(vertices_.data(),int(vertices_.size()*sizeof(Vertex)));buffer_.release();dirty_=false;
}
void Viewport::updateCamera() {
    const float yaw=yaw_*float(std::numbers::pi/180),pitch=pitch_*float(std::numbers::pi/180);
    const QVector3D eye=target_+QVector3D(std::sin(yaw)*std::cos(pitch),std::sin(pitch),std::cos(yaw)*std::cos(pitch))*distance_;
    view_.setToIdentity();view_.lookAt(eye,target_,{0,1,0});
    QMatrix4x4 projection;projection.perspective(42,float(width())/std::max(1,height()),0.02f,1000.f);
    matrix_=projection*view_;
}
QPointF Viewport::project(QVector3D p,bool* visible) const {
    const QVector4D clip=matrix_*QVector4D(p,1);
    if(visible)*visible=clip.w()>0 && clip.z()>-clip.w() && clip.z()<clip.w();
    if(clip.w()==0)return {};
    const auto q=clip.toVector3DAffine();return {(q.x()+1)*width()/2,(1-q.y())*height()/2};
}
void Viewport::paintGL() {
    glClearColor(0.035f,0.052f,0.073f,1);glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);
    updateCamera();
    if(ready_) {
        glEnable(GL_DEPTH_TEST);glDepthFunc(GL_LESS);glClear(GL_DEPTH_BUFFER_BIT);
        glEnable(GL_PROGRAM_POINT_SIZE);glDisable(GL_BLEND);
        vao_.bind();if(dirty_)updateVertices();program_.bind();
        program_.setUniformValue("mvp",matrix_);program_.setUniformValue("view",view_);
        program_.setUniformValue("pixels",float(height()*devicePixelRatioF()*1.3));
        const int pos=program_.attributeLocation("position"),color=program_.attributeLocation("color"),radius=program_.attributeLocation("radius");
        auto attributes=[&] {
            program_.enableAttributeArray(pos);program_.setAttributeBuffer(pos,GL_FLOAT,offsetof(Vertex,x),3,sizeof(Vertex));
            program_.enableAttributeArray(color);program_.setAttributeBuffer(color,GL_FLOAT,offsetof(Vertex,r),3,sizeof(Vertex));
            program_.enableAttributeArray(radius);program_.setAttributeBuffer(radius,GL_FLOAT,offsetof(Vertex,size),1,sizeof(Vertex));
        };
        gridBuffer_.bind();attributes();program_.setUniformValue("points",false);glDrawArrays(GL_LINES,0,52);gridBuffer_.release();
        buffer_.bind();attributes();program_.setUniformValue("points",true);
        glDrawArrays(GL_POINTS,0,GLsizei(vertices_.size()));
        program_.disableAttributeArray(pos);program_.disableAttributeArray(color);program_.disableAttributeArray(radius);
        program_.release();buffer_.release();vao_.release();glDisable(GL_DEPTH_TEST);
    }
    overlay_->update();
}
void Viewport::paintOverlay(QPainter& painter) {
    painter.setRenderHint(QPainter::Antialiasing);
    if(trails_)for(std::size_t b=0;b<paths_.size();++b) {
        painter.setPen(QPen(b==0?QColor(90,180,177,110):QColor(222,153,92,110),1.2));
        QPainterPath path;bool previous=false;
        for(const auto& p:paths_[b]) {bool visible;auto xy=project(p,&visible);if(!visible){previous=false;continue;}
            if(previous)path.lineTo(xy);else path.moveTo(xy);previous=true;}
        painter.drawPath(path);
    }
    painter.setFont(QFont("Helvetica Neue",10));painter.setPen(QColor("#81949f"));
    painter.drawText(24,30,"PERSPECTIVE  /  SI UNITS");
    painter.setPen(QColor("#c2d1db"));painter.setFont(QFont("Menlo",11));
    painter.drawText(QRect(20,18,width()-44,26),Qt::AlignRight,QString("t  %1 s").arg(diagnostics_.time,0,'f',3));
    if(!ready_) {painter.setPen(QColor("#eea478"));painter.drawText(rect().adjusted(30,60,-30,-60),Qt::TextWordWrap,"OpenGL renderer unavailable. "+error_);}
    if(selected_) for(const auto& p:particles_)if(p.id==*selected_) {
        bool visible;const auto pos=project(vector(p.position,worldScale_),&visible);
        if(visible) {painter.setPen(QPen(QColor("#ffffff"),1));painter.setBrush(Qt::NoBrush);painter.drawEllipse(pos,11,11);}
    }
    if(colorMode_==0) {
        painter.setBrush(QColor("#70c9c3"));painter.setPen(Qt::NoPen);painter.drawEllipse(QPointF(29,height()-54),3.5,3.5);
        painter.setPen(QColor("#b7c8d1"));painter.setFont(QFont("Helvetica Neue",10));painter.drawText(40,height()-50,"Target");
        painter.setBrush(QColor("#f3ac6d"));painter.setPen(Qt::NoPen);painter.drawEllipse(QPointF(112,height()-54),3.5,3.5);
        painter.setPen(QColor("#b7c8d1"));painter.drawText(123,height()-50,"Impactor");
    } else {
        QLinearGradient gradient(24,0,224,0);for(int i=0;i<=4;++i)gradient.setColorAt(i/4.,ramp(i/4.));
        painter.fillRect(QRectF(24,height()-63,200,5),gradient);
        const QString units[]={"","kg/m³","J/kg","m/s","Pa"};
        painter.setFont(QFont("Menlo",9));painter.setPen(QColor("#b7c8d1"));
        painter.drawText(24,height()-40,valueLabel(minimum_));
        painter.drawText(QRect(70,height()-53,154,20),Qt::AlignRight,valueLabel(maximum_)+" "+units[colorMode_]);
        painter.setPen(QColor("#728995"));painter.drawText(24,height()-77,logarithmic_?"LOG SCALE · AUTO RANGE":"LINEAR SCALE · AUTO RANGE");
    }
    painter.setFont(QFont("Helvetica Neue",9));painter.setPen(QColor("#627b8b"));
    painter.drawText(24,height()-17,"Drag to orbit    Shift + drag to pan    Scroll to zoom    Click to inspect");
    painter.drawText(QRect(width()-250,height()-43,226,24),Qt::AlignRight,QString("Grid spacing  %1 km").arg(worldScale_/1000,0,'g',3));
    // Camera-relative coordinate triad.
    const QPointF origin(width()-48,height()-86);
    for(int i=0;i<3;++i) {
        QVector3D axis(i==0?1:0,i==1?1:0,i==2?1:0);const auto direction=view_.mapVector(axis);
        const QPointF end=origin+QPointF(direction.x()*24,-direction.y()*24);
        const QColor colors[]={QColor("#dc8d80"),QColor("#90bd9b"),QColor("#83a9ca")};
        painter.setPen(QPen(colors[i],1.4));painter.drawLine(origin,end);painter.drawText(end+QPointF(3,-3),QString("XYZ").mid(i,1));
    }
}
void Viewport::mousePressEvent(QMouseEvent* e) {lastMouse_=pressMouse_=e->pos();setFocus();}
void Viewport::mouseMoveEvent(QMouseEvent* e) {
    const QPoint delta=e->pos()-lastMouse_;lastMouse_=e->pos();
    if(e->buttons()&Qt::LeftButton) {
        if(e->modifiers()&Qt::ShiftModifier) {
            const auto inv=view_.inverted();target_+=inv.mapVector(QVector3D(-delta.x(),delta.y(),0))*distance_*0.001f;
        } else {yaw_+=delta.x()*0.35f;pitch_=std::clamp(pitch_+delta.y()*0.35f,-88.f,88.f);}
        update();
    }
}
void Viewport::mouseReleaseEvent(QMouseEvent* e) {
    if(e->button()!=Qt::LeftButton||(e->pos()-pressMouse_).manhattanLength()>4)return;
    double nearest=225;const impact::Particle* found=nullptr;
    for(const auto& p:particles_) {
        bool visible;const auto xy=project(vector(p.position,worldScale_),&visible);if(!visible)continue;
        const auto delta=xy-e->pos();const double d=delta.x()*delta.x()+delta.y()*delta.y();
        if(d<nearest){nearest=d;found=&p;}
    }
    if(found){selected_=found->id;if(onSelect)onSelect(*found);update();}
}
void Viewport::wheelEvent(QWheelEvent* e) {distance_=std::clamp(distance_*std::exp(-e->angleDelta().y()*0.001f),0.3f,500.f);update();}
