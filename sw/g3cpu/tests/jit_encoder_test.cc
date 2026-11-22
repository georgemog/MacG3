/*
 * MacG3 J1-U: golden tests for the ARMv7 JIT's A32 encoder
 * (src/cpu/cpu_jitc_armv7/armv7asm.h in the patched PearPC tree).
 *
 * Every case is an encoder call and the GNU assembler text for the same
 * instruction. The program prints one line per case:
 *
 *     <hex word>\t<asm text>
 *
 * with the word in architectural (instruction) order, i.e. un-swapped on a
 * BE8 host. Two ways to check it:
 *
 *   jit_encoder_test.sh <patched-tree>          (CI, any host with g++)
 *       compiles this file natively against the tree and diffs the output
 *       with jit_encoder_golden.txt;
 *   jit_encoder_test.sh <patched-tree> --regen  (build box, needs
 *       arm-linux-gnueabihf-as/objdump) assembles the asm texts with GNU as
 *       and writes the golden file from objdump's words, then diffs.
 *
 * So the golden words come from the reference assembler, never from the
 * encoder under test. Add a case for every new encoder or operand form.
 */
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <cstdlib>

#include "system/types.h"   /* stand-in from jit_encoder_test.sh */
#include "cpu/cpu_jitc_armv7/armv7asm.h"

static int ncase = 0;

static uint32 arch(uint32 w)
{
#if __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
	return w;
#else
	return __builtin_bswap32(w);   /* undo INSN_TO_LE on a BE host */
#endif
}

static void T(uint32 w, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static void T(uint32 w, const char *fmt, ...)
{
	char buf[128];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof buf, fmt, ap);
	va_end(ap);
	printf("%08x\t%s\n", arch(w), buf);
	ncase++;
}

static const char *CC[] = {"eq", "ne", "cs", "cc", "mi", "pl", "vs", "vc",
                           "hi", "ls", "ge", "lt", "gt", "le", ""};
static const char *SH[] = {"lsl", "lsr", "asr", "ror"};

/* imm12 operand: the encoder's (rot, imm8) as a value */
static uint32 imm_val(uint32 enc)
{
	uint32 v = enc & 0xff, r = ((enc >> 8) & 0xf) * 2;
	return r ? (v >> r) | (v << (32 - r)) : v;
}

/* a shift operand "rM, lsl #n" in GNU syntax (lsl #0 = plain rM; the
 * encoder takes lsr/asr #32 as 0 in the field) */
static const char *shop(int rm, unsigned t, unsigned n)
{
	static char b[32];
	if (n == 0 && t == ARM_SHIFT_LSL) snprintf(b, sizeof b, "r%d", rm);
	else snprintf(b, sizeof b, "r%d, %s #%u", rm, SH[t], n);
	return b;
}

int main()
{
	/* --- immediate encoding helper -------------------------------------- */
	static const uint32 imms[] = {0, 1, 0xff, 0x100, 0x3fc, 0xff000000, 0xf000000f,
	                              0x0003fc00, 0x80000000, 0xc0000003, 0x00ab0000};
	for (uint32 v : imms) {
		uint32 e;
		if (!arm_try_encode_imm12(v, &e)) { fprintf(stderr, "imm12 %08x not encodable\n", v); return 1; }
		if (imm_val(e) != v) { fprintf(stderr, "imm12 %08x round trip %08x\n", v, imm_val(e)); return 1; }
		T(arm_mov_imm(ARM_CC_AL, 0, 3, e), "mov r3, #0x%x", v);
	}
	static const uint32 bad[] = {0x101, 0x102, 0xfff, 0x12345678, 0x00ff00ff, 0x1fe00001};
	for (uint32 v : bad) {
		uint32 e;
		if (arm_try_encode_imm12(v, &e)) { fprintf(stderr, "imm12 %08x wrongly encodable\n", v); return 1; }
	}

	/* --- data processing, immediate -------------------------------------- */
	struct { const char *n; uint32 (*f)(unsigned, int, int, int, uint32); } dpi[] = {
		{"add", arm_add_imm}, {"sub", arm_sub_imm}, {"rsb", arm_rsb_imm},
		{"and", arm_and_imm}, {"orr", arm_orr_imm}, {"eor", arm_eor_imm},
		{"bic", arm_bic_imm}, {"adc", arm_adc_imm}, {"sbc", arm_sbc_imm},
	};
	for (auto &d : dpi) {
		uint32 e = 0; arm_try_encode_imm12(0xff0, &e);
		T(d.f(ARM_CC_AL, 0, 1, 2, e), "%s r1, r2, #0xff0", d.n);
		T(d.f(ARM_CC_AL, 1, 12, 11, 0x0ff), "%ss r12, r11, #0xff", d.n);
		T(d.f(ARM_CC_NE, 0, 0, 14, 4), "%sne r0, lr, #4", d.n);
	}
	T(arm_mov_imm(ARM_CC_EQ, 1, 9, 1), "movseq r9, #1");
	T(arm_mvn_imm(ARM_CC_AL, 0, 4, 0), "mvn r4, #0");
	T(arm_mvn_imm(ARM_CC_AL, 0, 4, 0x4ff), "mvn r4, #0xff000000");
	T(arm_cmp_imm(ARM_CC_AL, 5, 0), "cmp r5, #0");
	{ uint32 e = 0; arm_try_encode_imm12(0xff0000, &e); T(arm_cmp_imm(ARM_CC_GT, 10, e), "cmpgt r10, #0xff0000"); }
	T(arm_cmn_imm(ARM_CC_AL, 7, 1), "cmn r7, #1");
	{ uint32 e = 0; arm_try_encode_imm12(0x80000000, &e); T(arm_tst_imm(ARM_CC_AL, 2, e), "tst r2, #0x80000000"); }
	T(arm_teq_imm(ARM_CC_AL, 3, 0x0f), "teq r3, #15");

	/* --- data processing, register (immediate shift) ----------------------- */
	for (unsigned t = 0; t < 4; t++) {
		unsigned ns[] = {0, 1, 7, 31};
		for (unsigned n : ns) {
			if (t == ARM_SHIFT_ROR && n == 0) continue;   /* ror #0 = rrx */
			if ((t == ARM_SHIFT_LSR || t == ARM_SHIFT_ASR) && n == 0) continue;  /* = #32 */
			T(arm_add_reg(ARM_CC_AL, 0, 1, 2, 3, t, n), "add r1, r2, %s", shop(3, t, n));
			T(arm_sub_reg(ARM_CC_AL, 1, 4, 5, 6, t, n), "subs r4, r5, %s", shop(6, t, n));
			T(arm_orr_reg(ARM_CC_AL, 0, 7, 8, 9, t, n), "orr r7, r8, %s", shop(9, t, n));
			T(arm_eor_reg(ARM_CC_AL, 0, 10, 11, 12, t, n), "eor r10, r11, %s", shop(12, t, n));
			T(arm_cmp_reg(ARM_CC_AL, 0, 12, t, n), "cmp r0, %s", shop(12, t, n));
		}
	}
	T(arm_mov_reg(ARM_CC_AL, 0, 0, 0), "mov r0, r0");
	T(arm_mov_reg(ARM_CC_LT, 1, 12, 3), "movslt r12, r3");
	T(arm_mvn_reg(ARM_CC_AL, 0, 2, 9), "mvn r2, r9");
	T(arm_rsb_reg(ARM_CC_AL, 0, 1, 2, 3), "rsb r1, r2, r3");
	T(arm_and_reg(ARM_CC_AL, 1, 1, 2, 3), "ands r1, r2, r3");
	T(arm_bic_reg(ARM_CC_AL, 0, 4, 5, 6), "bic r4, r5, r6");
	T(arm_tst_reg(ARM_CC_AL, 7, 8), "tst r7, r8");
	T(arm_adc_reg(ARM_CC_AL, 1, 0, 1, 2), "adcs r0, r1, r2");
	T(arm_sbc_reg(ARM_CC_AL, 0, 3, 4, 5), "sbc r3, r4, r5");
	T(arm_dp_reg(ARM_CC_AL, 0xBu, 1, 3, 0, 12, ARM_SHIFT_LSL, 0), "cmn r3, r12");
	for (unsigned c = 0; c < 15; c++)
		T(arm_add_reg(c, 0, 1, 2, 3, ARM_SHIFT_LSL, 0), "add%s r1, r2, r3", CC[c]);

	/* --- shifts (immediate and register) ----------------------------------- */
	T(arm_lsl_imm(ARM_CC_AL, 0, 1, 2, 5), "lsl r1, r2, #5");
	T(arm_lsr_imm(ARM_CC_AL, 0, 1, 2, 31), "lsr r1, r2, #31");
	T(arm_asr_imm(ARM_CC_AL, 1, 1, 2, 1), "asrs r1, r2, #1");
	T(arm_ror_imm(ARM_CC_AL, 0, 1, 2, 16), "ror r1, r2, #16");
	T(arm_lsl_reg(ARM_CC_AL, 0, 3, 4, 5), "lsl r3, r4, r5");
	T(arm_lsr_reg(ARM_CC_AL, 0, 3, 4, 5), "lsr r3, r4, r5");
	T(arm_asr_reg(ARM_CC_AL, 1, 3, 4, 5), "asrs r3, r4, r5");
	T(arm_ror_reg(ARM_CC_AL, 0, 3, 4, 5), "ror r3, r4, r5");

	/* --- movw / movt -------------------------------------------------------- */
	T(arm_movw(ARM_CC_AL, 0, 0x0000), "movw r0, #0");
	T(arm_movw(ARM_CC_AL, 12, 0xabcd), "movw r12, #0xabcd");
	T(arm_movt(ARM_CC_AL, 12, 0x1234), "movt r12, #0x1234");
	T(arm_movt(ARM_CC_NE, 3, 0xffff), "movtne r3, #0xffff");

	/* --- multiply / divide -------------------------------------------------- */
	T(arm_mul(ARM_CC_AL, 0, 1, 2, 3), "mul r1, r2, r3");
	T(arm_mul(ARM_CC_AL, 1, 4, 5, 6), "muls r4, r5, r6");
	T(arm_mla(ARM_CC_AL, 0, 1, 2, 3, 4), "mla r1, r2, r3, r4");
	T(arm_umull(ARM_CC_AL, 0, 2, 3, 4, 5), "umull r3, r2, r5, r4");
	T(arm_smull(ARM_CC_AL, 0, 2, 3, 4, 5), "smull r3, r2, r5, r4");
	T(arm_udiv(ARM_CC_AL, 1, 2, 3), "udiv r1, r2, r3");
	T(arm_sdiv(ARM_CC_AL, 1, 2, 3), "sdiv r1, r2, r3");

	/* --- load / store -------------------------------------------------------- */
	int offs[] = {0, 4, 4095, -4, -4095};
	for (int o : offs) {
		T(arm_ldr_imm(ARM_CC_AL, 0, 11, o), "ldr r0, [r11, #%d]", o);
		T(arm_str_imm(ARM_CC_AL, 12, 11, o), "str r12, [r11, #%d]", o);
		T(arm_ldrb_imm(ARM_CC_AL, 1, 2, o), "ldrb r1, [r2, #%d]", o);
		T(arm_strb_imm(ARM_CC_AL, 1, 2, o), "strb r1, [r2, #%d]", o);
	}
	int hoffs[] = {0, 2, 255, -2, -255};
	for (int o : hoffs) {
		T(arm_ldrh_imm(ARM_CC_AL, 3, 4, o), "ldrh r3, [r4, #%d]", o);
		T(arm_strh_imm(ARM_CC_AL, 3, 4, o), "strh r3, [r4, #%d]", o);
	}
	T(arm_ldr_reg(ARM_CC_AL, 0, 1, 2, 0), "ldr r0, [r1, r2]");
	T(arm_ldr_reg(ARM_CC_AL, 0, 1, 2, 2), "ldr r0, [r1, r2, lsl #2]");
	T(arm_str_reg(ARM_CC_AL, 3, 4, 5, 0), "str r3, [r4, r5]");
	T(arm_str_reg(ARM_CC_AL, 3, 4, 5, 4), "str r3, [r4, r5, lsl #4]");
	T(arm_ldrb_reg(ARM_CC_AL, 3, 0, 2), "ldrb r3, [r0, r2]");
	T(arm_strb_reg(ARM_CC_AL, 3, 0, 2), "strb r3, [r0, r2]");
	T(arm_ldrh_reg(ARM_CC_AL, 3, 0, 2), "ldrh r3, [r0, r2]");
	T(arm_strh_reg(ARM_CC_AL, 3, 0, 2), "strh r3, [r0, r2]");
	T(arm_ldrh_reg(ARM_CC_NE, 12, 10, 1), "ldrhne r12, [r10, r1]");
	T(arm_add_reg(ARM_CC_AL, 0, 1, 10, 1, ARM_SHIFT_LSL, 4), "add r1, r10, r1, lsl #4");
	T(arm_bic_imm(ARM_CC_AL, 0, 3, 0, 0xeff), "bic r3, r0, #0xff0");

	/* --- bit fields, misc ---------------------------------------------------- */
	T(arm_bfi(ARM_CC_AL, 1, 2, 0, 1), "bfi r1, r2, #0, #1");
	T(arm_bfi(ARM_CC_AL, 1, 2, 28, 4), "bfi r1, r2, #28, #4");
	T(arm_bfi(ARM_CC_AL, 3, 4, 0, 32), "bfi r3, r4, #0, #32");
	T(arm_ubfx(ARM_CC_AL, 1, 2, 12, 10), "ubfx r1, r2, #12, #10");
	T(arm_ubfx(ARM_CC_AL, 1, 2, 31, 1), "ubfx r1, r2, #31, #1");
	T(arm_sbfx(ARM_CC_AL, 1, 2, 0, 16), "sbfx r1, r2, #0, #16");
	T(arm_clz(ARM_CC_AL, 5, 6), "clz r5, r6");
	T(arm_rev(ARM_CC_AL, 5, 6), "rev r5, r6");
	T(arm_rev16(ARM_CC_AL, 5, 6), "rev16 r5, r6");
	T(arm_rbit(ARM_CC_AL, 5, 6), "rbit r5, r6");
	T(arm_sxtb(ARM_CC_AL, 7, 8), "sxtb r7, r8");
	T(arm_sxth(ARM_CC_AL, 7, 8), "sxth r7, r8");
	T(arm_uxtb(ARM_CC_AL, 7, 8), "uxtb r7, r8");
	T(arm_uxth(ARM_CC_AL, 7, 8), "uxth r7, r8");

	/* --- branches: offsets in words relative to the branch itself; the asm
	 * text uses ". + bytes" (GNU as resolves it locally) --------------------- */
	int bofs[] = {0, 1, 2, -1, -2, 100, -100, 0x7fffff, -0x800000 + 2};
	for (int o : bofs) {
		T(arm_b(ARM_CC_AL, o), "b .%+d", o * 4);
		T(arm_bl(ARM_CC_AL, o), "bl .%+d", o * 4);
	}
	for (unsigned c = 0; c < 15; c++) T(arm_b(c, 3), "b%s .+12", CC[c]);
	T(arm_bx(ARM_CC_AL, 14), "bx lr");
	T(arm_bx(ARM_CC_NE, 3), "bxne r3");
	T(arm_blx_reg(ARM_CC_AL, 12), "blx r12");

	/* --- misc ---------------------------------------------------------------- */
	T(arm_nop(), "nop");
	T(arm_push(ARM_CC_AL, 0x4ff0), "push {r4-r11, lr}");
	T(arm_pop(ARM_CC_AL, 0x8ff0), "pop {r4-r11, pc}");

	/* --- VFPv3 (jit/0141, J3) ---------------------------------------------- */
	int voff[] = {0, 8, 136, 384, 1020, -8, -1020};
	for (int o : voff) {
		T(arm_vldr_d(ARM_CC_AL, 3, 11, o), "vldr d3, [r11, #%d]", o);
		T(arm_vstr_d(ARM_CC_AL, 17, 11, o), "vstr d17, [r11, #%d]", o);
	}
	int vr[][3] = {{0, 1, 2}, {15, 14, 13}, {16, 17, 31}, {31, 0, 16}, {7, 24, 9}};
	for (auto &v : vr) {
		T(arm_vadd_f64(ARM_CC_AL, v[0], v[1], v[2]), "vadd.f64 d%d, d%d, d%d", v[0], v[1], v[2]);
		T(arm_vsub_f64(ARM_CC_AL, v[0], v[1], v[2]), "vsub.f64 d%d, d%d, d%d", v[0], v[1], v[2]);
		T(arm_vmul_f64(ARM_CC_AL, v[0], v[1], v[2]), "vmul.f64 d%d, d%d, d%d", v[0], v[1], v[2]);
		T(arm_vdiv_f64(ARM_CC_AL, v[0], v[1], v[2]), "vdiv.f64 d%d, d%d, d%d", v[0], v[1], v[2]);
		T(arm_vmov_f64(ARM_CC_AL, v[0], v[2]), "vmov.f64 d%d, d%d", v[0], v[2]);
		T(arm_vabs_f64(ARM_CC_AL, v[0], v[2]), "vabs.f64 d%d, d%d", v[0], v[2]);
		T(arm_vneg_f64(ARM_CC_AL, v[0], v[2]), "vneg.f64 d%d, d%d", v[0], v[2]);
		T(arm_vsqrt_f64(ARM_CC_AL, v[0], v[2]), "vsqrt.f64 d%d, d%d", v[0], v[2]);
		T(arm_vcmp_f64(ARM_CC_AL, v[0], v[2]), "vcmp.f64 d%d, d%d", v[0], v[2]);
		T(arm_vcmpe_f64(ARM_CC_AL, v[0], v[2]), "vcmpe.f64 d%d, d%d", v[0], v[2]);
		T(arm_vcmp_f64_zero(ARM_CC_AL, v[0]), "vcmp.f64 d%d, #0", v[0]);
		T(arm_vcvt_f64_f32(ARM_CC_AL, v[0], v[1]), "vcvt.f64.f32 d%d, s%d", v[0], v[1]);
		T(arm_vcvt_f32_f64(ARM_CC_AL, v[1], v[0]), "vcvt.f32.f64 s%d, d%d", v[1], v[0]);
		T(arm_vcvt_s32_f64(ARM_CC_AL, v[1], v[2]), "vcvt.s32.f64 s%d, d%d", v[1], v[2]);
		T(arm_vcvtr_s32_f64(ARM_CC_AL, v[1], v[2]), "vcvtr.s32.f64 s%d, d%d", v[1], v[2]);
		T(arm_vmov_rr_d(ARM_CC_AL, 2, 3, v[0]), "vmov r2, r3, d%d", v[0]);
		T(arm_vmov_d_rr(ARM_CC_AL, v[0], 12, 1), "vmov d%d, r12, r1", v[0]);
		T(arm_vmov_r_s(ARM_CC_AL, 1, v[1]), "vmov r1, s%d", v[1]);
		T(arm_vmov_s_r(ARM_CC_AL, v[2], 4), "vmov s%d, r4", v[2]);
	}
	T(arm_vmov_f64(ARM_CC_GE, 2, 3), "vmovge.f64 d2, d3");
	T(arm_vmov_f64(ARM_CC_LT, 2, 4), "vmovlt.f64 d2, d4");
	T(arm_vmrs(ARM_CC_AL, 2), "vmrs r2, fpscr");
	T(arm_vmrs(ARM_CC_AL, 15), "vmrs APSR_nzcv, fpscr");
	T(arm_vmsr(ARM_CC_AL, 2), "vmsr fpscr, r2");
	T(arm_vmsr(ARM_CC_NE, 12), "vmsrne fpscr, r12");

	fprintf(stderr, "%d encoder cases\n", ncase);
	return 0;
}
