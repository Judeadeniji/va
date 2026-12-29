#include <stdio.h>
int main(void){ char buf[64]; long total=0; for(long i=0;i<1000000L;i++) total+=snprintf(buf,sizeof buf,"value %ld ok",i); printf("%ld\n",total); return 0; }
