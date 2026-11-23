# g3disk: serves disk images to the MacG3 core's block devices (runs on the MiSTer, armhf, static)
CROSS ?= /opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-
g3disk: g3disk.c ../../platform/baremetal/seam.h
	$(CROSS)gcc -O2 -Wall -static -I../../platform/baremetal -o $@ $<
	$(CROSS)strip $@
clean:
	rm -f g3disk
