#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static int (*volatile vp_strcmp)(const char*,const char*) = strcmp;
int main(void){ char *a=malloc(4097),*b=malloc(4097); for(int i=0;i<4096;i++){ a[i]=97+(i%26); b[i]=a[i]; } a[4096]=b[4096]=0; long hits=0; for(int r=0;r<200000;r++) if(vp_strcmp(a,b)==0) hits++; printf("%ld\n",hits); return 0; }
