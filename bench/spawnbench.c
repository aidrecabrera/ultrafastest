/*
 * spawnbench ROUNDS BLOCKS ARGFILE name=path [name=path ...]
 *
 * Runs each binary ROUNDS times, interleaved in random order, with the
 * arguments in ARGFILE (one per line) and stdout on /dev/null. A path ending
 * in ':' gets no arguments. Prints the median, the minimum, the mean and
 * spread of the BLOCKS block medians, and each binary's paired difference
 * from the first binary.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define WARMUP_ROUNDS 50

extern char **environ;

static int compare(const void *a, const void *b) {
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static double median(double *v, size_t n) {
    qsort(v, n, sizeof *v, compare);
    return n % 2 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2;
}

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
    if (argc < 5) {
        fprintf(stderr, "usage: %s ROUNDS BLOCKS ARGFILE name=path...\n", argv[0]);
        return 2;
    }
    size_t rounds = strtoul(argv[1], NULL, 10);
    size_t blocks = strtoul(argv[2], NULL, 10);
    size_t per_block = rounds / blocks;
    rounds = per_block * blocks;
    int count = argc - 4;

    static char *args[4096];
    size_t nargs = 1;
    FILE *file = fopen(argv[3], "r");
    char line[4096];
    while (file && fgets(line, sizeof line, file)) {
        line[strcspn(line, "\n")] = 0;
        args[nargs++] = strdup(line);
    }
    args[nargs] = NULL;

    char **names = calloc(count, sizeof *names);
    char **paths = calloc(count, sizeof *paths);
    int *noargs = calloc(count, sizeof *noargs);
    double **samples = calloc(count, sizeof *samples);
    for (int i = 0; i < count; i++) {
        char *spec = strdup(argv[4 + i]);
        char *eq = strchr(spec, '=');
        *eq = 0;
        names[i] = spec;
        paths[i] = eq + 1;
        size_t len = strlen(paths[i]);
        if (len && paths[i][len - 1] == ':') {
            paths[i][len - 1] = 0;
            noargs[i] = 1;
        }
        samples[i] = calloc(rounds, sizeof **samples);
    }

    int devnull = open("/dev/null", O_WRONLY);
    int *order = calloc(count, sizeof *order);
    srand(12345);
    for (size_t r = 0; r < rounds + WARMUP_ROUNDS; r++) {
        for (int i = 0; i < count; i++) order[i] = i;
        for (int i = count - 1; i > 0; i--) {
            int j = rand() % (i + 1), t = order[i];
            order[i] = order[j];
            order[j] = t;
        }
        for (int k = 0; k < count; k++) {
            int i = order[k];
            char *empty[] = {paths[i], NULL};
            args[0] = paths[i];
            char **child_argv = noargs[i] ? empty : args;
            double start = now();
            pid_t pid = vfork();
            if (pid == 0) {
                dup2(devnull, 1);
                execve(paths[i], child_argv, environ);
                _exit(127);
            }
            int status;
            waitpid(pid, &status, 0);
            double elapsed = now() - start;
            if (WIFSIGNALED(status) || WEXITSTATUS(status) == 127) {
                fprintf(stderr, "%s did not run to completion\n", paths[i]);
                return 1;
            }
            if (r >= WARMUP_ROUNDS) samples[i][r - WARMUP_ROUNDS] = elapsed;
        }
    }

    printf("%-24s %9s %9s %11s %9s %11s %9s   (ms; %zu runs each, %zu blocks)\n", "",
           "median", "min", "block-mean", "block-sd", "diff-vs-1st", "diff-sd", rounds, blocks);
    double *first = calloc(blocks, sizeof *first);
    double *tmp = calloc(rounds, sizeof *tmp);
    double *block_medians = calloc(blocks, sizeof *block_medians);
    for (int i = 0; i < count; i++) {
        double sum = 0, sum2 = 0;
        for (size_t b = 0; b < blocks; b++) {
            memcpy(tmp, samples[i] + b * per_block, per_block * sizeof *tmp);
            block_medians[b] = median(tmp, per_block);
            sum += block_medians[b];
            sum2 += block_medians[b] * block_medians[b];
        }
        double mean = sum / blocks;
        double sd = sqrt(fmax(0, sum2 / blocks - mean * mean));
        double dsum = 0, dsum2 = 0;
        for (size_t b = 0; b < blocks; b++) {
            if (i == 0) first[b] = block_medians[b];
            double d = block_medians[b] - first[b];
            dsum += d;
            dsum2 += d * d;
        }
        double dmean = dsum / blocks;
        double dsd = sqrt(fmax(0, dsum2 / blocks - dmean * dmean));
        memcpy(tmp, samples[i], rounds * sizeof *tmp);
        double med = median(tmp, rounds);
        printf("%-24s %9.4f %9.4f %11.4f %9.4f %+11.4f %9.4f\n", names[i], med, tmp[0],
               mean, sd, dmean, dsd);
    }
    return 0;
}
