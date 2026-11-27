#pragma once
#include "impact/vec3.hpp"
#include <numbers>
#include <stdexcept>

namespace impact {
// Three-dimensional cubic spline, support radius 2h, integral W dV = 1.
class CubicSpline {
    double h_, scale_;
public:
    explicit CubicSpline(double h) : h_(h), scale_(1/(std::numbers::pi*h*h*h)) {
        if (!(h>0) || !std::isfinite(h)) throw std::invalid_argument("Kernel h must be positive and finite");
    }
    double value(double r) const {
        const double q=std::abs(r)/h_;
        if (q>=2) return 0;
        if (q<1) return scale_*(1-1.5*q*q+0.75*q*q*q);
        return scale_*0.25*std::pow(2-q,3);
    }
    Vec3 gradient(Vec3 rij) const {
        const double r=rij.norm(), q=r/h_;
        if (r==0 || q>=2) return {};
        const double df=q<1 ? -3*q+2.25*q*q : -0.75*(2-q)*(2-q);
        return rij*(scale_*df/(h_*r));
    }
};
}
