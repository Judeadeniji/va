#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
int main(void){ uint8_t *dst=malloc(65536); uint64_t checksum=0; for(int r=0;r<20000;r++){ memset(dst,r%251,65536); checksum+=dst[0]+dst[65535]; } printf("%llu\n",(unsigned long long)checksum); return 0; }
