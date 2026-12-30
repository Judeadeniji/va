
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
static const int N = 1048576;
static float *xs, *ys; static int32_t *xi, *yi; static uint8_t *xb;
static void setup(void){
    xs=malloc(N*4); ys=malloc(N*4); xi=malloc(N*4); yi=malloc(N*4); xb=malloc(N);
    for(int i=0;i<N;i++){ xs[i]=(float)(i%7)-3.0f; ys[i]=(float)(i%5)-2.0f;
        xi[i]=(i%13)-6; yi[i]=(i%11)-5; xb[i]=(uint8_t)(i%251); }
}

static float dot(const float* restrict a, const float* restrict b, int n){
    float a0=0,a1=0,a2=0,a3=0,a4=0,a5=0,a6=0,a7=0;
    for(int i=0;i<n;i+=8){
        a0+=a[i]*b[i]; a1+=a[i+1]*b[i+1]; a2+=a[i+2]*b[i+2]; a3+=a[i+3]*b[i+3];
        a4+=a[i+4]*b[i+4]; a5+=a[i+5]*b[i+5]; a6+=a[i+6]*b[i+6]; a7+=a[i+7]*b[i+7];
    }
    return ((a0+a1)+(a2+a3))+((a4+a5)+(a6+a7));
}
int main(void){ setup(); float s=0; for(int r=0;r<200;r++) s+=dot(xs,ys,N);
    printf("dot %lld\n",(long long)s); return 0; }
