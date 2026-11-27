#pragma once
#include <cmath>
#include <ostream>

namespace impact {
struct Vec3 {
    double x{}, y{}, z{};
    constexpr Vec3 operator+(Vec3 b) const { return {x+b.x, y+b.y, z+b.z}; }
    constexpr Vec3 operator-(Vec3 b) const { return {x-b.x, y-b.y, z-b.z}; }
    constexpr Vec3 operator-() const { return {-x,-y,-z}; }
    constexpr Vec3 operator*(double s) const { return {x*s,y*s,z*s}; }
    constexpr Vec3 operator/(double s) const { return {x/s,y/s,z/s}; }
    constexpr Vec3& operator+=(Vec3 b) { x+=b.x; y+=b.y; z+=b.z; return *this; }
    constexpr Vec3& operator-=(Vec3 b) { x-=b.x; y-=b.y; z-=b.z; return *this; }
    constexpr double dot(Vec3 b) const { return x*b.x+y*b.y+z*b.z; }
    constexpr Vec3 cross(Vec3 b) const { return {y*b.z-z*b.y,z*b.x-x*b.z,x*b.y-y*b.x}; }
    constexpr double norm2() const { return dot(*this); }
    double norm() const { return std::sqrt(norm2()); }
    bool finite() const { return std::isfinite(x)&&std::isfinite(y)&&std::isfinite(z); }
};
inline constexpr Vec3 operator*(double s, Vec3 v) { return v*s; }
inline std::ostream& operator<<(std::ostream& o, Vec3 v) { return o<<v.x<<' '<<v.y<<' '<<v.z; }
}
