#pragma once
#include "Timing.h"
// One Core Graphics transaction. In tests these calls are replaced by a fake display driver.
static inline CGError fs_apply(const CGDirectDisplayID ids[], CGDisplayModeRef const modes[],
                               int n, bool locked, bool stale, unsigned long scan,
                               const unsigned long *liveScan) {
    if(locked || stale || !liveScan || scan!=*liveScan || n<2 || n>8) return -1;
    int edits=0;
    for(int i=0;i<n;i++) if(modes[i]) {
        if(!ids[i]) return -1;
        for(int j=0;j<i;j++) if(modes[j] && ids[j]==ids[i]) return -1;
        edits++;
    }
    if(!edits) return -1;
    CGDisplayConfigRef config=NULL;
    CGError err=CGBeginDisplayConfiguration(&config);
    if(err) return err;
    for(int i=0;i<n;i++) if(modes[i]) {
        if(scan!=*liveScan){ CGCancelDisplayConfiguration(config); return -1; }
        err=CGConfigureDisplayWithDisplayMode(config,ids[i],modes[i],NULL);
        if(err){ CGCancelDisplayConfiguration(config); return err; }
    }
    if(scan!=*liveScan){ CGCancelDisplayConfiguration(config); return -1; }
    return CGCompleteDisplayConfiguration(config,kCGConfigureForSession);
}
// Force a timing restart: bounce to alternate modes, then restore originals.
// Setting a display to the mode it already has is often ignored by macOS, and
// one transaction can only keep the last mode requested for each display.
static inline CGError fs_retrain(const CGDirectDisplayID ids[],
                                 CGDisplayModeRef const originals[],
                                 CGDisplayModeRef const alternates[],
                                 int n, bool locked, bool stale, unsigned long scan,
                                 const unsigned long *liveScan) {
    int bounce=0;
    for(int i=0;i<n;i++) if(alternates && alternates[i] && originals && originals[i]) bounce++;
    if(bounce) {
        CGError err=fs_apply(ids,alternates,n,locked,stale,scan,liveScan);
        if(err) {
            fs_apply(ids,originals,n,false,false,scan,liveScan);
            return err;
        }
    }
    return fs_apply(ids,originals,n,locked,stale,scan,liveScan);
}
