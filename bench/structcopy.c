#include <stdio.h>
#include <stdint.h>
typedef struct { uint64_t f[8]; } Big;
static Big make(uint64_t x){ Big b; for(int k=0;k<8;k++) b.f[k]=x+k; return b; }
static uint64_t total(Big s){ uint64_t t=0; for(int k=0;k<8;k++) t+=s.f[k]; return t; }
int main(void){ uint64_t acc=0; for(uint64_t i=0;i<20000000ULL;i++) acc+=total(make(acc+i)); printf("%llu\n",(unsigned long long)acc); return 0; }
