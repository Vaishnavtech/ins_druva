#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <deque>
#include <limits>
#include <stdexcept>
#include <vector>

namespace astra {
constexpr double pi = 3.14159265358979323846;
inline double wrap(double a) { return std::atan2(std::sin(a), std::cos(a)); }
struct Point {
  double x=0, y=0;
  Point operator+(Point b) const { return {x+b.x,y+b.y}; }
  Point operator-(Point b) const { return {x-b.x,y-b.y}; }
  Point operator*(double s) const { return {x*s,y*s}; }
  double norm() const { return std::hypot(x,y); }
};
inline Point rotate(Point p, double a) {
  return {p.x*std::cos(a)+p.y*std::sin(a), -p.x*std::sin(a)+p.y*std::cos(a)};
}
inline double cross(Point a, Point b, Point p) { return (b.x-a.x)*(p.y-a.y)-(b.y-a.y)*(p.x-a.x); }
struct Triangle { std::array<Point,3> p; std::array<int,3> neighbours; };
struct Mesh {
  std::vector<Triangle> triangles;
  bool contains(int i, Point p) const {
    const auto& t=triangles[i];
    for(int k=0;k<3;k++) if(cross(t.p[k],t.p[(k+1)%3],p)<-1e-7) return false;
    return true;
  }
  bool contains(Point p) const {
    for(size_t i=0;i<triangles.size();i++) if(contains(static_cast<int>(i),p)) return true;
    return false;
  }
  bool clip(int i, Point a, Point b, double& lo, double& hi) const {
    lo=0; hi=1;
    const auto& t=triangles[i];
    for(int k=0;k<3;k++) {
      double s=cross(t.p[k],t.p[(k+1)%3],a)+1e-7;
      double e=cross(t.p[k],t.p[(k+1)%3],b)+1e-7;
      if(s<0 && e<0) return false;
      if(s<0) lo=std::max(lo,s/(s-e));
      if(e<0) hi=std::min(hi,s/(s-e));
      if(lo>hi) return false;
    }
    return true;
  }
  bool segment(Point a, Point b) const {
    std::vector<int> queue;
    std::vector<bool> visited(triangles.size(),false);
    for(size_t i=0;i<triangles.size();i++) if(contains(static_cast<int>(i),a)) {
      queue.push_back(static_cast<int>(i)); visited[i]=true;
    }
    for(size_t q=0;q<queue.size();q++) {
      int i=queue[q];
      if(contains(i,b)) return true;
      double lo,hi;
      if(!clip(i,a,b,lo,hi)) continue;
      for(int n:triangles[i].neighbours) {
        if(n<0 || n>=static_cast<int>(triangles.size()) || visited[n]) continue;
        double nl,nh;
        if(clip(n,a,b,nl,nh) && lo<=nh+1e-10 && nl<=hi+1e-10) {
          visited[n]=true; queue.push_back(n);
        }
      }
    }
    return false;
  }
};
struct Geo {
  bool valid=false;
  double lat=0,lon=0,c=1,s=0,east=0,north=0,rms=1;
  static std::array<double,3> ecef(double lat, double lon) {
    lat*=pi/180; lon*=pi/180;
    const double n=6378137.0/std::sqrt(1-0.00669437999014*std::sin(lat)*std::sin(lat));
    return {n*std::cos(lat)*std::cos(lon),n*std::cos(lat)*std::sin(lon),n*(1-0.00669437999014)*std::sin(lat)};
  }
  Point project(double latitude, double longitude) const {
    auto a=ecef(lat,lon), b=ecef(latitude,longitude);
    double la=lat*pi/180,lo=lon*pi/180;
    double x=b[0]-a[0], y=b[1]-a[1], z=b[2]-a[2];
    double e=-std::sin(lo)*x+std::cos(lo)*y-east;
    double n=-std::sin(la)*std::cos(lo)*x-std::sin(la)*std::sin(lo)*y+std::cos(la)*z-north;
    return {c*e+s*n,-s*e+c*n};
  }
  double up() const { return std::atan2(-s,c); }
};
struct Sample { double t; Point p, raw; double distance; };
struct Hypothesis { Point p; double yaw=0, scale=1, weight=1; };

// Deterministic bounded hypotheses. Spread is a qualitative dispersion, not a
// calibrated confidence radius. No route/destination enters this estimator.
class Engine {
 public:
  Mesh mesh;
  Geo geo;
  Point position,rawPosition,gpsPoint;
  double yaw=0,walked=0,spread=.5,phone=nan(),course=nan(),gpsAccuracy=0;
  bool aligned=false,uncertain=false,recovering=false,gpsEnabled=false,mapEnabled=true;
  int gpsState=0,corrections=0; // 0 off, 1 waiting, 2 active, 3 weak, 4 disagreement
  double magneticUp=nan();
  double recoveryDegrees=30; // bounded action for offline policy experiments
  std::deque<Sample> history;
  static double nan() { return std::numeric_limits<double>::quiet_NaN(); }

  explicit Engine(Point start):position(start),anchor(start) {}
  void settings(bool gps, bool recovery) {
    if(gps!=gpsEnabled) { gpsState=gps?1:0; lastGps=-1; gpsBaseline=false; }
    if(recovery!=mapEnabled) { mapEnabled=recovery; reseed(); steps.clear(); anchor=position; anchorYaw=yaw; }
    gpsEnabled=gps;
  }
  void align(double angle) {
    if(!std::isfinite(angle)) return;
    yaw=wrap(angle); aligned=true; uncertain=gap;
    reseed(); anchor=position; anchorYaw=yaw; steps.clear(); history.clear(); gpsBaseline=false;
  }
  void anchorAt(Point p) {
    if(!mesh.contains(p)) return;
    position=p; anchor=p; anchorYaw=yaw; gap=false; uncertain=false; recovering=false;
    history.clear(); steps.clear(); gpsBaseline=false; lastMotion=-1; reseed();
  }
  void interrupt() {
    gap=true; uncertain=true; aligned=false; lastMotion=-1; epoch=-1;
    gpsBaseline=false; history.clear(); steps.clear(); particles.clear();
  }
  void motion(double t, int ep, double vx, double vy, double rawPhone, bool magnetic) {
    if(t<=lastPacket) return;
    if(epoch!=-1 && epoch!=ep) interrupt();
    epoch=ep; lastPacket=t;
    if(!aligned && magnetic && std::isfinite(magneticUp) && !gap) align(-magneticUp*pi/180);
    phone=aligned&&std::isfinite(rawPhone)?wrap(rawPhone+yaw):nan();
    if(!std::isfinite(vx)||!std::isfinite(vy)) return;
    double dt=lastMotion<0?0:t-lastMotion; lastMotion=t;
    if(dt<=0) { remember(t); return; }
    if(dt>.3) { gap=true; uncertain=true; gpsBaseline=false; history.clear(); steps.clear(); return; }
    Point delta{vx*dt,vy*dt};
    if(delta.norm()>.9) { gap=true; uncertain=true; return; }
    rawPosition=rawPosition+delta; walked+=delta.norm();
    if(aligned) {
      auto old=position;
      if(particles.empty()) reseed();
      steps.push_back(delta);
      std::vector<Hypothesis> next;
      for(auto p:particles) {
        auto candidate=p.p+rotate(delta,p.yaw)*p.scale;
        if(!mapEnabled || mesh.segment(p.p,candidate)) { p.p=candidate; next.push_back(p); }
      }
      particles=std::move(next);
      recovering=particles.empty() && mapEnabled;
      if(recovering) recover();
      if(particles.empty()) { position=position+rotate(delta,yaw); uncertain=true; spread=std::min(20.0,spread+delta.norm()); }
      else select();
      if(delta.norm()/dt>.25) course=wrap(std::atan2(delta.x,delta.y)+yaw);
      if((position-old-rotate(delta,yaw)).norm()>.7) corrections++;
      if(steps.size()>=80 && !uncertain) { anchor=position; anchorYaw=yaw; steps.clear(); reseed(); }
      // Keep failures bounded; never claim an unobserved interval was recovered.
      if(steps.size()>160) { anchor=position; steps.clear(); gap=true; }
    } else { uncertain=true; spread=std::min(20.0,spread+delta.norm()*.1); }
    if(gpsEnabled && lastGps>=0 && t-lastGps>5) gpsState=3;
    remember(t);
  }
  void gps(double t,double latitude,double longitude,double accuracy,double now) {
    if(!gpsEnabled || !geo.valid || t<=lastGps || now-t>2 || t>now+.1) return;
    if(!std::isfinite(accuracy)||accuracy<=0||accuracy>15 || !std::isfinite(latitude)||!std::isfinite(longitude)) { gpsState=3; return; }
    // Require a motion snapshot at the measurement time. Future and old fixes
    // never silently correct a pose in a different time/frame.
    if(history.empty() || t<history.front().t || t>history.back().t+.2) { gpsState=1; return; }
    const Sample* at=&history.front();
    for(const auto& h:history) { if(h.t>t) break; at=&h; }
    if(std::abs(at->t-t)>.25) { gpsState=1; return; }
    auto fix=geo.project(latitude,longitude);
    gpsPoint=fix; gpsAccuracy=accuracy; lastGps=t;
    double allowance = !aligned && gpsBaseline ? std::max(0.0,at->distance-baselineDistance) : 0;
    if((fix-at->p).norm()>std::max(15.0,accuracy*3)+allowance) { gpsState=4; return; }
    gpsState=2;
    if(gpsBaseline && t-baselineTime>=3) {
      Point d=fix-baselineGps, raw=at->raw-baselineRaw;
      double length=at->distance-baselineDistance;
      if(d.norm()>std::max(6.0,2*(accuracy+baselineAccuracy)) && raw.norm()>4 && raw.norm()>length*.85) {
        double measured=wrap(std::atan2(d.x,d.y)-std::atan2(raw.x,raw.y));
        double change=aligned?wrap(measured-yaw)*.2:0;
        yaw=aligned?wrap(yaw+change):measured;
        aligned=true;
        // Position alignment below remains uncertainty weighted.
        reseed(); steps.clear(); anchor=position; anchorYaw=yaw;
      }
      if(t-baselineTime>45 || raw.norm()<length*.65) gpsBaseline=false;
    }
    if(!gpsBaseline) {
      baselineGps=fix; baselineRaw=at->raw; baselineDistance=at->distance;
      baselineTime=t; baselineAccuracy=accuracy; gpsBaseline=true;
    }
    // Conservative delayed residual update: evaluate against historical pose,
    // then translate current hypotheses. Cap each correction and retain topology.
    Point residual=fix-at->p;
    double sigma=std::hypot(std::max(2.0,accuracy/1.51),geo.rms);
    double gain=std::clamp(spread*spread/(spread*spread+sigma*sigma),.01,.2);
    auto correction=residual*gain;
    if(correction.norm()>1) correction=correction*(1/correction.norm());
    auto candidate=position+correction;
    if(!mapEnabled || mesh.segment(position,candidate)) {
      position=candidate;
      if(correction.norm()>.25) corrections++;
      anchor=position; anchorYaw=yaw; steps.clear(); reseed();
      if(accuracy<5 && residual.norm()<4) gap=false;
    }
    uncertain=gap || !aligned || spread>2;
  }
  std::vector<double> output() const {
    return {position.x,position.y,aligned?1.0:0.0,uncertain?1.0:0.0,spread,walked,
      phone,course,gpsPoint.x,gpsPoint.y,gpsAccuracy,static_cast<double>(gpsState),
      static_cast<double>(corrections),recovering?1.0:0.0,geo.valid?geo.up():nan()};
  }
 private:
  std::vector<Hypothesis> particles;
  std::deque<Point> steps;
  Point anchor,baselineGps,baselineRaw;
  double lastMotion=-1,lastPacket=-1,lastGps=-1,baselineTime=0,baselineAccuracy=0,baselineDistance=0,anchorYaw=0;
  int epoch=-1;
  bool gap=false,gpsBaseline=false;
  void remember(double t) {
    history.push_back({t,position,rawPosition,walked});
    while(history.size()>150) history.pop_front();
  }
  void reseed() {
    particles.clear();
    for(int i=-4;i<=4;i++) for(int j=-1;j<=1;j++)
      particles.push_back({position,wrap(yaw+i*pi/180),1+j*.03,std::exp(-i*i/8.0-j*j*.5)});
  }
  void recover() {
    const int width=static_cast<int>(std::clamp(recoveryDegrees,15.0,45.0));
    for(int i=-width;i<=width;i+=3) for(double scale:{.85,1.0,1.15}) {
      Hypothesis p{anchor,wrap(anchorYaw+i*pi/180),scale,std::exp(-i*i/200.0)};
      bool valid=true;
      for(auto delta:steps) {
        auto next=p.p+rotate(delta,p.yaw)*p.scale;
        if(!mesh.segment(p.p,next)) { valid=false; break; }
        p.p=next;
      }
      if(valid) particles.push_back(p);
    }
  }
  void select() {
    auto best=std::max_element(particles.begin(),particles.end(),[](auto a,auto b){return a.weight<b.weight;});
    position=best->p; yaw=best->yaw;
    double sum=0,var=0,other=0;
    for(auto p:particles) {
      sum+=p.weight; var+=p.weight*std::pow((p.p-position).norm(),2);
      if(!mesh.segment(position,p.p)) other+=p.weight;
    }
    spread=std::max(.5,std::sqrt(var/std::max(1e-9,sum)));
    uncertain=gap || spread>2 || other>sum*.2;
    // Wide retrospective search remains visibly uncertain until fresh evidence.
    if(recovering) { uncertain=true; corrections++; }
  }
};
}
