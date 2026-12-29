#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
static int is_valid(const uint8_t *s, size_t n){ size_t i=0; while(i<n){ uint8_t c=s[i]; if(c<0x80){ i++; continue; } int len; uint32_t cp; if((c&0xE0)==0xC0){len=2;cp=c&0x1F;} else if((c&0xF0)==0xE0){len=3;cp=c&0x0F;} else if((c&0xF8)==0xF0){len=4;cp=c&0x07;} else return 0; if(i+len>n) return 0; for(int k=1;k<len;k++){ if((s[i+k]&0xC0)!=0x80) return 0; cp=(cp<<6)|(s[i+k]&0x3F); } i+=len; } return 1; }
int main(void){ uint8_t *buf=malloc(65536); const char *pat="hello va, this is plain ascii text. "; size_t pl=strlen(pat); for(int i=0;i<65536;i++) buf[i]=pat[i%pl]; long ok=0; for(int r=0;r<2000;r++) if(is_valid(buf,65536)) ok++; printf("%ld\n",ok); return 0; }
