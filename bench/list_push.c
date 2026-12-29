#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
int main(void){ size_t cap=0,len=0; int64_t *xs=NULL; for(int64_t i=0;i<10000000LL;i++){ if(len==cap){ cap=cap?cap*2:8; xs=realloc(xs,cap*sizeof(int64_t)); } xs[len++]=i; } int64_t total=0; for(size_t i=0;i<len;i++) total+=xs[i]; printf("%zu %lld\n",len,(long long)total); return 0; }
