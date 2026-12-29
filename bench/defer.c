#include <stdio.h>
#include <stdint.h>
static uint64_t work(uint64_t x, uint64_t *out){ uint64_t r=(x^(x<<13))+7; *out+=1; return r; }
int main(void){ uint64_t x=12345,count=0; for(uint64_t i=0;i<50000000ULL;i++) x=work(x+i,&count); printf("%llu %llu\n",(unsigned long long)x,(unsigned long long)count); return 0; }
