#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
int main(void){ uint8_t *buf=malloc(65536); for(int i=0;i<65536;i++) buf[i]=i%251; FILE *f=fopen("va-bench-file-c.bin","wb"); for(int r=0;r<1024;r++) fwrite(buf,1,65536,f); fclose(f); f=fopen("va-bench-file-c.bin","rb"); size_t total=0; uint64_t checksum=0; for(int r=0;r<1024;r++){ total+=fread(buf,1,65536,f); checksum+=buf[0]+buf[65535]; } fclose(f); remove("va-bench-file-c.bin"); printf("%zu %llu\n",total,(unsigned long long)checksum); return 0; }
