#include <stdio.h>
#include <stdint.h>
int main(void){ int64_t buf[1024]; for(int i=0;i<1024;i++) buf[i]=i; int64_t total=0; for(int r=0;r<200000;r++) for(int i=0;i<1024;i++) total+=buf[i]; printf("%lld\n",(long long)total); return 0; }
