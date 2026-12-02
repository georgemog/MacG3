# macg3_net: bridges the MacG3 core's BMac Ethernet to eth0 (runs on the MiSTer, armhf, static)
CROSS ?= /opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-
macg3_net: macg3_net.c ../../platform/baremetal/seam.h
	$(CROSS)gcc -O2 -Wall -Wextra -static -I../../platform/baremetal -o $@ $<
	$(CROSS)strip $@
clean:
	rm -f macg3_net
