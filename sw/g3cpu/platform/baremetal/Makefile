# MacG3 Phase 1b: bare-metal firmware images for Cortex-A9 core #1.
#
#   make PP=<patched PearPC tree>          all images, LE and BE8
#   make hello                             fw_hello only (no PearPC needed)
#
# PP is a PearPC tree with patches phase0 + phase1 + phase1b applied (e.g.
# from sw/g3cpu/build_armhf.sh: <out>/src). Toolchain: Arm GNU 10.2
# arm-none-linux-gnueabihf, used freestanding (docs/phase1b.md T0.1).
#
# Outputs in out/<le|be8>/:
#   fw_hello_nommu.bin   T1.1: caches and MMU off
#   fw_hello.bin         T2.1 start-up: page tables, MMU, caches
#   g3cpu_fw_testelf.bin PearPC interpreter, test-ELF flavour (host-call opcodes)
#   g3cpu_fw_rom.bin     PearPC interpreter, boot-ROM flavour
#   g3cpu_fw_selftest.bin  M2 runtime self-tests
#   g3cpu_fw_jit.bin     ARMv7 JIT (cpu_jitc_armv7), test-ELF flavour (J1-S2);
#                        built when PP has the jit/ series applied
#   g3cpu_fw_jitrom.bin  ARMv7 JIT, boot-ROM flavour (jit/0128)
#   g3cpu_fw_jitromls.bin  the same with the JIT lock-step validator
#                        (MACG3_JIT_LOCKSTEP: every block replayed by the
#                        interpreter and compared; first mismatch -> exit 97).
#                        Not in 'all': make PP=<tree> jitls
#   g3cpu_fw_jitromprof.bin  profiling build (MACG3_JIT_PROF: jit/0145
#                        counters + prof.cc timer sampler, docs/jit_j5.md).
#                        Not in 'all': make PP=<tree> jitprof
# JITFLAGS=-D... adds defines to the PearPC objects (e.g. -DMACG3_JIT_NO_RC
# for a JIT without the J5 GPR cache); use with -B into a clean out/.

CROSS ?= $(HOME)/toolchains/gcc-arm-10.2-2020.11-x86_64-arm-none-linux-gnueabihf/bin/arm-none-linux-gnueabihf-
CC := $(CROSS)gcc
CXX := $(CROSS)g++
OBJCOPY := $(CROSS)objcopy
SIZE := $(CROSS)size
PP ?=

GCCINC := $(shell $(CC) -print-file-name=include)

ARCH := -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard -marm
BASE := $(ARCH) -O2 -g -ffreestanding -nostdinc -isystem include -isystem $(GCCINC) -I. \
	-fno-common -fno-pic -fno-pie -fno-stack-protector -fno-math-errno \
	-fno-asynchronous-unwind-tables -fno-unwind-tables -fno-strict-aliasing \
	-Wall -Wno-unused-function -MMD -MP
CXXONLY := -fno-exceptions -fno-rtti -fno-threadsafe-statics -fno-use-cxa-atexit
JITFLAGS ?=
PPFLAGS := $(JITFLAGS) -DHAVE_CONFIG_H -DMACG3_BAREMETAL -I$(PP)/src -Wno-unused-variable -Wno-unused-but-set-variable \
	-Wno-sign-compare -Wno-parentheses -Wno-misleading-indentation -Wno-class-memaccess \
	-Wno-strict-aliasing -Wno-maybe-uninitialized -Wno-implicit-fallthrough -Wno-narrowing \
	-Wno-unused-label -Wno-address -Wno-format -Wno-deprecated-declarations
LDFLAGS := -nostdlib -nostartfiles -static -no-pie -Wl,-T,fw.ld -Wl,--gc-sections -Wl,--build-id=none

ORDERS := le be8
FLAGS_le :=
FLAGS_be8 := -mbig-endian
LDF_le :=
LDF_be8 := -mbig-endian -Wl,--be8

RT := rt/string.c rt/aeabi.c rt/aeabi_s.S rt/printf.c rt/heap.c rt/math.c rt/cxx.cc
FWCORE := start.S fw.c mmu.c

PPCORE := ppc_alu ppc_cpu ppc_dec ppc_exc ppc_fpu ppc_mmu ppc_opc ppc_vec
PPGLUE := g3_main.cc cpu_platform_bm.cc bus_bm.cc
# ARMv7 JIT core (jit/ series): built only if PP has it
PPJIT := ppc_alu ppc_cpu ppc_dec ppc_exc ppc_fpu ppc_mmu ppc_opc ppc_vec jitc jitc_debug \
	jitc_lockstep armv7asm
HAVE_JIT := $(if $(PP),$(wildcard $(PP)/src/cpu/cpu_jitc_armv7/jitc.cc))

objname = $(subst /,_,$(basename $(1))).o

.PHONY: all hello pearpc jit clean
all: hello pearpc
hello: $(foreach o,$(ORDERS),out/$(o)/fw_hello_nommu.bin out/$(o)/fw_hello.bin)
pearpc: $(foreach o,$(ORDERS),$(foreach f,testelf rom selftest $(if $(HAVE_JIT),jit jitrom),out/$(o)/g3cpu_fw_$(f).bin))
jit: $(foreach o,$(ORDERS),out/$(o)/g3cpu_fw_jit.bin out/$(o)/g3cpu_fw_jitrom.bin)
jitls: $(foreach o,$(ORDERS),out/$(o)/g3cpu_fw_jitromls.bin)
jitprof: $(foreach o,$(ORDERS),out/$(o)/g3cpu_fw_jitromprof.bin)

clean:
	rm -rf out

# ---- per byte order -------------------------------------------------------
define ORDER_RULES
# $(1) = le | be8
out/$(1)/obj/%.o: %.c fw.h memmap.h mailbox.h | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -std=gnu11 -c $$< -o $$@
out/$(1)/obj/%.o: %.S memmap.h mailbox.h | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -c $$< -o $$@
out/$(1)/obj/%.o: %.cc fw.h | out/$(1)/obj/rt
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) -std=gnu++14 -c $$< -o $$@
out/$(1)/obj/rt/string.o: rt/string.c | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -std=gnu11 -fno-builtin -fno-tree-loop-distribute-patterns -c $$< -o $$@
# start.S without the MMU (T1.1)
out/$(1)/obj/start_nommu.o: start.S memmap.h mailbox.h | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -DNO_MMU -c $$< -o $$@
out/$(1)/obj/fw_nommu.o: fw.c fw.h | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -DNO_MMU -mno-unaligned-access -std=gnu11 -c $$< -o $$@
out/$(1)/obj/hello_nommu.o: hello.c fw.h | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -DNO_MMU -mno-unaligned-access -std=gnu11 -c $$< -o $$@
out/$(1)/obj/rt/printf_nommu.o: rt/printf.c | out/$(1)/obj/rt
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -mno-unaligned-access -std=gnu11 -c $$< -o $$@

RTOBJ_$(1) := $$(addprefix out/$(1)/obj/,$$(patsubst %.c,%.o,$$(patsubst %.S,%.o,$$(patsubst %.cc,%.o,$$(RT)))))
FWOBJ_$(1) := $$(addprefix out/$(1)/obj/,start.o fw.o mmu.o)

out/$(1)/fw_hello_nommu.elf: out/$(1)/obj/start_nommu.o out/$(1)/obj/fw_nommu.o out/$(1)/obj/hello_nommu.o \
		out/$(1)/obj/mmu.o out/$(1)/obj/rt/printf_nommu.o $$(filter-out %/printf.o,$$(RTOBJ_$(1)))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
out/$(1)/fw_hello.elf: $$(FWOBJ_$(1)) out/$(1)/obj/hello.o $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@

# PearPC core, per flavour
out/$(1)/pp-%/.dir:
	mkdir -p $$(dir $$@) && touch $$@
out/$(1)/pp-testelf/%.o: $$(PP)/src/cpu/cpu_generic/%.cc | out/$(1)/pp-testelf/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-rom/%.o: $$(PP)/src/cpu/cpu_generic/%.cc | out/$(1)/pp-rom/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_ROM_BOOT -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-testelf/glue_%.o: %.cc fw.h | out/$(1)/pp-testelf/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-rom/glue_%.o: %.cc fw.h | out/$(1)/pp-rom/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_ROM_BOOT -std=gnu++14 -c $$< -o $$@

PPOBJ_$(1)_testelf := $$(addprefix out/$(1)/pp-testelf/,$$(addsuffix .o,$$(PPCORE)) $$(addprefix glue_,$$(PPGLUE:.cc=.o)))
PPOBJ_$(1)_rom := $$(addprefix out/$(1)/pp-rom/,$$(addsuffix .o,$$(PPCORE)) $$(addprefix glue_,$$(PPGLUE:.cc=.o)))

out/$(1)/g3cpu_fw_testelf.elf: $$(FWOBJ_$(1)) $$(PPOBJ_$(1)_testelf) $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
out/$(1)/g3cpu_fw_rom.elf: $$(FWOBJ_$(1)) $$(PPOBJ_$(1)_rom) $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
# ARMv7 JIT core, test-ELF flavour (-DMACG3_JITC selects the JIT core's
# headers in the glue)
out/$(1)/pp-jit/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.cc | out/$(1)/pp-jit/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-jit/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.S | out/$(1)/pp-jit/.dir
	$$(CC) $$(BASE) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -c $$< -o $$@
out/$(1)/pp-jit/glue_%.o: %.cc fw.h | out/$(1)/pp-jit/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -std=gnu++14 -c $$< -o $$@
PPOBJ_$(1)_jit := $$(addprefix out/$(1)/pp-jit/,$$(addsuffix .o,$$(PPJIT)) jitc_mmu.o $$(addprefix glue_,$$(PPGLUE:.cc=.o)))
out/$(1)/g3cpu_fw_jit.elf: $$(FWOBJ_$(1)) $$(PPOBJ_$(1)_jit) $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
# ARMv7 JIT core, boot-ROM flavour (jit/0128)
out/$(1)/pp-jitrom/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.cc | out/$(1)/pp-jitrom/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -DMACG3_ROM_BOOT -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-jitrom/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.S | out/$(1)/pp-jitrom/.dir
	$$(CC) $$(BASE) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -DMACG3_ROM_BOOT -c $$< -o $$@
out/$(1)/pp-jitrom/glue_%.o: %.cc fw.h | out/$(1)/pp-jitrom/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -DMACG3_ROM_BOOT -std=gnu++14 -c $$< -o $$@
PPOBJ_$(1)_jitrom := $$(addprefix out/$(1)/pp-jitrom/,$$(addsuffix .o,$$(PPJIT)) jitc_mmu.o $$(addprefix glue_,$$(PPGLUE:.cc=.o)))
out/$(1)/g3cpu_fw_jitrom.elf: $$(FWOBJ_$(1)) $$(PPOBJ_$(1)_jitrom) $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
# ARMv7 JIT, boot-ROM flavour, lock-step validator (debug)
out/$(1)/pp-jitromls/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.cc | out/$(1)/pp-jitromls/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -DMACG3_ROM_BOOT -DMACG3_JIT_LOCKSTEP -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-jitromls/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.S | out/$(1)/pp-jitromls/.dir
	$$(CC) $$(BASE) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -DMACG3_ROM_BOOT -DMACG3_JIT_LOCKSTEP -c $$< -o $$@
out/$(1)/pp-jitromls/glue_%.o: %.cc fw.h | out/$(1)/pp-jitromls/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) -DMACG3_JITC -DMACG3_ROM_BOOT -DMACG3_JIT_LOCKSTEP -std=gnu++14 -c $$< -o $$@
PPOBJ_$(1)_jitromls := $$(addprefix out/$(1)/pp-jitromls/,$$(addsuffix .o,$$(PPJIT)) jitc_mmu.o $$(addprefix glue_,$$(PPGLUE:.cc=.o)))
out/$(1)/g3cpu_fw_jitromls.elf: $$(FWOBJ_$(1)) $$(PPOBJ_$(1)_jitromls) $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
# ARMv7 JIT, boot-ROM flavour, profiling build (jit/0145 counters + prof.cc sampler)
PROFDEF := -DMACG3_JITC -DMACG3_ROM_BOOT -DMACG3_JIT_PROF
out/$(1)/pp-jitromprof/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.cc | out/$(1)/pp-jitromprof/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) $$(PROFDEF) -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-jitromprof/%.o: $$(PP)/src/cpu/cpu_jitc_armv7/%.S | out/$(1)/pp-jitromprof/.dir
	$$(CC) $$(BASE) $$(FLAGS_$(1)) $$(PPFLAGS) $$(PROFDEF) -c $$< -o $$@
out/$(1)/pp-jitromprof/glue_%.o: %.cc fw.h | out/$(1)/pp-jitromprof/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) $$(PROFDEF) -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-jitromprof/glue_prof.o: prof.cc fw.h | out/$(1)/pp-jitromprof/.dir
	$$(CXX) $$(BASE) $$(CXXONLY) $$(FLAGS_$(1)) $$(PPFLAGS) $$(PROFDEF) -mgeneral-regs-only -std=gnu++14 -c $$< -o $$@
out/$(1)/pp-jitromprof/start.o: start.S memmap.h mailbox.h | out/$(1)/pp-jitromprof/.dir
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -DMACG3_JIT_PROF -c $$< -o $$@
out/$(1)/pp-jitromprof/mmu.o: mmu.c fw.h memmap.h | out/$(1)/pp-jitromprof/.dir
	$$(CC) $$(BASE) $$(FLAGS_$(1)) -DMACG3_JIT_PROF -std=gnu11 -c $$< -o $$@
PPOBJ_$(1)_jitromprof := $$(addprefix out/$(1)/pp-jitromprof/,$$(addsuffix .o,$$(PPJIT)) jitc_mmu.o $$(addprefix glue_,$$(PPGLUE:.cc=.o)) glue_prof.o)
out/$(1)/g3cpu_fw_jitromprof.elf: out/$(1)/pp-jitromprof/start.o out/$(1)/pp-jitromprof/mmu.o out/$(1)/obj/fw.o $$(PPOBJ_$(1)_jitromprof) $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@
out/$(1)/g3cpu_fw_selftest.elf: $$(FWOBJ_$(1)) out/$(1)/obj/selftest.o $$(RTOBJ_$(1))
	$$(CC) $$(ARCH) $$(LDF_$(1)) $$(LDFLAGS) -Wl,-Map,$$@.map $$^ -o $$@

out/$(1)/obj/rt:
	mkdir -p $$@
endef
$(foreach o,$(ORDERS),$(eval $(call ORDER_RULES,$(o))))

%.bin: %.elf
	$(OBJCOPY) -O binary $< $@
	@$(SIZE) $< | tail -1 | awk '{printf "  %-40s text %7d data %6d bss %7d\n", "$@", $$1, $$2, $$3}'

.SECONDARY:

# header dependencies (-MMD): a changed PearPC header (e.g. PPC_CPU_State)
# must rebuild every object that uses it
-include $(shell find out -name '*.d' 2>/dev/null)
