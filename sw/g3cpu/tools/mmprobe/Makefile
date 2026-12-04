# mmprobe (static) + mmidle.so (LD_PRELOAD shim for Main_MiSTer): armhf, docs/main_mister.md
CROSS ?= /opt/gcc-linaro-6.5.0-2018.12-x86_64_arm-linux-gnueabihf/bin/arm-linux-gnueabihf-
all: mmprobe mmidle.so
mmprobe: mmprobe.c
	$(CROSS)gcc -O2 -Wall -static -mcpu=cortex-a9 -o $@ $<
	$(CROSS)strip $@
mmidle.so: mmidle.c
	$(CROSS)gcc -O2 -Wall -shared -fPIC -mcpu=cortex-a9 -o $@ $< -ldl
	$(CROSS)strip $@
clean:
	rm -f mmprobe mmidle.so
