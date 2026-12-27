/* stdlib.h for WASI: declares qsort_r(), which wasi-libc contains but does not
 * declare. gnulib's savedir module refers to it. */
#ifndef LODEBEAR_WASI_STDLIB_H
#define LODEBEAR_WASI_STDLIB_H

#include_next <stdlib.h>

void qsort_r(void *, size_t, size_t, int (*)(const void *, const void *, void *), void *);

#endif
