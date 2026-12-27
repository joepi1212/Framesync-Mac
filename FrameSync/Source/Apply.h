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
