#pragma once
// Portable helpers: warning latch and on-disk copy of the sample log.
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <time.h>
#include "Trend.h"

// Faults stay latched until acknowledged. Warm-up and reference rows are not faults.
static inline bool fs_latches(FSState s,unsigned long gaps,unsigned long seen) {
    return gaps>seen || (s!=FS_COLLECT && s!=FS_REF && s!=FS_MATCH && s!=FS_UNKNOWN);
}
// Creates <home>/Library/Logs/FrameSync/session-<time>-<pid>.csv. NULL on failure.
static inline FILE *fs_autosave_open(const char *home,long stamp,long pid,const char *header) {
    char path[1024];
    if(!home) return NULL;
    const char *parts[]={"/Library","/Library/Logs","/Library/Logs/FrameSync"};
    for(int i=0;i<3;i++){
        if(snprintf(path,sizeof path,"%s%s",home,parts[i])>=(int)sizeof path) return NULL;
        mkdir(path,0700); // An existing directory is fine; fopen reports real failures.
    }
    if(snprintf(path,sizeof path,"%s%s/session-%ld-%ld.csv",home,parts[2],stamp,pid)>=(int)sizeof path) return NULL;
    FILE *f=fopen(path,"w");
    if(f && (fputs(header,f)<0 || fflush(f))){fclose(f);return NULL;}
    return f;
}
