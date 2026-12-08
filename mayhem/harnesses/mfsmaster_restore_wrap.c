/*
 * Input-staging wrapper for the mfsmaster_restore fuzz target.
 *
 * `mfsmaster restore` loads <DATA_PATH>/metadata.mfs, and DATA_PATH comes from the config file,
 * so the master never reads a file named on its command line. This wrapper takes the fuzz input
 * as argv[1] (@@), copies it into a per-process $TMPDIR directory (stage_dir.h) as metadata.mfs, writes an mfsmaster.cfg
 * whose DATA_PATH is that directory, and runs the unmodified mfsmaster main as
 * `mfsmaster -c <cfg> -f restore`. The directory (and anything the master wrote there: lock,
 * metadata backups) is removed at exit, or by the next exec if this one is killed.
 *
 * Linked into mfsmaster's own objects with -Wl,--wrap=main: the C runtime calls __wrap_main,
 * __real_main is upstream's main() (mfscommon/main.c).
 */
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "stage_dir.h"

int __real_main(int argc, char **argv);

static int copy_file(const char *src, const char *dst) {
	char buf[65536];
	ssize_t n;
	int in, out;

	in = open(src, O_RDONLY);
	if (in < 0) return -1;
	out = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (out < 0) {
		close(in);
		return -1;
	}
	while ((n = read(in, buf, sizeof(buf))) > 0) {
		if (write(out, buf, (size_t)n) != n) {
			close(in);
			close(out);
			return -1;
		}
	}
	close(in);
	close(out);
	return n < 0 ? -1 : 0;
}

int __wrap_main(int argc, char **argv) {
	char meta[512], cfg[512];
	FILE *f;

	if (argc != 2 || argv[1][0] == '-') {
		return __real_main(argc, argv);
	}
	if (stage_create("mfsrestore") < 0) {
		return 1;
	}
	snprintf(meta, sizeof(meta), "%s/metadata.mfs", stage_dir);
	snprintf(cfg, sizeof(cfg), "%s/mfsmaster.cfg", stage_dir);
	if (copy_file(argv[1], meta) < 0) {
		perror("stage metadata.mfs");
		return 1;
	}
	f = fopen(cfg, "w");
	if (f == NULL) {
		perror("write mfsmaster.cfg");
		return 1;
	}
	fprintf(f, "DATA_PATH = %s\n", stage_dir);
	fprintf(f, "EXPORTS_FILENAME = /mayhem/mfsdata/mfsexports.cfg\n");
	fprintf(f, "TOPOLOGY_FILENAME = /mayhem/mfsdata/mfstopology.cfg\n");
	fclose(f);

	char *nargv[] = {argv[0], "-c", cfg, "-f", "restore", NULL};
	return __real_main(5, nargv);
}
