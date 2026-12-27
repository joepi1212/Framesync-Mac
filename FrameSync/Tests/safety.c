#define _DEFAULT_SOURCE // mkdtemp on Linux
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <string.h>
#include <unistd.h>
#include "../Source/Safety.h"
int main(void){
    assert(fs_latches(FS_JUMP,0,0) && fs_latches(FS_GAP,0,0) && fs_latches(FS_DRIFT,0,0));
    assert(fs_latches(FS_COLLECT,1,0));
    assert(!fs_latches(FS_COLLECT,0,0) && !fs_latches(FS_MATCH,2,2) && !fs_latches(FS_REF,0,0));
    char dir[]="/tmp/fsXXXXXX",path[1024],line[64];
    assert(mkdtemp(dir));
    FILE *f=fs_autosave_open(dir,1,2,"a,b\n"); assert(f);
    fputs("1,2\n",f); fflush(f);
    snprintf(path,sizeof path,"%s/Library/Logs/FrameSync/session-1-2.csv",dir);
    FILE *g=fopen(path,"r"); assert(g);
    assert(fgets(line,sizeof line,g) && !strcmp(line,"a,b\n"));
    assert(fgets(line,sizeof line,g) && !strcmp(line,"1,2\n"));
    assert(!fs_autosave_open(NULL,1,2,"x"));
    fclose(g); fclose(f);
    puts("Latch and autosave tests passed");
}
