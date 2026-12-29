#include <stdio.h>
#include <math.h>
int main(void){ double acc=0; for(long i=0;i<2000000L;i++){ double x=(i%1000)*0.001+0.5; acc+=sin(x)+cos(x)+exp(x*0.1)+log(x+1.0)+sqrt(x); } printf("%f\n",acc); return 0; }
