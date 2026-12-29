#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
typedef struct { int64_t k,v; int used; } Ent;
int main(void){ size_t cap=1<<21; Ent *t=calloc(cap,sizeof(Ent)); for(int64_t i=0;i<1000000LL;i++){ size_t h=((uint64_t)i*11400714819323198485ULL)&(cap-1); while(t[h].used && t[h].k!=i) h=(h+1)&(cap-1); t[h].used=1; t[h].k=i; t[h].v=i*2; } int64_t total=0; for(int64_t i=0;i<1000000LL;i++){ size_t h=((uint64_t)i*11400714819323198485ULL)&(cap-1); while(t[h].k!=i) h=(h+1)&(cap-1); total+=t[h].v; } printf("1000000 %lld\n",(long long)total); return 0; }
