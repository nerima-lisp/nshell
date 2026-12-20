#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int login = argc > 0 && argv[0][0] == '-';
    char **args = calloc((size_t)argc + (size_t)login + 2, sizeof(*args));
    if (!args) {
        perror("nshell");
        return 1;
    }
    args[0] = NSHELL_WRAPPER;
    if (login)
        args[1] = "-l";
    for (int i = 1; i < argc; ++i)
        args[i + login] = argv[i];
    execv(NSHELL_WRAPPER, args);
    perror("nshell");
    free(args);
    return 127;
}
