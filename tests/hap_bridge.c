// Call the same two Rust exports as the ArkTS N-API wrapper. Each line is
// one JSON request. The core and its Tokio runtime live across requests.
#include <stdio.h>
#include <stdlib.h>

extern char *cliport_invoke(const char *);
extern void cliport_free(char *);

int main(void) {
    size_t capacity = 0;
    char *line = NULL;
    if (cliport_invoke(NULL)) return 1;
    cliport_free(NULL);
    while (getline(&line, &capacity, stdin) != -1) {
        char *reply = cliport_invoke(line);
        if (!reply) return 1;
        puts(reply);
        fflush(stdout);
        cliport_free(reply);
    }
    free(line);
    return ferror(stdin) ? 1 : 0;
}
