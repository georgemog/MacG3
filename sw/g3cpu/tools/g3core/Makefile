# g3core CLI (runs on the MiSTer, armhf, static)
CROSS ?= /opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-
g3core: g3core.c ../../platform/baremetal/memmap.h ../../platform/baremetal/mailbox.h ../../platform/baremetal/seam.h ../../../kernel/g3mem/g3core_uapi.h
	$(CROSS)gcc -O2 -Wall -static -I../../platform/baremetal -I../../../kernel/g3mem -o $@ $<
	$(CROSS)strip $@
clean:
	rm -f g3core
