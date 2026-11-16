#include <jni.h>
#include "astra.hpp"

extern "C" JNIEXPORT jlong JNICALL Java_com_insdruva_app_AstraNative_create(JNIEnv* env,jobject,jdoubleArray data) {
  jsize n=env->GetArrayLength(data); std::vector<double> v(n);
  env->GetDoubleArrayRegion(data,0,n,v.data());
  if(n<14) return 0;
  auto e=new astra::Engine({v[0],v[1]});
  e->magneticUp=v[2]; e->geo={v[3]==1,v[4],v[5],v[6],v[7],v[8],v[9],v[10]};
  int count=static_cast<int>(v[13]);
  if(count<1 || n!=14+count*9) { delete e; return 0; }
  for(int i=0;i<count;i++) {
    int a=14+i*9;
    e->mesh.triangles.push_back({{{{v[a],v[a+1]},{v[a+2],v[a+3]},{v[a+4],v[a+5]}}},
      {{static_cast<int>(v[a+6]),static_cast<int>(v[a+7]),static_cast<int>(v[a+8])}}});
  }
  e->settings(v[11]==1,v[12]==1);
  return reinterpret_cast<jlong>(e);
}
extern "C" JNIEXPORT jdoubleArray JNICALL Java_com_insdruva_app_AstraNative_event(JNIEnv* env,jobject,jlong handle,jint kind,jdoubleArray data) {
  auto e=reinterpret_cast<astra::Engine*>(handle); if(!e) return nullptr;
  jsize n=env->GetArrayLength(data); std::vector<double> v(n);
  env->GetDoubleArrayRegion(data,0,n,v.data());
  if(kind==0 && n==7) e->motion(v[0],static_cast<int>(v[1]),v[2],v[3],v[4],v[5]==1&&v[6]==1);
  if(kind==1 && n==5) e->gps(v[0],v[1],v[2],v[3],v[4]);
  if(kind==2 && n==2) e->settings(v[0]==1,v[1]==1);
  if(kind==3 && n==1) e->align(v[0]);
  if(kind==4 && n==2) e->anchorAt({v[0],v[1]});
  if(kind==5) e->interrupt();
  if(kind==6 && n==1) e->recoveryDegrees=std::clamp(v[0],15.0,45.0);
  auto out=e->output(); auto result=env->NewDoubleArray(static_cast<jsize>(out.size()));
  env->SetDoubleArrayRegion(result,0,static_cast<jsize>(out.size()),out.data()); return result;
}
extern "C" JNIEXPORT void JNICALL Java_com_insdruva_app_AstraNative_destroy(JNIEnv*,jobject,jlong handle) {
  delete reinterpret_cast<astra::Engine*>(handle);
}
