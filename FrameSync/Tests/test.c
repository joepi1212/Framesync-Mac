#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../Source/Timing.h"
#include <assert.h>
#define TRY(x) do { assert(x); checks++; } while(0)
int main(void) {
    unsigned checks=0;
    TRY(!fs_equal(60,59.94)); TRY(fs_equal(60000./1001,59.94)); TRY(!fs_equal(0,0));
    TRY(!fs_known(NAN)); TRY(!fs_known(INFINITY)); TRY(!fs_equal(23.976,24));
    Mode m={60,3840,2160,3840,2160,1}, n=m;
    n.hz=59.94; TRY(fs_compatible(m,n,60000./1001)); TRY(!fs_compatible(m,n,60));
    n.pw=4096; TRY(!fs_compatible(m,n,59.94)); n.pw=m.pw;
    n.flags=9; TRY(!fs_compatible(m,n,59.94)); n.flags=1;
    n.w=1920; TRY(!fs_compatible(m,n,59.94));
    double rates[]={24,25,30,50,60000./1001,60,120};
    for (unsigned f=0;f<sizeof(rates)/sizeof(double);f++) {
        double hz=rates[f];
        Clock c={0},r={0};
        for(int frame=0;frame<3600;frame++){
            double t=40000+frame/hz;
            fs_push(&r,t,hz); fs_push(&c,t+.002,hz);
        }
        TRY(fabs(c.rate-hz)<.00001); TRY(c.gaps==0);
        TRY(fs_check(hz,hz,c,r,c.last,0)==COMPARABLE);
        TRY(fs_check(hz,hz,r,r,r.last,1)==REFERENCE);
        TRY(fs_check(hz,hz,c,r,c.last+1,0)==WAITING);
        TRY(fs_check(hz,0,c,r,c.last,0)==UNKNOWN);
        TRY(fs_check(hz,hz+1,c,r,c.last,0)==DIFFERENT);
        TRY(fabs(fs_offset(c.last,r.last+20/hz,hz)-2)<.00001);
        TRY(fabs(fs_offset(r.last,c.last-1/hz,hz)+2)<.00001);
        TRY(fabs(fs_offset(r.last+1/hz,r.last,hz))<.00001);
        fs_push(&c,c.last+2/hz,hz); TRY(!c.rate && c.gaps==1);
        fs_push(&c,c.last+1,hz); TRY(!c.rate && c.gaps==2);
        fs_push(&c, c.last-1,hz); TRY(!c.rate && c.gaps==3);
    }
    Clock c={.last=100,.rate=59.94};
    TRY(fs_check(60,60,c,c,100,0)==UNSTABLE);
    TRY(!fs_fresh(c,99)); TRY(isnan(fs_offset(1,1,0)));
    History h={0};
    for(int j=0;j<127;j++) fs_add(&h,j);
    TRY(h.count==60); TRY(fs_point(&h,0)==67); TRY(fs_point(&h,59)==126);
    TRY(isnan(fs_point(&h,60)));
    printf("%u timing and mode checks passed\n",checks);
}
