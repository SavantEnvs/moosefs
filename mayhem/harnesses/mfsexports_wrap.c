/*
 * mfsexports.cfg parser fuzz target (mfsmaster/exports.c: exports_loadexports/exports_parseline).
 *
 * Linked into mfsmaster's own instrumented objects with -Wl,--wrap=main. Given the fuzz input as
 * argv[1] (@@), it writes a one-line master config naming that file as EXPORTS_FILENAME, loads it
 * with the master's cfg_load(), and runs exports_init(), which is exactly what mfsmaster does at
 * startup to parse mfsexports.cfg (net/mask ranges, option lists, sclass groups, umask/time
 * options, md5 passwords). It then exits without starting the master's network loop.
 * Exit status: 0 when at least one export was accepted, 1 otherwise.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int __real_main(int argc, char **argv);
int cfg_load(const char *configfname, int _lu);
int exports_init(void);

int __wrap_main(int argc, char **argv) {
	char cfg[] = "/tmp/mfsexports-cfg.XXXXXX";
	FILE *f;
	int fd, ret;

	if (argc != 2 || argv[1][0] == '-') {
		return __real_main(argc, argv);
	}
	fd = mkstemp(cfg);
	if (fd < 0 || (f = fdopen(fd, "w")) == NULL) {
		perror("mkstemp");
		return 1;
	}
	fprintf(f, "EXPORTS_FILENAME = %s\n", argv[1]);
	fclose(f);
	ret = cfg_load(cfg, 0);
	unlink(cfg);
	if (ret < 0) {
		fprintf(stderr, "cfg_load failed\n");
		return 1;
	}
	return exports_init() < 0 ? 1 : 0;
}
