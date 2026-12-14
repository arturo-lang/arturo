#include <stddef.h>
#include <stdint.h>

#define SIDES 4

typedef struct { int32_t width, height; } box;

typedef struct { const char* name; void* data; int32_t size; } blob;
