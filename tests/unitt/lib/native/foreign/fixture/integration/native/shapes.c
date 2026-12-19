#include <math.h>
#include "shapes.h"

int32_t area(box b) { return b.width * b.height; }
int32_t sides(void) { return SIDES; }
double diagonal(double width, double height) { return sqrt(width*width + height*height); }
blob emptyBlob(void) { blob b = { NULL, NULL, 0 }; return b; }
blob namedBlob(void) { static int32_t n = 7; blob b = { "seven", &n, 4 }; return b; }
int32_t blobSize(blob b) { return (b.name == NULL || b.data == NULL) ? -1 : b.size; }
