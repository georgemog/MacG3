/* MacG3 Phase 1b: PearPC config.h for the bare-metal firmware build
 * (replaces the autoconf-generated one). */
#ifndef MACG3_BM_CONFIG_H
#define MACG3_BM_CONFIG_H
#define HOST_ENDIANESS_BE 1234
#define HOST_ENDIANESS_LE 4321
#ifdef __ARMEB__
#define HOST_ENDIANESS HOST_ENDIANESS_BE
#else
#define HOST_ENDIANESS HOST_ENDIANESS_LE
#endif
#define HAVE_STDINT_H 1
#define SYSTEM_OSAPI_SPECIFIC_TYPES_HDR "system/osapi/posix/types.h"
#define SYSTEM_ARCH_SPECIFIC_ENDIAN_DIR "system/arch/generic/sysendian.h"
#define MACG3_BAREMETAL 1
#endif
