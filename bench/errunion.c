#include <stdio.h>
#include <stdint.h>
static int f(int64_t x, int64_t *out){ if(x<0) return 1; *out=x+1; return 0; }
int main(void){ int64_t total=0; for(long i=0;i<100000000L;i++){ int64_t v; if(f(i%1000,&v)) return 1; total+=v; } printf("%lld\n",(long long)total); return 0; }
