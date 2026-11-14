/* MacG3 Phase 1b: first-fit heap with coalescing (own code, single
 * core, no locking). Blocks are 16-byte aligned; header = size | used. */
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

struct blk { size_t size; struct blk *next; size_t used; size_t pad; };	/* 16 bytes */
static struct blk *heap_head;

void heap_init(void *base, size_t size)
{
	uintptr_t b = ((uintptr_t)base + 15) & ~(uintptr_t)15;
	size -= b - (uintptr_t)base;
	heap_head = (struct blk *)b;
	heap_head->size = size & ~(size_t)15;
	heap_head->next = 0;
	heap_head->used = 0;
}

void *memalign(size_t align, size_t n)
{
	if (align < 16) align = 16;
	n = (n + 15) & ~(size_t)15;
	for (struct blk *b = heap_head; b; b = b->next) {
		if (b->used) continue;
		uintptr_t data = (uintptr_t)(b + 1);
		uintptr_t adata = (data + align - 1) & ~(uintptr_t)(align - 1);
		size_t lead = adata - data;
		if (lead && lead < sizeof(struct blk)) {	/* need room for a free lead block */
			adata += align; lead += align;
			if (lead < sizeof(struct blk)) continue;
		}
		if (b->size < sizeof(struct blk) + lead + n) continue;
		if (lead) {	/* split off a free block in front */
			struct blk *nb = (struct blk *)(adata - sizeof(struct blk));
			nb->size = b->size - lead;
			nb->next = b->next;
			nb->used = 0;
			b->size = lead;
			b->next = nb;
			b = nb;
		}
		if (b->size >= sizeof(struct blk) * 2 + n) {	/* split the tail */
			struct blk *t = (struct blk *)((uintptr_t)(b + 1) + n);
			t->size = b->size - sizeof(struct blk) - n;
			t->next = b->next;
			t->used = 0;
			b->size = sizeof(struct blk) + n;
			b->next = t;
		}
		b->used = 1;
		return b + 1;
	}
	return 0;
}

void *malloc(size_t n) { return memalign(16, n); }

void free(void *p)
{
	if (!p) return;
	struct blk *b = (struct blk *)p - 1;
	b->used = 0;
	/* coalesce the whole list (blocks are in address order) */
	for (struct blk *c = heap_head; c && c->next; ) {
		if (!c->used && !c->next->used && (uintptr_t)c + c->size == (uintptr_t)c->next) {
			c->size += c->next->size;
			c->next = c->next->next;
		} else {
			c = c->next;
		}
	}
}

size_t heap_free_bytes(void)
{
	size_t n = 0;
	for (struct blk *b = heap_head; b; b = b->next) if (!b->used) n += b->size;
	return n;
}
