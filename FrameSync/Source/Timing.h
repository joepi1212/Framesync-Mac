#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __wasm__
#include <stddef.h>
#define isfinite __builtin_isfinite
#define fabs __builtin_fabs
#define floor __builtin_floor
#define NAN __builtin_nan("")
#else
#include <math.h>
#include <stdio.h>
#endif

// macOS rates are sometimes rounded 59.94 vs 60000/1001. Never group 59.94 with 60.
static inline bool fs_known(double r) { return isfinite(r) && r >= 1 && r <= 1000; }
static inline bool fs_equal(double a,double b) {
    return fs_known(a) && fs_known(b) && fabs(a-b) <= .005;
}
typedef struct { double hz; size_t w,h,pw,ph; uint32_t flags; } Mode;
static inline bool fs_compatible(Mode current, Mode option, double target) {
    return fs_known(current.hz) && fs_equal(option.hz,target) &&
           current.w && current.h && current.w == option.w && current.h == option.h &&
           current.pw == option.pw && current.ph == option.ph && current.flags == option.flags;
}
typedef struct {
    double start, last, rate;
    unsigned long intervals, gaps;
} Clock;
static inline void fs_push(Clock *c,double t,double nominal) {
    if(!isfinite(t) || t <= 0 || t == c->last) return;
    double dt = t - c->last;
    if (!c->last || dt < 0 || dt > .5) {
        *c = (Clock){.start=t,.last=t,.gaps=c->gaps+(c->last>0)};
        return;
    }
    if (fs_known(nominal) && dt*nominal > 1.5) {
        c->gaps++;
        c->start=t; c->intervals=0; c->rate=0;
    } else {
        c->intervals++;
        if (t-c->start >= 1.0) {
            c->rate=c->intervals/(t-c->start);
            c->intervals=0; c->start=t;
        }
    }
    c->last=t;
}
static inline bool fs_fresh(Clock c,double now) {
    return isfinite(now) && c.last>0 && now-c.last<=.25 && c.last-now<=.15;
}
typedef enum { UNKNOWN, DIFFERENT, WAITING, UNSTABLE, REFERENCE, COMPARABLE } Check;
static inline Check fs_check(double hz, double ref,Clock c,Clock r,double now,bool isRef) {
    if (!fs_known(hz) || !fs_known(ref)) return UNKNOWN;
    if (!fs_equal(hz,ref)) return DIFFERENT;
    if (!fs_fresh(c,now) || !fs_fresh(r,now) || !c.rate || !r.rate) return WAITING;
    if (fabs(c.rate-hz)>.025 || fabs(r.rate-ref)>.025) return UNSTABLE;
    return isRef ? REFERENCE : COMPARABLE;
}
// Signed circular distance between predicted refreshes. A whole frame is invisible.
static inline double fs_offset(double t,double base,double hz) {
    if (!fs_known(hz)) return NAN;
    double cycles=(t-base)*hz;
    return (cycles-floor(cycles+.5))*1000./hz;
}
static inline const char *fs_status(Check k) {
    const char *s[]={"Rate unknown","Rate mismatch","Collecting","Check cadence","Reference","Rate matched"};
    return s[k];
}
#define FS_HISTORY 60
typedef struct { double ms[FS_HISTORY]; unsigned head,count; } History;
static inline void fs_add(History *h,double ms) {
    h->ms[h->head]=ms; h->head=(h->head+1)%FS_HISTORY;
    if(h->count<FS_HISTORY) h->count++;
}
static inline double fs_point(const History *h,unsigned i) {
    if(i>=h->count) return NAN;
    return h->ms[(h->head+FS_HISTORY-h->count+i)%FS_HISTORY];
}
