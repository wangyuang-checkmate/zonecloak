/*
 * zcspike: the native helper of the system-zone experiments (ci/spike/zone.sh: E1, E2, E3, E5).
 *
 * Compiled on the runner with `xcrun clang`, installed root-owned for E2 and E5, never shipped.
 * It is a freshly built binary on purpose: privacy permissions the runner image grants to
 * /bin/bash must not decide what a helper of our own is allowed to do (research 1e).
 *
 *   zcspike change systemsetup ZONE OUT      run /usr/sbin/systemsetup -settimezone ZONE right here
 *   zcspike change asuser:UID ZONE OUT       run the same through `launchctl asuser UID`, that is in the
 *                                            Mach bootstrap and audit session of that user's login
 *   zcspike change link ZONE OUT [KEY...]    point /private/etc/localtime at TZDIR/ZONE with one rename(2),
 *                                            then notify_post(3) each KEY
 *   zcspike loop SECONDS MILLISECONDS        print "time abbreviation gmtoff" from localtime_r(3) again and
 *                                            again: a long-running process with no run loop
 *   zcspike sleep SECONDS                    stay alive and do nothing (a running daemon to look for, E5)
 *
 * `change` writes one JSON object to OUT: what was asked, the context it ran in (uid, euid, parent,
 * launchd's manager name for this process and, for asuser, for the user's bootstrap), what the tool
 * printed and its exit status, and the link before and after. The object is written to OUT.tmp and
 * renamed to OUT, so whoever waits for OUT never reads half of it. Nothing else is read or written.
 */

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <notify.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

/* Overridable only so that the link code can be tried out on another system; never on a Mac. */
#ifndef ETCDIR
#define ETCDIR "/private/etc"
#endif
#ifndef TZDIR
#define TZDIR "/var/db/timezone/zoneinfo"
#endif
#define LOCALTIME ETCDIR "/localtime"
#define OUTPUT_LIMIT 8192

static double now(void)
{
	struct timeval tv;
	gettimeofday(&tv, NULL);
	return (double)tv.tv_sec + (double)tv.tv_usec / 1e6;
}

static void pause_ms(long ms)
{
	struct timespec wait = { ms / 1000, (ms % 1000) * 1000000L };
	while (nanosleep(&wait, &wait) != 0 && errno == EINTR) {
	}
}

static void json_string(FILE *out, const char *text)
{
	const unsigned char *p;

	fputc('"', out);
	for (p = (const unsigned char *)(text ? text : ""); *p; p++) {
		switch (*p) {
		case '"': fputs("\\\"", out); break;
		case '\\': fputs("\\\\", out); break;
		case '\n': fputs("\\n", out); break;
		case '\r': fputs("\\r", out); break;
		case '\t': fputs("\\t", out); break;
		default:
			/* Bytes outside printable ASCII are escaped one by one: the result is always valid JSON. */
			if (*p < 0x20 || *p >= 0x7f) {
				fprintf(out, "\\u%04x", *p);
			} else {
				fputc(*p, out);
			}
		}
	}
	fputc('"', out);
}

static void link_text(char *buffer, size_t size)
{
	ssize_t length = readlink(LOCALTIME, buffer, size - 1);
	if (length < 0) {
		snprintf(buffer, size, "(readlink: %s)", strerror(errno));
		return;
	}
	buffer[length] = '\0';
}

static void read_file(const char *path, char *buffer, size_t size)
{
	FILE *in = fopen(path, "r");
	size_t length = 0;

	buffer[0] = '\0';
	if (in == NULL) {
		return;
	}
	length = fread(buffer, 1, size - 1, in);
	buffer[length] = '\0';
	fclose(in);
}

/*
 * Runs argv[0] with argv, nothing on its input, its output and errors in two files next to OUT.
 * Gives up after `limit` seconds. Returns the exit status (128 + signal when killed, -1 when it
 * could not be started, -2 when its status could not be collected: `wait_error` says why) and
 * fills `out_text` and `err_text`.
 */
static int run(char *const argv[], const char *scratch, double limit,
	       char *out_text, char *err_text, size_t size, int *timed_out, char *wait_error, size_t wait_size)
{
	char out_path[PATH_MAX], err_path[PATH_MAX];
	posix_spawn_file_actions_t actions;
	pid_t pid;
	int status = 0, rc, waited = 0;
	double deadline;

	*timed_out = 0;
	out_text[0] = err_text[0] = '\0';
	if (wait_error != NULL && wait_size > 0) {
		wait_error[0] = '\0';
	}
	snprintf(out_path, sizeof(out_path), "%s.stdout", scratch);
	snprintf(err_path, sizeof(err_path), "%s.stderr", scratch);
	posix_spawn_file_actions_init(&actions);
	posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
	posix_spawn_file_actions_addopen(&actions, 1, out_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	posix_spawn_file_actions_addopen(&actions, 2, err_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	rc = posix_spawn(&pid, argv[0], &actions, NULL, argv, environ);
	posix_spawn_file_actions_destroy(&actions);
	if (rc != 0) {
		snprintf(err_text, size, "posix_spawn %s: %s", argv[0], strerror(rc));
		unlink(out_path);
		unlink(err_path);
		return -1;
	}
	deadline = now() + limit;
	for (;;) {
		pid_t done = waitpid(pid, &status, WNOHANG);
		if (done == pid) {
			waited = 1;
			break;
		}
		if (done < 0 && errno != EINTR) {
			/* The child's status is lost: say so rather than report a made-up exit status. */
			if (wait_error != NULL && wait_size > 0) {
				snprintf(wait_error, wait_size, "waitpid: %s", strerror(errno));
			}
			break;
		}
		if (now() > deadline) {
			*timed_out = 1;
			kill(pid, SIGKILL);
			if (waitpid(pid, &status, 0) == pid) {
				waited = 1;
			} else if (wait_error != NULL && wait_size > 0) {
				snprintf(wait_error, wait_size, "waitpid after SIGKILL: %s", strerror(errno));
			}
			break;
		}
		pause_ms(50);
	}
	read_file(out_path, out_text, size);
	read_file(err_path, err_text, size);
	unlink(out_path);
	unlink(err_path);
	if (!waited) {
		return -2;
	}
	if (WIFEXITED(status)) {
		return WEXITSTATUS(status);
	}
	if (WIFSIGNALED(status)) {
		return 128 + WTERMSIG(status);
	}
	return -1;
}

/* First line of what a short command prints, for the context fields. */
static void first_line(char *const argv[], const char *scratch, char *line, size_t size)
{
	char err_text[512];
	int timed_out = 0;
	int status = run(argv, scratch, 10, line, err_text, size, &timed_out, NULL, 0);
	char *newline;

	if (status != 0 && line[0] == '\0') {
		snprintf(line, size, "(exit %d: %s)", status, err_text);
	}
	newline = strchr(line, '\n');
	if (newline != NULL) {
		*newline = '\0';
	}
}

/*
 * The same checks tzlinkd makes before it links (libutil tzlinkd.c, validate_source_path): a
 * regular file owned by root:wheel with mode 0644. Empty components and ones that start with a
 * dot are refused, as tzlinkd's build_source_path does.
 */
static int checked_target(const char *zone, char *path, size_t size, char *why, size_t why_size)
{
	struct stat info;
	const char *p = zone;

	if (*zone == '\0' || *zone == '/' || *zone == '.' || strstr(zone, "/.") != NULL || strstr(zone, "//") != NULL) {
		snprintf(why, why_size, "not a zone name");
		return -1;
	}
	for (; *p; p++) {
		if (*p == '\n' || *p == '\r') {
			snprintf(why, why_size, "not a zone name");
			return -1;
		}
	}
	if ((size_t)snprintf(path, size, "%s/%s", TZDIR, zone) >= size) {
		snprintf(why, why_size, "name too long");
		return -1;
	}
	if (lstat(path, &info) != 0) {
		snprintf(why, why_size, "lstat: %s", strerror(errno));
		return -1;
	}
	if (!S_ISREG(info.st_mode) || info.st_uid != 0 || info.st_gid != 0 || (info.st_mode & 0777) != 0644) {
		snprintf(why, why_size, "not a regular root:wheel 0644 file");
		return -1;
	}
	return 0;
}

/* Points the link at `target` in one step: a new link next to it, renamed over the old one. */
static int replace_link(const char *target, char *why, size_t why_size)
{
	char temp[PATH_MAX];
	int saved;

	snprintf(temp, sizeof(temp), "%s/.zcspike-localtime.%d", ETCDIR, (int)getpid());
	(void)unlink(temp);
	if (symlink(target, temp) != 0) {
		snprintf(why, why_size, "symlink: %s", strerror(errno));
		return -1;
	}
	if (rename(temp, LOCALTIME) != 0) {
		saved = errno;
		(void)unlink(temp);
		snprintf(why, why_size, "rename: %s", strerror(saved));
		return -1;
	}
	return 0;
}

static int change(int argc, char **argv)
{
	const char *method, *zone, *out_path;
	char scratch[PATH_MAX], before[PATH_MAX], after[PATH_MAX], target[PATH_MAX], temp_path[PATH_MAX];
	char manager[256] = "", user_manager[256] = "", why[256] = "", wait_error[256] = "";
	char out_text[OUTPUT_LIMIT] = "", err_text[OUTPUT_LIMIT] = "";
	char *posted_keys[16];
	unsigned int posted_status[16];
	int posted = 0, status = -1, timed_out = 0, i;
	double started, finished;
	FILE *out;

	if (argc < 5) {
		fprintf(stderr, "usage: zcspike change systemsetup|asuser:UID|link ZONE OUT [KEY...]\n");
		return 2;
	}
	method = argv[2];
	zone = argv[3];
	out_path = argv[4];
	snprintf(scratch, sizeof(scratch), "%s.run", out_path);
	started = now();
	link_text(before, sizeof(before));
	{
		char *const ask[] = { "/bin/launchctl", "managername", NULL };
		first_line(ask, scratch, manager, sizeof(manager));
	}

	if (strcmp(method, "systemsetup") == 0) {
		char *const tool[] = { "/usr/sbin/systemsetup", "-settimezone", (char *)zone, NULL };
		status = run(tool, scratch, 50, out_text, err_text, sizeof(out_text), &timed_out, wait_error, sizeof(wait_error));
	} else if (strncmp(method, "asuser:", 7) == 0) {
		char *uid = (char *)method + 7;
		char *const ask[] = { "/bin/launchctl", "asuser", uid, "/bin/launchctl", "managername", NULL };
		char *const tool[] = { "/bin/launchctl", "asuser", uid, "/usr/sbin/systemsetup", "-settimezone", (char *)zone, NULL };
		first_line(ask, scratch, user_manager, sizeof(user_manager));
		status = run(tool, scratch, 50, out_text, err_text, sizeof(out_text), &timed_out, wait_error, sizeof(wait_error));
	} else if (strcmp(method, "link") == 0) {
		if (checked_target(zone, target, sizeof(target), why, sizeof(why)) == 0 &&
		    replace_link(target, why, sizeof(why)) == 0) {
			status = 0;
			for (i = 5; i < argc && posted < 16; i++) {
				posted_keys[posted] = argv[i];
				posted_status[posted] = notify_post(argv[i]);
				posted++;
			}
		} else {
			status = 1;
		}
	} else {
		snprintf(why, sizeof(why), "unknown method");
	}
	finished = now();
	link_text(after, sizeof(after));

	if ((size_t)snprintf(temp_path, sizeof(temp_path), "%s.tmp", out_path) >= sizeof(temp_path)) {
		fprintf(stderr, "zcspike: output path too long\n");
		return 1;
	}
	out = fopen(temp_path, "w");
	if (out == NULL) {
		fprintf(stderr, "zcspike: cannot write %s: %s\n", temp_path, strerror(errno));
		return 1;
	}
	fputs("{\"method\": ", out); json_string(out, method);
	fputs(", \"zone\": ", out); json_string(out, zone);
	fprintf(out, ", \"pid\": %d, \"ppid\": %d, \"uid\": %d, \"euid\": %d",
		(int)getpid(), (int)getppid(), (int)getuid(), (int)geteuid());
	fputs(", \"managername\": ", out); json_string(out, manager);
	fputs(", \"asuserManagername\": ", out); json_string(out, user_manager);
	fprintf(out, ", \"started\": %.3f, \"finished\": %.3f, \"exit\": %d, \"timedOut\": %s",
		started, finished, status, timed_out ? "true" : "false");
	fputs(", \"stdout\": ", out); json_string(out, out_text);
	fputs(", \"stderr\": ", out); json_string(out, err_text);
	fputs(", \"error\": ", out); json_string(out, why);
	fputs(", \"waitError\": ", out); json_string(out, wait_error);
	fputs(", \"linkBefore\": ", out); json_string(out, before);
	fputs(", \"linkAfter\": ", out); json_string(out, after);
	fputs(", \"posted\": [", out);
	for (i = 0; i < posted; i++) {
		fputs(i ? ", {\"key\": " : "{\"key\": ", out);
		json_string(out, posted_keys[i]);
		fprintf(out, ", \"status\": %u}", posted_status[i]);
	}
	fputs("]}\n", out);
	if (fclose(out) != 0) {
		fprintf(stderr, "zcspike: cannot finish %s: %s\n", temp_path, strerror(errno));
		(void)unlink(temp_path);
		return 1;
	}
	chmod(temp_path, 0644);
	/* Complete or not there at all: the shell polls for OUT and reads it as soon as it exists. */
	if (rename(temp_path, out_path) != 0) {
		fprintf(stderr, "zcspike: cannot rename %s: %s\n", temp_path, strerror(errno));
		(void)unlink(temp_path);
		return 1;
	}
	return status == 0 ? 0 : 1;
}

static int loop(int argc, char **argv)
{
	double end;
	long interval;

	if (argc < 4) {
		fprintf(stderr, "usage: zcspike loop SECONDS MILLISECONDS\n");
		return 2;
	}
	end = now() + atof(argv[2]);
	interval = atol(argv[3]);
	if (interval < 10) {
		interval = 10;
	}
	while (now() < end) {
		time_t clock = time(NULL);
		struct tm parts;

		localtime_r(&clock, &parts);
		printf("%.3f %s %ld\n", now(), parts.tm_zone ? parts.tm_zone : "?", (long)parts.tm_gmtoff);
		fflush(stdout);
		pause_ms(interval);
	}
	return 0;
}

static int stay(int argc, char **argv)
{
	double end;

	if (argc < 3) {
		fprintf(stderr, "usage: zcspike sleep SECONDS\n");
		return 2;
	}
	end = now() + atof(argv[2]);
	while (now() < end) {
		pause_ms(500);
	}
	return 0;
}

int main(int argc, char **argv)
{
	if (argc >= 2 && strcmp(argv[1], "change") == 0) {
		return change(argc, argv);
	}
	if (argc >= 2 && strcmp(argv[1], "loop") == 0) {
		return loop(argc, argv);
	}
	if (argc >= 2 && strcmp(argv[1], "sleep") == 0) {
		return stay(argc, argv);
	}
	fprintf(stderr, "usage: zcspike change|loop|sleep ...\n");
	return 2;
}
