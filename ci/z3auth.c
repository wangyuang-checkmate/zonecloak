/*
 * z3auth: the administrator's approval of the 0.3 helper, measured on the runner (H1-auth in the
 * review of the 0.3 design). Compiled by ci/z3.sh with `xcrun clang`, never shipped.
 *
 *   z3auth make OUT [RIGHT]
 *       As the job's user, like the agent: an empty AuthorizationRef (no rights asked for, so no
 *       dialog), its 32-byte external form written to OUT (a new file, 0600). With RIGHT, the
 *       reference is first "pre-authorized" for it (what a timeout-0 right cannot be: authd says
 *       yes without asking anybody). The reference lives until standard input is closed, as the
 *       agent keeps its own until the helper has answered.
 *   z3auth check IN RIGHT FLAGS [AUTH_FILE]
 *       As root, like the helper: AuthorizationCreateFromExternalForm from IN, then
 *       AuthorizationCopyRights for RIGHT with FLAGS ("none", or a comma list of extend, interact,
 *       destroy, preauthorize) and, with AUTH_FILE (a user name on the first line and a password
 *       on the second, as the helper's ci-auth), those two in the authorization environment.
 *       Freed with kAuthorizationFlagDestroyRights when FLAGS has destroy.
 *
 * Each prints one JSON object with the OSStatus of every call. A check gives up after 30 s: a
 * dialog that nobody on a runner can answer must not hold the job.
 */

#include <Security/Authorization.h>
#include <Security/AuthorizationTags.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int usage(void) {
    fprintf(stderr, "usage: z3auth make OUT [RIGHT] | z3auth check IN RIGHT FLAGS [AUTH_FILE]\n");
    return 2;
}

static int make(const char *out, const char *right) {
    AuthorizationRef ref = NULL;
    OSStatus created = AuthorizationCreate(NULL, NULL, kAuthorizationFlagDefaults, &ref);
    if (created != errAuthorizationSuccess) {
        printf("{\"create\": %d}\n", (int)created);
        return 1;
    }
    OSStatus preauthorized = 0;
    if (right != NULL) {
        AuthorizationItem item = {right, 0, NULL, 0};
        AuthorizationRights rights = {1, &item};
        preauthorized = AuthorizationCopyRights(ref, &rights, NULL, kAuthorizationFlagPreAuthorize | kAuthorizationFlagExtendRights, NULL);
    }
    AuthorizationExternalForm form;
    OSStatus made = AuthorizationMakeExternalForm(ref, &form);
    if (made != errAuthorizationSuccess) {
        printf("{\"create\": 0, \"externalForm\": %d}\n", (int)made);
        return 1;
    }
    int fd = open(out, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0 || write(fd, form.bytes, sizeof(form.bytes)) != (ssize_t)sizeof(form.bytes) || close(fd) != 0) {
        printf("{\"create\": 0, \"externalForm\": 0, \"written\": false, \"errno\": %d}\n", errno);
        return 1;
    }
    if (right != NULL) {
        printf("{\"create\": 0, \"externalForm\": 0, \"written\": true, \"preauthorize\": %d}\n", (int)preauthorized);
    } else {
        printf("{\"create\": 0, \"externalForm\": 0, \"written\": true}\n");
    }
    fflush(stdout);
    char byte;
    while (read(STDIN_FILENO, &byte, 1) > 0) {
    }
    AuthorizationFree(ref, kAuthorizationFlagDestroyRights);
    return 0;
}

static int read_line(FILE *file, char *buffer, size_t size) {
    if (fgets(buffer, (int)size, file) == NULL) return 0;
    buffer[strcspn(buffer, "\r\n")] = '\0';
    return buffer[0] != '\0';
}

static int check(const char *in, const char *right, const char *flags_text, const char *auth_file) {
    alarm(30);
    AuthorizationExternalForm form;
    int fd = open(in, O_RDONLY);
    if (fd < 0 || read(fd, form.bytes, sizeof(form.bytes)) != (ssize_t)sizeof(form.bytes)) {
        printf("{\"read\": false}\n");
        return 1;
    }
    close(fd);

    AuthorizationFlags flags = kAuthorizationFlagDefaults;
    int destroy = 0;
    if (strcmp(flags_text, "none") != 0) {
        char copy[128];
        strlcpy(copy, flags_text, sizeof(copy));
        for (char *word = strtok(copy, ","); word != NULL; word = strtok(NULL, ",")) {
            if (strcmp(word, "extend") == 0) flags |= kAuthorizationFlagExtendRights;
            else if (strcmp(word, "interact") == 0) flags |= kAuthorizationFlagInteractionAllowed;
            else if (strcmp(word, "destroy") == 0) { flags |= kAuthorizationFlagDestroyRights; destroy = 1; }
            else if (strcmp(word, "preauthorize") == 0) flags |= kAuthorizationFlagPreAuthorize;
            else return usage();
        }
    }

    char user[256] = "", password[256] = "";
    AuthorizationItem environment_items[2];
    AuthorizationEnvironment environment = {0, environment_items};
    if (auth_file != NULL) {
        FILE *file = fopen(auth_file, "r");
        if (file == NULL || !read_line(file, user, sizeof(user)) || !read_line(file, password, sizeof(password))) {
            printf("{\"authFile\": false}\n");
            return 1;
        }
        fclose(file);
        environment_items[0] = (AuthorizationItem){kAuthorizationEnvironmentUsername, strlen(user), user, 0};
        environment_items[1] = (AuthorizationItem){kAuthorizationEnvironmentPassword, strlen(password), password, 0};
        environment.count = 2;
    }

    AuthorizationRef ref = NULL;
    OSStatus internalized = AuthorizationCreateFromExternalForm(&form, &ref);
    if (internalized != errAuthorizationSuccess) {
        printf("{\"internalize\": %d}\n", (int)internalized);
        return 1;
    }
    AuthorizationItem item = {right, 0, NULL, 0};
    AuthorizationRights rights = {1, &item};
    OSStatus copied = AuthorizationCopyRights(ref, &rights, environment.count ? &environment : NULL, flags, NULL);
    memset(password, 0, sizeof(password));
    printf("{\"internalize\": 0, \"copyRights\": %d}\n", (int)copied);
    AuthorizationFree(ref, destroy ? kAuthorizationFlagDestroyRights : kAuthorizationFlagDefaults);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 3 && argc <= 4 && strcmp(argv[1], "make") == 0) return make(argv[2], argc == 4 ? argv[3] : NULL);
    if (argc >= 5 && argc <= 6 && strcmp(argv[1], "check") == 0) return check(argv[2], argv[3], argv[4], argc == 6 ? argv[5] : NULL);
    return usage();
}
