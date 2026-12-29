#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(void){ size_t cap=1024,len=0; char *buf=malloc(cap); const char *p="hello va "; size_t pl=strlen(p); for(int i=0;i<100000;i++){ if(len+pl>cap){ while(len+pl>cap) cap*=2; buf=realloc(buf,cap);} memcpy(buf+len,p,pl); len+=pl; } printf("%zu\n",len); return 0; }
