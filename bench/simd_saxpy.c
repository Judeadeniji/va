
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

static void saxpy(const int32_t* restrict x, int32_t* restrict y, int32_t a, int n){
    for(int i=0;i<n;i++) y[i]=a*x[i]+y[i];
}
int main(void){ setup(); for(int r=0;r<200;r++) saxpy(xi,yi,3,N);
    long long s=0; for(int i=0;i<N;i++) s+=yi[i];
    printf("saxpy %lld\n",s); return 0; }
