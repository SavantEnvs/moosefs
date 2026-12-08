/*
 * Input-staging wrapper for the mfschunktool fuzz target.
 *
 * mfschunktool only reads a chunk file whose name matches chunk_<16 hex>_<8 hex>.mfs; any other
 * name is reported as "wrong chunk name format" without opening the header. Mayhem hands the
 * target its input under an arbitrary name (@@), so this wrapper copies the input into a per-process
 * $TMPDIR directory (stage_dir.h, reaped by the next exec if this one is killed) under a valid chunk name (taken from the input's own header when it has one,
 * so the name and header agree) and then runs the unmodified mfschunktool main on that copy.
 *
 * Linked into mfschunktool's own objects with -Wl,--wrap=main: the C runtime calls __wrap_main,
 * __real_main is upstream's main().
 */
#include <dirent.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "stage_dir.h"

int __real_main(int argc, char **argv);

static char stage_file[512];

static uint64_t be64(const unsigned char *p) {
	uint64_t v = 0;
	for (int i = 0; i < 8; i++) v = (v << 8) | p[i];
	return v;
}

static uint32_t be32(const unsigned char *p) {
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

int __wrap_main(int argc, char **argv) {
	unsigned char buf[65536];
	unsigned char hdr[20];
	uint64_t chunkid = 1;
	uint32_t version = 1;
	int in, out;
	ssize_t n;

	if (argc < 2 || argv[argc - 1][0] == '-') {
		return __real_main(argc, argv);
	}
	in = open(argv[argc - 1], O_RDONLY);
	if (in < 0) {
		return __real_main(argc, argv);
	}
	if (stage_create("mfschunktool") < 0) {
		return 1;
	}
	/* name the copy after the chunk id/version in the header (bytes 8..19), when present */
	n = pread(in, hdr, sizeof(hdr), 0);
	if (n == (ssize_t)sizeof(hdr)) {
		chunkid = be64(hdr + 8);
		version = be32(hdr + 16);
	}
	snprintf(stage_file, sizeof(stage_file), "%s/chunk_%016" PRIX64 "_%08" PRIX32 ".mfs", stage_dir,
	         chunkid, version);
	out = open(stage_file, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (out < 0) {
		perror("open stage file");
		return 1;
	}
	while ((n = read(in, buf, sizeof(buf))) > 0) {
		if (write(out, buf, (size_t)n) != n) {
			perror("write stage file");
			return 1;
		}
	}
	close(in);
	close(out);
	argv[argc - 1] = stage_file;
	return __real_main(argc, argv);
}
