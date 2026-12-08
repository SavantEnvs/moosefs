/*
 * Per-process staging directory shared by the input-staging wrappers.
 *
 * Each process stages its input under $TMPDIR/<prefix>.<pid> (TMPDIR defaults to /tmp). The
 * directory is removed at exit, but atexit() never runs when ASan aborts, the timeout kills the
 * process or the program calls _exit(). So, before creating its own directory, every process also
 * removes any <prefix>.<pid> directory whose pid no longer exists (and a stale one under its own
 * pid). Directories of live processes are left alone, so parallel fuzzers don't disturb each other.
 * Stale directories therefore never outlive the next exec.
 */
#ifndef MAYHEM_STAGE_DIR_H
#define MAYHEM_STAGE_DIR_H

#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

static char stage_dir[256];

/* remove a staging directory and the plain files in it (the tools write no subdirectories) */
static void stage_rmdir(const char *dir) {
	char path[512];
	DIR *d;
	struct dirent *de;

	d = opendir(dir);
	if (d != NULL) {
		while ((de = readdir(d)) != NULL) {
			if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
			snprintf(path, sizeof(path), "%s/%s", dir, de->d_name);
			unlink(path);
		}
		closedir(d);
	}
	rmdir(dir);
}

static void stage_cleanup(void) {
	if (stage_dir[0]) stage_rmdir(stage_dir);
}

static const char *stage_tmpdir(void) {
	const char *t = getenv("TMPDIR");
	return (t != NULL && t[0] != '\0') ? t : "/tmp";
}

/* reap dead processes' <prefix>.<pid> dirs, then create ours; returns 0 on success */
static int stage_create(const char *prefix) {
	const char *tmp = stage_tmpdir();
	size_t plen = strlen(prefix);
	char path[512];
	DIR *d;
	struct dirent *de;

	d = opendir(tmp);
	if (d != NULL) {
		while ((de = readdir(d)) != NULL) {
			char *end;
			long pid;

			if (strncmp(de->d_name, prefix, plen) != 0 || de->d_name[plen] != '.') continue;
			pid = strtol(de->d_name + plen + 1, &end, 10);
			if (*end != '\0' || pid <= 0) continue;
			if (pid != (long)getpid() && !(kill((pid_t)pid, 0) < 0 && errno == ESRCH)) continue;
			snprintf(path, sizeof(path), "%s/%s", tmp, de->d_name);
			stage_rmdir(path);
		}
		closedir(d);
	}
	snprintf(stage_dir, sizeof(stage_dir), "%s/%s.%ld", tmp, prefix, (long)getpid());
	if (mkdir(stage_dir, 0700) < 0) {
		perror("mkdir stage dir");
		stage_dir[0] = '\0';
		return -1;
	}
	atexit(stage_cleanup);
	return 0;
}

#endif
