#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
int main(void){ uint8_t *src=malloc(65536),*dst=malloc(65536); for(int i=0;i<65536;i++) src[i]=i%251; for(int r=0;r<20000;r++){ memcpy(dst,src,65536); src[0]=dst[65535]; } printf("%d\n",dst[0]+dst[65535]); return 0; }
