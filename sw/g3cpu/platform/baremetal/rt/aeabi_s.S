/* MacG3 Phase 1b: AEABI division entry points with two-register results.
 * 64-bit values in register pairs follow memory order (LDRD), so the same
 * code is right for LE and BE8. */
	.syntax unified
	.arm
	.text

	.global	__aeabi_uidivmod
__aeabi_uidivmod:			@ r0 = n / d, r1 = n % d
	push	{r0, r1, r4, lr}
	bl	__aeabi_uidiv
	pop	{r1, r2}
	mls	r1, r0, r2, r1
	pop	{r4, pc}

	.global	__aeabi_idivmod
__aeabi_idivmod:
	push	{r0, r1, r4, lr}
	bl	__aeabi_idiv
	pop	{r1, r2}
	mls	r1, r0, r2, r1
	pop	{r4, pc}

	.global	__aeabi_uldivmod
__aeabi_uldivmod:			@ {r0,r1} = n / d, {r2,r3} = n % d
	push	{r4, lr}
	sub	sp, sp, #16
	add	r4, sp, #8
	str	r4, [sp]
	bl	__macg3_udivmod64
	ldrd	r2, r3, [sp, #8]
	add	sp, sp, #16
	pop	{r4, pc}

	.global	__aeabi_ldivmod
__aeabi_ldivmod:
	push	{r4, lr}
	sub	sp, sp, #16
	add	r4, sp, #8
	str	r4, [sp]
	bl	__macg3_divmod64
	ldrd	r2, r3, [sp, #8]
	add	sp, sp, #16
	pop	{r4, pc}
