#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
static bool maybe(int64_t x, int64_t *out){ if(x%7==0) return false; *out=x+1; return true; }
int main(void){ int64_t total=0; for(long i=0;i<100000000L;i++){ int64_t v; if(maybe(i%1000,&v)) total+=v; } printf("%lld\n",(long long)total); return 0; }
