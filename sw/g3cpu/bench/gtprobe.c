/* Cortex-A9 global timer probe (read-only): control, rate, read latency.
 * arm-linux-gnueabihf-gcc -O2 -o gtprobe gtprobe.c ; taskset -c 1 ./gtprobe */
#include <stdio.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/mman.h>
static double now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec*1e-9;}
int main(){int fd=open("/dev/mem",O_RDONLY|O_SYNC);volatile uint32_t*p=mmap(0,4096,PROT_READ,MAP_SHARED,fd,0xFFFEC000);
if(p==MAP_FAILED){perror("mmap");return 1;}
volatile uint32_t*gt=p+0x200/4; printf("GT ctrl=%08x\n",gt[2]);
uint32_t hi,lo; double t0=now(); lo=gt[0]; hi=gt[1]; uint64_t a=((uint64_t)hi<<32)|lo; sleep(1);
lo=gt[0]; hi=gt[1]; double t1=now(); uint64_t b=((uint64_t)hi<<32)|lo;
printf("GT rate %.3f MHz\n",(b-a)/(t1-t0)/1e6);
double s=now(); uint32_t x=0; for(int i=0;i<1000000;i++) x+=gt[0]; double e=now();
printf("GT read %.1f ns (%u)\n",(e-s)*1e3,x&1); return 0;}
