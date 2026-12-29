#include <stdio.h>
#include <stdint.h>
int main(void){ int64_t src[1024],dst[1024]; for(int i=0;i<1024;i++) src[i]=i; for(int r=0;r<200000;r++){ for(int i=0;i<1024;i++) dst[i]=src[i]*2+1; src[0]=dst[1023]%1024; } printf("%lld\n",(long long)(dst[0]+dst[1023])); return 0; }
