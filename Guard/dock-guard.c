// Watches the tray process. If it dies without putting the system Dock back (crash, Force Quit),
// starts the tray again, or restores the Dock when the tray keeps dying. About 1 MB of memory.
// usage: dock-guard <pid> <path to .app>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define PREFS "ua.slava.trey"

static int run(const char *cmd) { int r = system(cmd); return WIFEXITED(r) ? WEXITSTATUS(r) : -1; }

static int flag(const char *key) {
    char cmd[256], out[16] = "";
    snprintf(cmd, sizeof cmd, "/usr/bin/defaults read " PREFS " %s 2>/dev/null", key);
    FILE *f = popen(cmd, "r");
    if (!f) return 0;
    if (!fgets(out, sizeof out, f)) out[0] = 0;
    pclose(f);
    return out[0] == '1';
}

static void restore(void) {
    char cmd[512];
    snprintf(cmd, sizeof cmd, "/usr/bin/defaults write com.apple.dock autohide -bool %s", flag("trey.savedAutohide") ? "true" : "false");
    run(cmd);
    if (flag("trey.delayAbsent")) run("/usr/bin/defaults delete com.apple.dock autohide-delay 2>/dev/null");
    else run("/usr/bin/defaults write com.apple.dock autohide-delay -float \"$(/usr/bin/defaults read " PREFS " trey.savedDelay 2>/dev/null || echo 0)\"");
    run("/usr/bin/killall Dock 2>/dev/null");
    run("/usr/bin/defaults write " PREFS " trey.holdingDock -bool false");
}

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    pid_t pid = atoi(argv[1]);
    time_t born = time(NULL);
    setsid();
    int kq = kqueue();
    struct kevent ev;
    EV_SET(&ev, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    // Registration fails when the process is already gone: fall through and check at once.
    if (kevent(kq, &ev, 1, NULL, 0, NULL) == 0) kevent(kq, NULL, 0, &ev, 1, NULL);
    sleep(1);
    if (!flag("trey.holdingDock")) return 0;                       // a clean exit restored everything
    if (run("/usr/bin/pgrep -x Trey >/dev/null") == 0) return 0;   // already back, it has its own guard
    if (time(NULL) - born > 20) {
        pid_t child = fork();
        if (child == 0) { execl("/usr/bin/open", "open", "-g", argv[2], (char *)NULL); _exit(1); }
        int st = 0;
        waitpid(child, &st, 0);
        sleep(6);
        if (run("/usr/bin/pgrep -x Trey >/dev/null") == 0) return 0;
    }
    restore();
    return 0;
}
