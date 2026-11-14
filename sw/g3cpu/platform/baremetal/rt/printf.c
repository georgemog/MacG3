/* MacG3 Phase 1b: small vsnprintf for the firmware log (own code).
 * Supports %d %i %u %x %X %o %p %s %c %% %f %e(as %f), flags '-', '0', '+',
 * ' ', '#', width, precision, length h hh l ll z j t, and PearPC's %q
 * (= ll). Output is always NUL-terminated if size > 0. */
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

struct out { char *buf; size_t size, pos; };

static void put(struct out *o, char c)
{
	if (o->pos + 1 < o->size) o->buf[o->pos] = c;
	o->pos++;
}

static void pad(struct out *o, int n, char c) { while (n-- > 0) put(o, c); }

static void emit_num(struct out *o, uint64_t v, int neg, unsigned base, int upper,
		     int width, int prec, int left, int zero, char sign_ch, const char *prefix)
{
	char tmp[24];
	int n = 0;
	const char *dig = upper ? "0123456789ABCDEF" : "0123456789abcdef";
	if (v == 0 && prec != 0) tmp[n++] = '0';
	while (v) {
		/* base is 8, 10 or 16: avoid a 64-bit divide for 8/16 */
		unsigned d;
		if (base == 16) { d = v & 15; v >>= 4; }
		else if (base == 8) { d = v & 7; v >>= 3; }
		else { uint64_t q = v / 10; d = (unsigned)(v - q * 10); v = q; }
		tmp[n++] = dig[d];
	}
	int zeros = prec > n ? prec - n : 0;
	int plen = 0;
	while (prefix && prefix[plen]) plen++;
	int sl = (neg || sign_ch) ? 1 : 0;
	int total = n + zeros + plen + sl;
	if (!left && !(zero && prec < 0)) pad(o, width - total, ' ');
	if (neg) put(o, '-'); else if (sign_ch) put(o, sign_ch);
	for (int i = 0; i < plen; i++) put(o, prefix[i]);
	if (!left && zero && prec < 0) pad(o, width - total, '0');
	pad(o, zeros, '0');
	while (n) put(o, tmp[--n]);
	if (left) pad(o, width - total, ' ');
}

static void emit_float(struct out *o, double x, int width, int prec, int left, char sign_ch)
{
	char tmp[48];
	int n = 0;
	if (prec < 0) prec = 6;
	if (prec > 9) prec = 9;
	int neg = x < 0;
	if (neg) x = -x;
	if (x != x) { tmp[n++] = 'n'; tmp[n++] = 'a'; tmp[n++] = 'n'; }
	else if (x > 1e18) { tmp[n++] = 'f'; tmp[n++] = 'n'; tmp[n++] = 'i'; tmp[n++] = '+'; }
	else {
		uint64_t scale = 1;
		for (int i = 0; i < prec; i++) scale *= 10;
		uint64_t ip = (uint64_t)x;
		double frac = x - (double)ip;
		uint64_t fp = (uint64_t)(frac * (double)scale + 0.5);
		if (fp >= scale) { fp -= scale; ip++; }
		for (int i = 0; i < prec; i++) { tmp[n++] = '0' + (fp % 10); fp /= 10; }
		if (prec) tmp[n++] = '.';
		do { tmp[n++] = '0' + (ip % 10); ip /= 10; } while (ip);
	}
	int sl = (neg || sign_ch) ? 1 : 0;
	if (!left) pad(o, width - n - sl, ' ');
	if (neg) put(o, '-'); else if (sign_ch) put(o, sign_ch);
	while (n) put(o, tmp[--n]);
	if (left) pad(o, width - n - sl, ' ');
}

int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap)
{
	struct out o = { buf, size, 0 };
	for (; *fmt; fmt++) {
		if (*fmt != '%') { put(&o, *fmt); continue; }
		fmt++;
		int left = 0, zero = 0, alt = 0; char sign_ch = 0;
		for (;; fmt++) {
			if (*fmt == '-') left = 1;
			else if (*fmt == '0') zero = 1;
			else if (*fmt == '+') sign_ch = '+';
			else if (*fmt == ' ') { if (!sign_ch) sign_ch = ' '; }
			else if (*fmt == '#') alt = 1;
			else break;
		}
		int width = 0, prec = -1;
		if (*fmt == '*') { width = va_arg(ap, int); if (width < 0) { left = 1; width = -width; } fmt++; }
		else while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
		if (*fmt == '.') {
			fmt++; prec = 0;
			if (*fmt == '*') { prec = va_arg(ap, int); fmt++; }
			else while (*fmt >= '0' && *fmt <= '9') prec = prec * 10 + (*fmt++ - '0');
		}
		int lng = 0;
		for (;; fmt++) {
			if (*fmt == 'l') lng++;
			else if (*fmt == 'q') lng = 2;
			else if (*fmt == 'h') ;
			else if (*fmt == 'z' || *fmt == 't') lng = 0;
			else if (*fmt == 'j') lng = 2;
			else break;
		}
		char c = *fmt;
		if (!c) break;
		switch (c) {
		case 'd': case 'i': {
			int64_t v = lng >= 2 ? va_arg(ap, long long) : lng == 1 ? va_arg(ap, long) : va_arg(ap, int);
			emit_num(&o, v < 0 ? -(uint64_t)v : (uint64_t)v, v < 0, 10, 0, width, prec, left, zero, sign_ch, 0);
			break; }
		case 'u': case 'x': case 'X': case 'o': {
			uint64_t v = lng >= 2 ? va_arg(ap, unsigned long long) : lng == 1 ? va_arg(ap, unsigned long) : va_arg(ap, unsigned);
			unsigned base = c == 'u' ? 10 : c == 'o' ? 8 : 16;
			const char *pre = (alt && v && base == 16) ? (c == 'X' ? "0X" : "0x") : (alt && base == 8) ? "0" : 0;
			emit_num(&o, v, 0, base, c == 'X', width, prec, left, zero, 0, pre);
			break; }
		case 'p':
			emit_num(&o, (uintptr_t)va_arg(ap, void *), 0, 16, 0, width, prec, left, zero, 0, "0x");
			break;
		case 'c': {
			char ch = (char)va_arg(ap, int);
			if (!left) pad(&o, width - 1, ' ');
			put(&o, ch);
			if (left) pad(&o, width - 1, ' ');
			break; }
		case 's': {
			const char *s = va_arg(ap, const char *);
			if (!s) s = "(null)";
			int len = 0;
			while (s[len] && (prec < 0 || len < prec)) len++;
			if (!left) pad(&o, width - len, ' ');
			for (int i = 0; i < len; i++) put(&o, s[i]);
			if (left) pad(&o, width - len, ' ');
			break; }
		case 'f': case 'F': case 'e': case 'g': case 'G': case 'E':
			emit_float(&o, va_arg(ap, double), width, prec, left, sign_ch);
			break;
		case '%': put(&o, '%'); break;
		default: put(&o, '%'); put(&o, c); break;
		}
	}
	if (size) buf[o.pos < size ? o.pos : size - 1] = 0;
	return (int)o.pos;
}

int snprintf(char *buf, size_t size, const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	int r = vsnprintf(buf, size, fmt, ap);
	va_end(ap);
	return r;
}
