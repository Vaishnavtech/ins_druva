#include "astra.hpp"
#ifdef _WIN32
#define API __declspec(dllexport)
#else
#define API __attribute__((visibility("default")))
#endif
// Narrow C ABI used by desktop replay. Android uses the identical Engine class.
extern "C" {
API void* astra_create(const double* v, int n) {
  if(!v || n<14 || v[13]<1 || n!=14+static_cast<int>(v[13])*9) return nullptr;
  auto e=new astra::Engine({v[0],v[1]});
  e->magneticUp=v[2]; e->geo={v[3]==1,v[4],v[5],v[6],v[7],v[8],v[9],v[10]};
  for(int i=0;i<static_cast<int>(v[13]);i++) {
    int a=14+i*9;
    e->mesh.triangles.push_back({{{{v[a],v[a+1]},{v[a+2],v[a+3]},{v[a+4],v[a+5]}}},
      {{static_cast<int>(v[a+6]),static_cast<int>(v[a+7]),static_cast<int>(v[a+8])}}});
  }
  e->settings(v[11]==1,v[12]==1); return e;
}
API int astra_event(void* handle,int kind,const double* v,int n,double* out) {
  auto e=static_cast<astra::Engine*>(handle); if(!e || !out) return 0;
  if(kind==0 && n==7) e->motion(v[0],static_cast<int>(v[1]),v[2],v[3],v[4],v[5]==1&&v[6]==1);
  else if(kind==1 && n==5) e->gps(v[0],v[1],v[2],v[3],v[4]);
  else if(kind==2 && n==2) e->settings(v[0]==1,v[1]==1);
  else if(kind==3 && n==1) e->align(v[0]);
  else if(kind==4 && n==2) e->anchorAt({v[0],v[1]});
  else if(kind==5) e->interrupt();
  else if(kind==6 && n==1) e->recoveryDegrees=std::clamp(v[0],15.0,45.0);
  else if(kind!=9) return 0; // 9 reads the current estimate without mutation
  auto result=e->output(); std::copy(result.begin(),result.end(),out); return static_cast<int>(result.size());
}
API void astra_destroy(void* handle) { delete static_cast<astra::Engine*>(handle); }
}
