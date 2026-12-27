#include "../Source/Trend.h"
#ifdef __wasm__
void *memset(void *p,int v,size_t n){unsigned char *o=p;while(n--)*o++=(unsigned char)v;return p;}
void *memcpy(void *p,const void *s,size_t n){unsigned char *o=p;const unsigned char *i=s;while(n--)*o++=*i++;return p;}
#endif
typedef struct {
    Clock c; Trend tr; Reading out;
    double hz,next,ppm; int connected;
} Port;
static Port ports[4];
static double now;
static int reference;
static void clearAll(void){for(int j=0;j<4;j++)fs_clear(&ports[j].tr);}
void reset(void){now=100;reference=0;for(int i=0;i<4;i++)ports[i]=(Port){0};}
void configure(int i,double hz,double offsetMs,double delayPPM,int connected){
    if((unsigned)i>=4 || !fs_known(hz) || !isfinite(offsetMs) || fabs(offsetMs)>50 ||
       !isfinite(delayPPM) || fabs(delayPPM)>1000)return;
    Port *a=ports+i;
    *a=(Port){.hz=hz,.next=now+offsetMs/1000.,.ppm=delayPPM,.connected=connected};
    while(a->next<now)a->next+=1./hz;
    if(i==reference)clearAll();
}
void ref(int i){if((unsigned)i<4){reference=i;clearAll();}}
void plug(int i,int on){
    if((unsigned)i>=4)return;
    Port *a=ports+i;
    if(on && !a->connected && fs_known(a->hz)){
        double step=(1.+a->ppm/1e6)/a->hz;
        a->next+=floor((now-a->next)/step+1)*step;
        a->c=(Clock){0};
    }
    a->connected=on;fs_clear(&a->tr);if(i==reference)clearAll();
}
void skip(int i){if((unsigned)i<4 && fs_known(ports[i].hz))ports[i].next+=1./ports[i].hz;}
void advance(void){
    now+=1;
    for(int i=0;i<4;i++){
        Port *p=ports+i;
        if(!p->connected || !fs_known(p->hz))continue;
        while(p->next<=now){
            fs_push(&p->c,p->next,p->hz);
            p->next+=(1.+p->ppm/1e6)/p->hz;
        }
    }
    Port *r=ports+reference;
    for(int i=0;i<4;i++){
        Port *p=ports+i;
        p->out=fs_reading(&p->tr,p->c,r->c,p->hz,r->hz,now,i==reference,p->connected,r->connected,true);
    }
}
double value(int i,int field){
    if((unsigned)i>=4)return NAN;
    Port *p=ports+i;
    switch(field){
        case 0:return p->out.state;
        case 1:return p->out.ms;
        case 2:return p->out.usPerSec;
        case 3:return (p->connected && p->c.rate)?p->c.rate:NAN;
        case 4:return p->c.gaps;
        default:return NAN;
    }
}
