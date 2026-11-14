# g3cpu — the PowerPC 750 emulator (PearPC CPU core)

MacG3 emulates only the CPU in software. `g3cpu` is PearPC's generic
interpreter (later also `cpu_jitc_armv7`, Track C). Every device sits behind
the **BusBackend** seam. See `PLAN.md` §3 and §5 and `docs/jit_abi.md`.

## How the PearPC fork is carried: patch series on a pinned submodule

`pearpc/` is the upstream submodule pinned at `2e27a1f`, and it stays
unmodified. All MacG3 changes are a numbered `git format-patch` series:

```
patches/phase0/0001-0004   Phase 0: headless build, /dev/mem RAM, MIPS counter, link fix
patches/phase1/0005-0011   Phase 1: BusBackend, 750 SPRs/exceptions, rom flavour, CPU pinning, timebase
patches/phase1b/0012-0017  Phase 1b: freestanding core (CpuConfig, cpu_log, cpu_lock, platform hooks,
                          header decoupling, state save/restore + guest-image snapshots)
```

Track C (JIT) numbers its series from 0100.

`build_armhf.sh` copies the submodule and applies `phase0/*` then `phase1/*`
in filename order with `patch -p1`. Each later phase adds a directory and
continues the numbering.

Why not a fork branch: the parent repo stays self-contained. There is no
second remote to publish, the upstream base is visible at a glance, every
change is reviewable as a small diff in this repo, and rebasing onto a newer
upstream means re-applying the series and fixing rejects. Phase 0 already
worked this way.

Working on the series:

```bash
git clone sw/g3cpu/pearpc /tmp/pp && cd /tmp/pp && git checkout -b macg3 2e27a1f
for p in ../path/to/sw/g3cpu/patches/phase*/*.patch; do git am "$p" || { patch -p1 < "$p" && git add -A && git commit -m "$(basename "$p")"; }; done
# ... edit, commit (one commit per logical change) ...
git format-patch --no-signature --zero-commit --start-number 5 -o <repo>/sw/g3cpu/patches/phase1 <last-phase0-commit>..HEAD
```

The phase0 patches are plain diffs, so `git am` rejects them, hence the
`patch` fallback. From phase1 on they are `git format-patch` files, which work
with both `git am` and `patch -p1`.

## Build

```bash
sw/g3cpu/build_armhf.sh <out-dir> testelf   # test-ELF / JIT test-bench build (default)
sw/g3cpu/build_armhf.sh <out-dir> rom       # real boot ROM build (production path)
HOST=native sw/g3cpu/build_armhf.sh <out-dir> testelf   # x86 build-box binary for quick test runs
```

The script runs on the build box (`ssh nshearman@192.168.1.65`, Linaro GCC 6.5
`arm-linux-gnueabihf`). Upstream does not support out-of-tree builds, so the
script copies the source.

| Flavour | `--enable-macg3=` | Contains | Use |
|---|---|---|---|
| testelf | `testelf` | HLE PROM (io/prom), `0x00333301..04` host-call opcodes, gcard OSI | `test/` ELFs, JIT lock-step, `pearpc_legacy` regression |
| rom | `rom` | no io/prom, no host-call opcodes (they raise an illegal-instruction program exception), no gcard OSI or BAT; 750 hard reset at `0xFFF00100`; PVR `0x00080202` | real or synthetic boot ROM |

## Runtime configuration (config file or `--key=value`)

| Key | Default | Meaning |
|---|---|---|
| `bus_backend` | `pearpc_legacy` | `pearpc_legacy`, `null`, `verilator` (stub), `mister` (stub) |
| `bus_ram` | `malloc` | guest RAM provider: `malloc`, `g3mem` (needs `g3mem.ko`), `devmem:<PA>` (uncached!) |
| `rom_file` | `""` | boot ROM image, multiple of 4 KB, ≤ 8 MB, placed to end at `0xFFFFFFFF`. The window is the size rounded up to 1 MB, minimum 1 MB (target Beige G3 Old World ROM: 4 MB at `0xFFC00000`; a 1 MB image such as `synth.rom` gets `0xFFF00000`). Required by the rom flavour. Never commit a ROM |
| `bus_trace` | `0` | log the first N MMIO accesses (negative values are rejected; use a large N for everything) as `[BUS] R4 pa=... data=... pc=...` |
| `host_cpu` | `0` | pin to this host CPU (Main_MiSTer owns CPU1); `-1` = don't pin |
| `cpu_pvr` | `0x00080202` (rom) / `0x000c0201` (testelf) | PVR |
| `cpu_hid1` | `0x80000000` | HID1 PLL_CFG (3× bus) |
| `timebase` | `host` (rom) / `icount` (testelf) | `host`: TB/DEC in real time, TB = A9 global timer / 12 = 16.667 MHz (Beige G3 bus 66.8 MHz / 4; `/dev/mem` mapping as root, else `CLOCK_MONOTONIC_RAW`). `icount`: TB = retired instructions / 10, deterministic (lock-step, co-sim, test ELFs) |

The Phase 0 environment variable `PEARPC_DEVMEM_BASE` still works with `bus_ram = malloc`.

## Source map (inside the patched tree)

| Path | What |
|---|---|
| `src/io/bus/bus.h` | BusBackend interface and conventions (PPC-significance values, level IRQ word) |
| `src/io/bus/bus.cc` | registry, `bus_read/bus_write` (trace, lock-step replay), ROM loader |
| `src/io/bus/bus_platform_linux.cc` | everything that needs Linux: RAM via `malloc`/g3mem/`/dev/mem`, CPU pinning. A bare-metal build replaces this file (Phase 1b) |
| `src/io/bus/bus_pearpc_legacy.cc` | upstream device decode, moved from `io.h` unchanged (test bench only) |
| `src/io/bus/bus_null.cc` | no devices: reads return all-ones, writes are dropped |
| `src/io/bus/bus_verilator.cc`, `bus_mister.cc` | documented stubs (Phase 2 / Phase 3) |
| `src/io/bus/g3mem_uapi.h` | copy of `sw/kernel/g3mem/g3mem_uapi.h`; keep the two identical |

## Bare-metal firmware (Phase 1b)

`platform/baremetal/` builds the interpreter for Cortex-A9 core #1 (`make PP=<patched tree>`, LE and BE8 images);
`tools/g3core/` is the Linux CLI and `sw/kernel/g3mem` the loader (`/dev/g3core`). Platform hooks the core needs:
`src/cpu/cpu_platform.h` (Linux implementation `cpu_generic/cpu_platform_linux.cc`). Results and reproduce steps:
`docs/phase1b.md`.

## Tools

- `tools/mk_synth_rom.py OUT.rom`: synthetic 1 MB boot ROM, a stand-in for the
  user-supplied Beige G3 ROM (which is never committed). `--check LOG` verifies a
  `bus_trace` log. Config: `tests/synth_rom.cfg`.
- `tools/mk_tb_rom.py OUT.rom`: 1 MB ROM that checks TB and DEC against wall
  clock; `tests/tbtest.sh <ppc-rom> [host|icount]` runs it and timestamps
  the markers (expect ~1 s apart with `host`).
- `bench/`: Phase 0 micro-benchmarks.
- `tools/mk_guest_image.sh`: guest images (PROM snapshots) for the bare-metal firmware; `tests/run_images_linux.sh`
  runs them on the Linux build.
- `tests/check_series.sh`: builds and tests the patch series after every phase1b patch.
