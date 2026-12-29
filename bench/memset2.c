#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
static void *(*volatile vp_memset)(void*,int,size_t) = memset;
int main(void){ uint8_t *dst=malloc(65536); uint64_t checksum=0; for(int r=0;r<20000;r++){ vp_memset(dst,r%251,65536); checksum+=dst[0]+dst[65535]; } printf("%llu\n",(unsigned long long)checksum); return 0; }
