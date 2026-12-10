#include <math.h>
#include "shapes.h"

int32_t area(box b) { return b.width * b.height; }
int32_t sides(void) { return SIDES; }
double diagonal(double width, double height) { return sqrt(width*width + height*height); }
