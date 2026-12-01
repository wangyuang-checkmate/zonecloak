/* H1 case 3 (experiment only, never shipped): the library a same-user attacker would insert into the
 * genuine client with DYLD_INSERT_LIBRARIES. If dyld loads it, its constructor runs inside the client:
 * it sets ZC_INJECTED (the client reports it) and writes the pid to the file named by ZC_INJECT_MARK,
 * which survives even a client that is killed right after. */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

__attribute__((constructor)) static void zc_injected(void) {
    setenv("ZC_INJECTED", "1", 1);
    const char *mark = getenv("ZC_INJECT_MARK");
    if (mark == NULL || mark[0] == '\0') {
        return;
    }
    int descriptor = open(mark, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (descriptor < 0) {
        return;
    }
    char line[32];
    int length = snprintf(line, sizeof line, "%d\n", (int)getpid());
    if (length > 0) {
        (void)write(descriptor, line, (size_t)length);
    }
    close(descriptor);
}
