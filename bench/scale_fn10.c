#include <stdio.h>
static long f0(long x){ return x + 0; }
static long f1(long x){ return x + 1; }
static long f2(long x){ return x + 2; }
static long f3(long x){ return x + 3; }
static long f4(long x){ return x + 4; }
static long f5(long x){ return x + 5; }
static long f6(long x){ return x + 6; }
static long f7(long x){ return x + 7; }
static long f8(long x){ return x + 8; }
static long f9(long x){ return x + 9; }
int main(void){ printf("%ld\n", f0(1) + f1(1) + f2(1) + f3(1) + f4(1) + f5(1) + f6(1) + f7(1) + f8(1) + f9(1)); return 0; }
