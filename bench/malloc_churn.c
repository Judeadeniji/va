#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
int main(void){ int64_t total=0; for(long i=0;i<500000L;i++){ int64_t *xs=malloc(64*sizeof(int64_t)); memset(xs,0,64*sizeof(int64_t)); xs[0]=i; xs[63]=1; total+=xs[0]+xs[63]+xs[32]; free(xs); } printf("%lld\n",(long long)total); return 0; }
