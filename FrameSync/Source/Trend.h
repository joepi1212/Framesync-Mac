#pragma once
#include "Timing.h"

// Compare predicted display-link times, never pixel data or electrical timing.
// Fit unwrapped offsets using actual elapsed seconds over the last 30 observations.
enum { FS_WINDOW=30, FS_WARM=8 };
typedef struct {
    double time[FS_WINDOW],y[FS_WINDOW],prev,hz;
    unsigned n;
    unsigned long gaps,refGaps;
} Trend;
typedef enum { FS_COLLECT, FS_REF, FS_MATCH, FS_OFFSET, FS_DRIFT, FS_JUMP, FS_RATE,
               FS_UNKNOWN, FS_CADENCE, FS_STALE, FS_REF_LOST, FS_GAP, FS_MISSING } FSState;
typedef struct { double ms,usPerSec; FSState state; } Reading;
static inline const char *fs_reason(FSState state){
    const char *names[]={"Collecting","Reference","Rate matched","Offset > 1 ms","Drift","Phase step",
                        "Rate mismatch","Rate unknown","Check cadence","Stale samples","Reference lost",
                        "Sample gap","Disconnected"};
    return names[state];
}
static inline bool fs_alert(FSState state) {
    return state!=FS_REF && state!=FS_MATCH;
}
static inline void fs_clear(Trend *tr){tr->n=0;tr->hz=0;}
static inline Reading fs_reading(Trend *tr,Clock c,Clock r,double hz,double refHz,
                                 double now,bool isRef,bool connected,bool refConnected,bool advance){
    Trend local;
    if(!advance){local=*tr;tr=&local;}
    Reading out={NAN,NAN,FS_COLLECT};
    Check check=fs_check(hz,refHz,c,r,now,isRef);
    if(!connected) out.state=FS_MISSING;
    else if(!refConnected || (r.last && !fs_fresh(r,now))) out.state=FS_REF_LOST;
    else if(c.last && !fs_fresh(c,now)) out.state=FS_STALE;
    else if(check==UNKNOWN) out.state=FS_UNKNOWN;
    else if(check==DIFFERENT) out.state=FS_RATE;
    else if(check==UNSTABLE) out.state=FS_CADENCE;
    else if(tr->hz && (tr->gaps!=c.gaps || tr->refGaps!=r.gaps)) out.state=FS_GAP;
    else if(check==REFERENCE || check==COMPARABLE) {
        out.ms=fs_offset(c.last,r.last,refHz);
        out.state=isRef?FS_REF:FS_MATCH;
    }
    tr->gaps=c.gaps; tr->refGaps=r.gaps;
    if(!isfinite(out.ms)){fs_clear(tr);return out;}
    if(tr->hz!=refHz || (tr->n && (now<=tr->time[tr->n-1] || now-tr->time[tr->n-1]>2.5))) tr->n=0;
    tr->hz=refHz;
    if(isRef) return out;
    double point=out.ms;
    if(tr->n) {
        double step=fs_offset(out.ms/1000.,tr->prev/1000.,refHz);
        if(fabs(step)>1.5){tr->n=0;out.state=FS_JUMP;}
        else point=tr->y[tr->n-1]+step;
    }
    tr->prev=out.ms;
    if(tr->n==FS_WINDOW){
        for(unsigned i=1;i<FS_WINDOW;i++){tr->time[i-1]=tr->time[i];tr->y[i-1]=tr->y[i];}
        tr->n--;
    }
    tr->time[tr->n]=now;tr->y[tr->n++]=point;
    if(tr->n>=FS_WARM && now-tr->time[0]>=6.5){
        double sx=0,sy=0,xx=0,xy=0;
        for(unsigned i=0;i<tr->n;i++){
            double x=tr->time[i]-tr->time[0],y=tr->y[i];
            sx+=x;sy+=y;xx+=x*x;xy+=x*y;
        }
        double den=tr->n*xx-sx*sx;
        if(den>0) out.usPerSec=1000.*(tr->n*xy-sx*sy)/den;
    }
    if(out.state!=FS_JUMP) {
        if(fabs(out.usPerSec)>=25.)out.state=FS_DRIFT;
        else if(fabs(out.ms)>1.)out.state=FS_OFFSET;
    }
    return out;
}
