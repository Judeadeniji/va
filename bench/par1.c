#include <stdio.h>
#include <stdint.h>
#include <pthread.h>
static void *work(void *a){ uint64_t x=88172645463325252ULL+(uint64_t)(uintptr_t)a; for(long i=0;i<50000000L;i++){ x^=x<<13; x^=x>>7; x^=x<<17; } return (void*)(uintptr_t)x; }
int main(void){ pthread_t t[1]; uint64_t total=0; for(long j=0;j<1;j++) pthread_create(&t[j],NULL,work,(void*)(uintptr_t)j); for(int j=0;j<1;j++){ void *r; pthread_join(t[j],&r); total^=(uint64_t)(uintptr_t)r; } printf("%llu\n",(unsigned long long)total); return 0; }
