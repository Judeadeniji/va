#include <stdio.h>
#include <stdint.h>
int main(void){ uint64_t x=88172645463325252ULL; for(long i=0;i<200000000L;i++){ x^=x<<13; x^=x>>7; x^=x<<17; } printf("%llu\n",(unsigned long long)x); return 0; }
