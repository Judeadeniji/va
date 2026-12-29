#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
static void *(*volatile vp_malloc)(size_t) = malloc;
static void (*volatile vp_free)(void*) = free;
int main(void){ int64_t *ring[1024]={0}; int64_t total=0;
 for(long i=0;i<500000L;i++){ int64_t *xs=vp_malloc(64*sizeof(int64_t)); memset(xs,0,64*sizeof(int64_t)); xs[0]=i; xs[63]=1; total+=xs[0]+xs[63]+xs[32];
  int slot=i&1023; if(ring[slot]) vp_free(ring[slot]); ring[slot]=xs; }
 for(int i=0;i<1024;i++) vp_free(ring[i]);
 printf("%lld\n",(long long)total); return 0; }
