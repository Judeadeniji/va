#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
int main(void){ uint8_t *buf=malloc(65536); for(int i=0;i<65536;i++) buf[i]=i%251; int fd=open("va-bench-file-c.bin",O_WRONLY|O_CREAT|O_TRUNC,0644); for(int r=0;r<1024;r++){ ssize_t n=write(fd,buf,65536); (void)n; } close(fd); fd=open("va-bench-file-c.bin",O_RDONLY); size_t total=0; uint64_t checksum=0; for(int r=0;r<1024;r++){ total+=read(fd,buf,65536); checksum+=buf[0]+buf[65535]; } close(fd); unlink("va-bench-file-c.bin"); printf("%zu %llu\n",total,(unsigned long long)checksum); return 0; }
