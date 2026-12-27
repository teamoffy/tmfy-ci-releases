#include <stdio.h>
#include <string.h>
#include <zlib-ng.h>
int main(void) {
	const char *v = zlibng_version();
	printf("%s\n", v);
	return strcmp(v, ZLIBNG_VERSION) == 0 ? 0 : 3;
}
