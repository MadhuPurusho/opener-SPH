#include "impact/gravity.hpp"
#include "parallel.hpp"
#include <algorithm>
#include <array>
#include <cmath>
#include <numeric>
#include <stdexcept>
#include <vector>

namespace impact {
std::string gravityName(GravityMode m) {
    switch(m) { case GravityMode::None:return "none"; case GravityMode::Direct:return "direct";
                case GravityMode::Tree:return "tree"; }
    throw std::invalid_argument("Invalid gravity mode");
}
GravityMode parseGravity(const std::string& s) {
    if(s=="none") return GravityMode::None;
    if(s=="direct") return GravityMode::Direct;
    if(s=="tree") return GravityMode::Tree;
    throw std::invalid_argument("Gravity must be none, direct or tree");
}
namespace {
struct Node {
    Vec3 center, com;
    double half{}, mass{};
    std::array<int,8> children{-1,-1,-1,-1,-1,-1,-1,-1};
    std::vector<std::size_t> members;
    bool leaf=true;
};
class Octree {
    std::span<Particle> p_;
    std::vector<Node> nodes_;
    double G_, eps2_, theta_;
    int build(std::vector<std::size_t> ids, Vec3 center, double half, int depth) {
        const int index=static_cast<int>(nodes_.size());
        nodes_.push_back({});
        Node n; n.center=center; n.half=half;
        for (auto i:ids) { n.mass+=p_[i].mass; n.com+=(p_[i].position-center)*p_[i].mass; }
        n.com=center+n.com/n.mass;
        if (ids.size()<=8 || depth>=40 || half<=std::sqrt(eps2_)*1e-8) n.members=std::move(ids);
        else {
            n.leaf=false;
            std::array<std::vector<std::size_t>,8> groups;
            for(auto i:ids) {
                const auto r=p_[i].position;
                const int oct=(r.x>=center.x?1:0)|(r.y>=center.y?2:0)|(r.z>=center.z?4:0);
                groups[oct].push_back(i);
            }
            for(int k=0;k<8;++k) if(!groups[k].empty()) {
                Vec3 offset{(k&1)?half/2:-half/2,(k&2)?half/2:-half/2,(k&4)?half/2:-half/2};
                n.children[k]=build(std::move(groups[k]),center+offset,half/2,depth+1);
            }
        }
        nodes_[index]=std::move(n);
        return index;
    }
    void addMass(std::size_t i, Vec3 center, double mass) {
        const Vec3 r=center-p_[i].position;
        const double inverse=1/std::sqrt(r.norm2()+eps2_);
        p_[i].acceleration+=r*(G_*mass*inverse*inverse*inverse);
        p_[i].potential-=G_*mass*inverse;
    }
    void walk(std::size_t i,int node) {
        const auto& n=nodes_[node];
        if(n.leaf) { for(auto j:n.members) if(j!=i) addMass(i,p_[j].position,p_[j].mass); return; }
        const Vec3 d=p_[i].position-n.center, r=n.com-p_[i].position;
        const bool contains=std::abs(d.x)<=n.half && std::abs(d.y)<=n.half && std::abs(d.z)<=n.half;
        if(!contains && 4*n.half*n.half<theta_*theta_*r.norm2()) addMass(i,n.com,n.mass);
        else for(int c:n.children) if(c>=0) walk(i,c);
    }
public:
    Octree(std::span<Particle> p,double G,double eps,double theta):p_(p),G_(G),eps2_(eps*eps),theta_(theta) {
        if(p.empty()) return;
        Vec3 low=p[0].position, high=low;
        for(const auto& a:p) {
            low={std::min(low.x,a.position.x),std::min(low.y,a.position.y),std::min(low.z,a.position.z)};
            high={std::max(high.x,a.position.x),std::max(high.y,a.position.y),std::max(high.z,a.position.z)};
        }
        const Vec3 extent=high-low;
        const double half=0.500001*std::max({extent.x,extent.y,extent.z,eps});
        std::vector<std::size_t> ids(p.size()); std::iota(ids.begin(),ids.end(),0);
        build(std::move(ids),low+extent*0.5,half,0);
        parallelParticles(p.size(),[&](std::size_t i) { walk(i,0); });
    }
};
}
void addGravity(std::span<Particle> p,GravityMode mode,double G,double eps,double theta) {
    if (!(G>=0) || !std::isfinite(G) || !(eps>0) || !std::isfinite(eps) ||
        !(theta>=0) || !std::isfinite(theta)) throw std::invalid_argument("Invalid gravity parameters");
    for(auto& a:p) a.potential=0;
    if(mode==GravityMode::None || G==0) return;
    if(mode==GravityMode::Tree) { Octree tree(p,G,eps,theta); return; }
    if(mode!=GravityMode::Direct) throw std::invalid_argument("Invalid gravity mode");
    parallelParticles(p.size(),[&](std::size_t i) {
        auto& target=p[i];
        for(std::size_t j=0;j<p.size();++j) {
            if(j==i) continue;
            const Vec3 r=p[j].position-target.position;
            const double inv=1/std::sqrt(r.norm2()+eps*eps), f=G*inv*inv*inv;
            target.acceleration+=r*(p[j].mass*f);
            target.potential-=G*p[j].mass*inv;
        }
    });
}
}
