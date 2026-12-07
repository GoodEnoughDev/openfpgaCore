/* The few C library calls audio.c makes, for the bare-metal coprocessor. */
#include <stddef.h>
#include <stdint.h>
extern char __heap_start[];
static char *heap = __heap_start;
void *memset(void *d, int c, size_t n) { char *p = d; while (n--) *p++ = (char)c; return d; }
void *memcpy(void *d, const void *s, size_t n) { char *p = d; const char *q = s; while (n--) *p++ = *q++; return d; }
void *calloc(size_t n, size_t s) { size_t b = (n * s + 7) & ~(size_t)7; char *p = heap; heap += b; return memset(p, 0, b); }
void free(void *p) { (void)p; }
int abs(int x) { return x < 0 ? -x : x; }
