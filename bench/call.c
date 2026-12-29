#include <stdio.h>
#include <stdint.h>
static uint64_t step(uint64_t x, uint64_t i){ return (x ^ (x<<13)) + i; }
int main(void){ uint64_t x=12345; for(uint64_t i=0;i<100000000ULL;i++) x=step(x,i); printf("%llu\n",(unsigned long long)x); return 0; }
