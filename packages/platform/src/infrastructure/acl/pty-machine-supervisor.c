#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE 1
#endif

#include <errno.h>
#include <fcntl.h>
#ifdef __APPLE__
#include <libproc.h>
#endif
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#ifdef __APPLE__
#include <sys/proc.h>
#endif
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t child_group;
static volatile sig_atomic_t terminating;
static volatile sig_atomic_t killed;

static void stop_child(int signal_number)
{
    if (signal_number == SIGTERM) {
        terminating = 1;
        if (child_group > 0)
            kill(-child_group, SIGTERM);
        alarm(2);
    } else {
        if (child_group > 0)
            kill(-child_group, SIGKILL);
        killed = 1;
    }
}

static void wait_for_group(void)
{
    const struct timespec interval = {0, 20000000};
    while (terminating && !killed && child_group > 0 &&
           kill(-child_group, 0) == 0)
        nanosleep(&interval, NULL);
    alarm(0);
}

#ifdef __APPLE__
/* True while XNU reports the process as stopped but has not suspended its
   threads yet. A thread without user time belongs to a process created
   suspended, which has no such interval. */
static int stop_in_progress(pid_t pid)
{
    struct proc_bsdshortinfo process;
    struct proc_threadinfo thread;
    uint64_t threads[512];
    int index, count;

    if (proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &process,
                     sizeof process) != (int)sizeof process ||
        process.pbsi_status != SSTOP)
        return 0;
    count = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, threads, sizeof threads) /
            (int)sizeof threads[0];
    for (index = 0; index < count; index++)
        if (proc_pidinfo(pid, PROC_PIDTHREADINFO, threads[index], &thread,
                         sizeof thread) == (int)sizeof thread &&
            thread.pth_user_time > 0 &&
            thread.pth_run_state != TH_STATE_STOPPED &&
            thread.pth_run_state != TH_STATE_WAITING)
            return 1;
    return 0;
}

/* XNU reports a stop before it suspends the task, and a SIGCONT sent in between
   leaves the task suspended for good. Wait up to one second for the group. */
static void await_stop_completion(pid_t group)
{
    const struct timespec interval = {0, 500000};
    struct timespec start, now;
    pid_t pids[1024];
    int index, count;

    clock_gettime(CLOCK_MONOTONIC, &start);
    do {
        count = proc_listpids(PROC_PGRP_ONLY, (uint32_t)group, pids,
                              sizeof pids) / (int)sizeof pids[0];
        for (index = 0; index < count && !stop_in_progress(pids[index]); index++) {}
        if (index >= count)
            return;
        nanosleep(&interval, NULL);
        clock_gettime(CLOCK_MONOTONIC, &now);
    } while ((now.tv_sec - start.tv_sec) * 1000000000LL +
                 (now.tv_nsec - start.tv_nsec) < 1000000000LL);
}
#endif

int main(int argc, char **argv)
{
    int tty_fd, status, control_fd, group_ready[2];
    pid_t child;
    char *end;
    long parsed;
    struct sigaction action = {0};
    sigset_t blocked, previous;

    if (argc < 4)
        return 127;
    errno = 0;
    parsed = strtol(argv[2], &end, 10);
    if (errno || *end || end == argv[2] || parsed < 3 || parsed > INT_MAX)
        return 127;
    control_fd = (int)parsed;
    if (setsid() < 0)
        return 127;
    tty_fd = open(argv[1], O_RDWR | O_NOCTTY);
    if (tty_fd < 0 || ioctl(tty_fd, TIOCSCTTY, 0) < 0)
        return 127;
    action.sa_handler = stop_child;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGTERM, &action, NULL) < 0 ||
        sigaction(SIGALRM, &action, NULL) < 0)
        return 127;
    action.sa_handler = SIG_IGN;
    if (sigaction(SIGPIPE, &action, NULL) < 0)
        return 127;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGTERM);
    if (sigprocmask(SIG_BLOCK, &blocked, &previous) < 0)
        return 127;
    {
        const char marker = 'S';
        ssize_t written;
        do {
            written = write(control_fd, &marker, 1);
        } while (written < 0 && errno == EINTR);
        if (written != 1)
            return 127;
    }
    if (pipe(group_ready) < 0)
        return 127;
    child = fork();
    if (child < 0)
        return 127;
    if (child == 0) {
        char ready;
        ssize_t count;
        close(group_ready[1]);
        do {
            count = read(group_ready[0], &ready, 1);
        } while (count < 0 && errno == EINTR);
        if (count != 1)
            _exit(127);
        close(group_ready[0]);
        action.sa_handler = SIG_DFL;
        sigaction(SIGTERM, &action, NULL);
        sigaction(SIGPIPE, &action, NULL);
        sigprocmask(SIG_SETMASK, &previous, NULL);
        close(control_fd);
        close(tty_fd);
        execvp(argv[3], &argv[3]);
        _exit(errno == ENOENT ? 127 : 126);
    }
    child_group = child;
    close(group_ready[0]);
    if (setpgid(child, child) < 0 && errno != ESRCH) {
        kill(child, SIGKILL);
        waitpid(child, NULL, 0);
        return 127;
    }
    {
        const char ready = 'R';
        while (write(group_ready[1], &ready, 1) < 0 && errno == EINTR) {}
        close(group_ready[1]);
    }
    {
        char marker[32];
        int length = snprintf(marker, sizeof marker, "G%ld\nR", (long)child);
        ssize_t written;
        do {
            written = write(control_fd, marker, (size_t)length);
        } while (written < 0 && errno == EINTR);
        if (written != length) {
            kill(-child, SIGKILL);
            waitpid(child, NULL, 0);
            return 127;
        }
    }
    if (sigprocmask(SIG_SETMASK, &previous, NULL) < 0) {
        kill(-child, SIGKILL);
        waitpid(child, NULL, 0);
        return 127;
    }
    for (;;) {
        pid_t result = waitpid(child, &status, WUNTRACED);
        if (result < 0) {
            if (errno == EINTR)
                continue;
            return 127;
        }
        if (WIFSTOPPED(status)) {
            if (WSTOPSIG(status) == SIGTTIN) {
                const char marker = 'I';
                while (write(control_fd, &marker, 1) < 0 && errno == EINTR) {}
                kill(-child, SIGKILL);
                while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
                return 5;
            }
#ifdef __APPLE__
            await_stop_completion(child);
#endif
            kill(-child, SIGCONT);
        } else if (WIFEXITED(status)) {
            wait_for_group();
            return WEXITSTATUS(status);
        } else if (WIFSIGNALED(status)) {
            wait_for_group();
            return 128 + WTERMSIG(status);
        }
    }
}
