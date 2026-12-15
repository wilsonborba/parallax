/* Finder entry point. Keep runtime selection in the installed shell launcher. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *home = getenv("HOME");
    const char suffix[] = "/.local/bin/parallax";
    if (home == NULL || *home == '\0') {
        fputs("Parallax Host cannot determine the home directory.\n", stderr);
        return 1;
    }
    size_t length = strlen(home) + sizeof suffix;
    char *launcher = malloc(length);
    char **args = calloc((size_t)argc + 2, sizeof *args);
    if (launcher == NULL || args == NULL) {
        fputs("Parallax Host could not allocate launcher arguments.\n", stderr);
        free(launcher);
        free(args);
        return 1;
    }
    snprintf(launcher, length, "%s%s", home, suffix);
    args[0] = launcher;
    args[1] = "ui";
    for (int i = 1; i < argc; i++) args[i + 1] = argv[i];
    execv(launcher, args);
    perror("Parallax Host launcher");
    free(launcher);
    free(args);
    return 1;
}
