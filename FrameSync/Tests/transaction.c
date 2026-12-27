#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <stdio.h>
typedef unsigned CGDirectDisplayID;
typedef int CGError;
typedef void *CGDisplayConfigRef, *CGDisplayModeRef;
enum { kCGConfigureForSession=1 };
static unsigned long generation=9;
static int begin, staged, completed, cancelled, fail, invalidate, reject, commitError;
static CGError CGBeginDisplayConfiguration(CGDisplayConfigRef *c){
    begin++; *c=&begin; return reject;
}
static CGError CGConfigureDisplayWithDisplayMode(CGDisplayConfigRef c, CGDirectDisplayID id, CGDisplayModeRef m, void *opts){
    assert(c==&begin && id && m && !opts);
    staged++; if(staged==invalidate) generation++;
    return staged==fail?7:0;
}
static void CGCancelDisplayConfiguration(CGDisplayConfigRef c){assert(c==&begin);cancelled++;}
static CGError CGCompleteDisplayConfiguration(CGDisplayConfigRef c,int scope){
    assert(c==&begin && scope==kCGConfigureForSession);completed++;return commitError;
}
#include "../Source/Apply.h"
int main(void){
    CGDirectDisplayID ids[]={1,2,3,4,5};
    CGDisplayModeRef modes[]={NULL,&fail,&fail,&fail,NULL};
    assert(fs_apply(ids,modes,5,true,false,9,&generation)!=0);
    assert(fs_apply(ids,modes,5,false,true,9,&generation)!=0);
    assert(fs_apply(ids,modes,5,false,false,8,&generation)!=0);
    assert(fs_apply(ids,modes,9,false,false,9,&generation)!=0);
    ids[3]=2; assert(fs_apply(ids,modes,5,false,false,9,&generation)!=0);ids[3]=4;
    assert(!begin && !staged && !completed);
    reject=3; assert(fs_apply(ids,modes,5,false,false,9,&generation)==3);
    assert(!staged && !cancelled && !completed);
    reject=0;fail=2;assert(fs_apply(ids,modes,5,false,false,9,&generation)==7);
    assert(staged==2 && cancelled==1 && !completed);
    fail=0;invalidate=5;assert(fs_apply(ids,modes,5,false,false,9,&generation)!=0);
    assert(staged==5 && cancelled==2 && !completed);
    assert(fs_apply(ids,modes,5,false,false,10,&generation)==0);
    assert(staged==8 && cancelled==2 && completed==1);
    commitError=12;assert(fs_apply(ids,modes,5,false,false,10,&generation)==12);
    assert(staged==11 && cancelled==2 && completed==2);
    // Coordinated setup requests all four modes and leaves the operator desktop alone.
    commitError=0; modes[0]=&fail;
    assert(fs_apply(ids,modes,5,true,false,10,&generation)!=0);
    assert(staged==11 && completed==2);
    assert(fs_apply(ids,modes,5,false,false,10,&generation)==0);
    assert(staged==15 && completed==3);
    invalidate=17;
    assert(fs_apply(ids,modes,5,false,false,10,&generation)!=0);
    assert(staged==17 && cancelled==3 && completed==3);
    puts("Display transaction tests passed (mock driver)");
}
