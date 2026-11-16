#include "astra.hpp"
#include <cassert>
#include <iostream>
using namespace astra;
Mesh rectangle(double x=0,double y=0,double w=20,double h=20) {
  Mesh m;
  m.triangles={
    {{{{x,y},{x+w,y},{x+w,y+h}}},{{-1,-1,1}}},
    {{{{x,y},{x+w,y+h},{x,y+h}}},{{0,-1,-1}}}};
  return m;
}
int main() {
  auto mesh=rectangle();
  assert(mesh.segment({1,1},{19,19}));
  assert(!mesh.segment({1,1},{21,19}));
  auto island=rectangle(30,0);
  mesh.triangles.insert(mesh.triangles.end(),island.triangles.begin(),island.triangles.end());
  assert(!mesh.segment({1,1},{35,5}));

  Engine e({1,1}); e.mesh=rectangle(); e.align(0); e.settings(false,false);
  for(int i=0;i<=100;i++) e.motion(i*.1,0,1,0,0,false);
  assert(std::abs(e.position.x-11)<1e-7);
  assert(std::abs(e.walked-10)<1e-7);
  auto accepted=e.position; e.settings(true,true);
  assert((accepted-e.position).norm()<1e-9); // toggles preserve accepted state
  e.settings(false,false);
  e.motion(12,0,1,0,0,false);
  assert((accepted-e.position).norm()<1e-9 && e.uncertain); // no integration over gap

  Engine wall({19.5,1}); wall.mesh=rectangle(); wall.align(0);
  for(int i=0;i<=20;i++) wall.motion(i*.1,0,1,0,0,false);
  assert(wall.uncertain); assert(wall.walked>1.9); // history continues, no frozen wall veto
  wall.settings(false,false); double before=wall.position.x;
  wall.motion(2.1,0,1,0,0,false); assert(wall.position.x>before);

  Geo geo{true,0,0,1,0,0,0,1};
  assert(geo.project(0,0).norm()<1e-9);
  assert(std::abs(geo.project(0,.00001).x-1.1131949079)<1e-6);
  geo.c=0; geo.s=-1;
  assert(std::abs(geo.up()-pi/2)<1e-9);
  assert(std::abs(geo.project(0,.00001).y-1.1131949079)<1e-6);
  Engine gps({1,1}); gps.mesh=rectangle(); gps.geo={true,0,0,1,0,0,0,1};
  gps.align(0); gps.settings(true,false);
  for(int i=0;i<20;i++) gps.motion(i*.1,0,0,0,0,false);
  auto initial=gps.position;
  gps.gps(.5,0,0,2,10); assert((gps.position-initial).norm()<1e-9); // stale
  gps.settings(false,false); gps.gps(1.8,0,0,2,1.9);
  assert((gps.position-initial).norm()<1e-9); // off
  gps.settings(true,false); gps.gps(1.8,0,0,2,1.9);
  assert(gps.position.norm()<initial.norm());
  auto once=gps.position; gps.gps(1.8,0,0,2,1.9);
  assert((gps.position-once).norm()<1e-9); // duplicate
  Engine heading({1,1}); heading.mesh=rectangle(); heading.geo={true,0,0,1,0,0,0,.1};
  heading.settings(true,false);
  heading.motion(0,0,0,0,0,false);
  heading.gps(0,1/110574.2758,1/111319.4908,1,0);
  assert(!heading.aligned); // stationary GPS never invents phone orientation
  for(int i=1;i<=100;i++) heading.motion(i*.1,0,1,0,0,false);
  heading.gps(10,11/110574.2758,1/111319.4908,1,10);
  assert(heading.aligned && std::abs(wrap(heading.yaw+pi/2))<.01);
  Engine drift({1,19.6}); drift.mesh=rectangle(); drift.align(0);
  for(int i=0;i<=100;i++) drift.motion(i*.1,0,1,.1,0,false);
  assert(drift.mesh.contains(drift.position));
  assert(drift.position.x>8); // small heading error is recoverable without reanchoring
  std::cout << "ASTRA geometry, toggles, gap, wall recovery, WGS84, stale/disabled/duplicate GPS passed\n";
}
