#include <stdio.h>
#include <pthread.h>
static void *work(void *a){ (void)a; return (void*)42L; }
int main(void){ long total=0; for(int i=0;i<1000;i++){ pthread_t t; pthread_create(&t,NULL,work,NULL); void *r; pthread_join(t,&r); total+=(long)r; } printf("%ld\n",total); return 0; }
