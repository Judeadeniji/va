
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

typedef struct { float m[4][4]; } Mat4;
static Mat4 mat4(const Mat4* restrict a, const Mat4* restrict b){
    Mat4 r;
    for(int i=0;i<4;i++) for(int j=0;j<4;j++){
        float s=0; for(int k=0;k<4;k++) s+=a->m[i][k]*b->m[k][j]; r.m[i][j]=s;
    }
    return r;
}
int main(void){ setup(); Mat4 a,b;
    for(int i=0;i<4;i++){ float av[4]={1,2,3,4}; float bv[4]={0.5f,1,1.5f,2};
        memcpy(a.m[i],av,16); memcpy(b.m[i],bv,16); }
    float s=0;
    for(int rep=0;rep<2000000;rep++){
        { float av[4]={1,2,3,4}; for(int j=0;j<4;j++) a.m[0][j]=av[j]+(float)(rep%5)*0.25f; }
        Mat4 r=mat4(&a,&b);
        s += (r.m[0][0]+r.m[0][1])+(r.m[0][2]+r.m[0][3]);
        s += (r.m[3][0]+r.m[3][1])+(r.m[3][2]+r.m[3][3]);
    }
    printf("mat4 %lld\n",(long long)(s*1000.0f)); return 0; }
