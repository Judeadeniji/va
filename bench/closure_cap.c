#include <stdio.h>
#include <stdint.h>
int main(void){ uint64_t x=12345; const uint64_t seed=999; for(uint64_t i=0;i<100000000ULL;i++) x=(x^(x<<13))+i+seed; printf("%llu\n",(unsigned long long)x); return 0; }
