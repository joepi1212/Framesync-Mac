#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include "../Lab/sim.c"
static void run(int n){while(n--)advance();}
static void setup(double hz){
    reset();for(int i=0;i<4;i++)configure(i,hz,0,0,1);
}
int main(void){
    double hz[]={24,25,30000./1001,30,50,60000./1001,60,120};
    for(int k=0;k<8;k++){
        double h=hz[k];
        setup(h);
        configure(1,h,0.4,0,1);
        configure(2,h,490./h,60,1);
        configure(3,h,-490./h,-70,1);
        for(int j=1;j<=3600;j++){
            advance();
            if(j<12)continue;
            assert(value(0,0)==FS_REF && value(1,0)==FS_MATCH);
            assert(fabs(value(1,1)-.4)<.002);
            assert(value(2,0)==FS_DRIFT && value(3,0)==FS_DRIFT);
            assert(fabs(value(2,2)-60)<.6 && fabs(value(3,2)+70)<.6);
        }
    }
    setup(60);configure(1,60000./1001,0,0,1);configure(2,60,3,0,1);run(15);
    assert(value(1,0)==FS_RATE && isnan(value(1,1)) && isnan(value(1,2)));
    assert(value(2,0)==FS_OFFSET && fabs(value(2,1)-3)<.001);
    skip(2);run(1);assert(value(2,0)==FS_GAP && value(2,4)==1);
    run(3);assert(isnan(value(2,2)));
    plug(0,0);run(1);assert(value(0,0)==FS_MISSING && value(3,0)==FS_REF_LOST);
    plug(0,1);run(3);assert(value(3,0)==FS_MATCH && isnan(value(3,2)));
    ref(2);run(1);assert(value(2,0)==FS_REF && value(0,0)==FS_OFFSET && isnan(value(0,2)));
    setup(60);run(20);ports[2].next+=.003;run(1);assert(value(2,0)==FS_CADENCE || value(2,0)==FS_JUMP);
    run(2);assert(value(2,0)==FS_OFFSET && isnan(value(2,2)));
    Clock a={.last=2,.rate=60},b={.last=2,.rate=60};Trend tr={0};
    assert(fs_reading(&tr,a,b,60,60,2,0,1,1,0).state==FS_MATCH && !tr.n);
    assert(fs_reading(&tr,a,b,60,60,3,0,1,1,1).state==FS_REF_LOST);
    b.last=3;assert(fs_reading(&tr,a,b,60,60,3,0,1,1,1).state==FS_STALE);
    assert(fs_reading(&tr,b,b,0,60,3,0,1,1,1).state==FS_UNKNOWN);
    tr=(Trend){0};
    a.last=b.last=4;fs_reading(&tr,a,b,60,60,4,0,1,1,1);a.last=5.003;b.last=5;assert(fs_reading(&tr,a,b,60,60,5,0,1,1,1).state==FS_JUMP);tr=(Trend){0};
    for(int j=0;j<45;j++){
        double t=10+j*1.01+(j%2)*.16;
        b.last=t;a.last=t+(t-10)*.00005;
        Reading r=fs_reading(&tr,a,b,60,60,t,0,1,1,1);
        if(j>=8)assert(fabs(r.usPerSec-50)<.00001);
    }
    a.last=b.last=100;
    assert(isnan(fs_reading(&tr,a,b,60,60,100,0,1,1,1).usPerSec));
    printf("PASS: 8 simulated hours, 4 outputs, phase wrap, drift, steps, mismatches, gaps, stale samples, reconnects, reference changes and irregular intervals\n");
}
