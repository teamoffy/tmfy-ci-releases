#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zstd.h>
int main(void) {
	const char *msg = "ci-releases";
	size_t cap = ZSTD_compressBound(strlen(msg));
	char *cbuf = malloc(cap);
	char *dbuf = malloc(strlen(msg) + 1);
	size_t clen = ZSTD_compress(cbuf, cap, msg, strlen(msg), 19);
	size_t dlen = ZSTD_decompress(dbuf, strlen(msg) + 1, cbuf, clen);
	int ok = clen > 0 && !ZSTD_isError(clen) && dlen == strlen(msg) &&
	         !ZSTD_isError(dlen) && memcmp(dbuf, msg, dlen) == 0;
	printf("%s\n", ZSTD_versionString());
	free(cbuf);
	free(dbuf);
	return ok ? 0 : 3;
}
