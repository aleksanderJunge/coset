#ifndef COSET_CORE_H
#define COSET_CORE_H
#include <stddef.h>
char * _Nonnull coset_digest(const unsigned char * _Nullable, size_t);
typedef struct CosetReplica CosetReplica;
CosetReplica * _Nonnull coset_create(void);
void coset_destroy(CosetReplica * _Nullable);
char * _Nonnull coset_call(CosetReplica * _Nonnull, const char * _Nonnull);
void coset_release(char * _Nullable);
#endif
