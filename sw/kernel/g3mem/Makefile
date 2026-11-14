# Out-of-tree build of g3mem.ko (/dev/g3mem + /dev/g3core) against the MiSTer kernel.
#   make KDIR=<prepared Linux-Kernel_MiSTer tree> CROSS_COMPILE=arm-linux-gnueabihf-
# See build.sh for preparing KDIR with the board's own /proc/config.gz.
obj-m := g3mem.o
g3mem-y := g3mem_drv.o g3core.o
ccflags-y := -I$(src)/../../g3cpu/platform/baremetal

KDIR ?= $(HOME)/Development/MacG3-p1/kernel
CROSS_COMPILE ?= /opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=arm CROSS_COMPILE=$(CROSS_COMPILE) KBUILD_MODPOST_WARN=1 modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) ARCH=arm clean
