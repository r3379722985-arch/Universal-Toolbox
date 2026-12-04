#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <linux/netlink.h>
#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <strings.h>
#include <sys/epoll.h>
#include <sys/inotify.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/timerfd.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define UTB_VERSION "2.0.0"
#define PATH_MAX_LEN 512

/* ======================== Global Runtime Paths ======================== */
static char g_conf_dir[256]  = "/data/adb/universal_toolbox";
static char g_toolbox[256]   = "/data/adb/modules/universal_toolbox/scripts/toolbox.sh";
static char g_sysfs[128]     = "/sys";
static char g_procfs[128]    = "/proc";
static char g_cpuset[128]    = "";
static int  g_lock_fd        = -1;
static int  g_uds_active     = 0;
static int  g_active_slow_ma = 0;
static int  g_disk_slow_ma   = -1;
static char g_disk_pi_st[24] = "";
static int  g_disk_pi_ma     = -1;
static int  g_disk_ov_warn   = -1;
static int  g_disk_coul_add  = -1;
static int  g_disk_coul_est  = -1;

/* ======================== Configuration Struct ======================== */
typedef struct {
    int  charge_limit;
    int  charge_resume_delta;
    int  charge_volt_mv;
    char charge_backend[32];
    int  thermal_guard;
    int  thermal_bypass_temp;
    int  game_bypass;
    int  bypass_force;
    int  bypass_notify;
    int  slow_charge_ma;
    int  override_full;
    int  low_bat_guard;
    char refresh_mode[16];
    int  step_thermal_limit;
    int  thermal_target_temp;
    char sleep_charge_win[24];
} utb_conf_t;

typedef struct {
    char pause_node[PATH_MAX_LEN];
    char pause_val[32];
    char resume_val[32];
    int  pause_is_bypass;
    char slow_node[PATH_MAX_LEN];
    char volt_node[PATH_MAX_LEN];
} custom_nodes_t;

static utb_conf_t     g_cfg;
static custom_nodes_t g_cn;

/* ======================== Daemon State ======================== */
static int  g_paused           = 0;
static char g_pause_cause[16]  = "";
static int  g_unplug_streak    = 0;
static int  g_low_bat_active   = 0;
static char g_saved_refresh[16]= "keep";
static int  g_override_cnt     = 0;
static int  g_override_warn    = 0;
static int  g_last_cable       = -1;
static int  g_cold_start       = 1;

/* Integer PI Thermal Controller State */
static int64_t g_pi_int_x100   = 0;     /* integral accumulator (mA * 100) */
static int     g_pi_last_temp  = 0;     /* decidegrees C */
static int64_t g_pi_last_ms    = 0;     /* CLOCK_MONOTONIC ms */
static int     g_pi_slope_ema  = 0;     /* decidegrees C per minute (smoothed) */
static int     g_pi_active     = 0;
static int     g_pi_ma         = 0;
static char    g_pi_state[16]  = "idle";

/* Coulomb Integration Session State */
static int     g_curr_is_ua    = -1;    /* -1 = unknown, 1 = confirmed uA */
static int     g_ua_hits       = 0;     /* consecutive >25000 uA confirmations */
static int     g_coul_active   = 0;
static int     g_coul_start_soc= 0;
static int64_t g_coul_last_ms  = 0;
static int64_t g_coul_uah      = 0;
static int     g_coul_added_mah= 0;
static int     g_coul_est_mah  = 0;

/* ======================== Utility Helpers ======================== */
static int64_t mono_ms(void) {
    struct timespec ts;
#ifdef CLOCK_BOOTTIME
    if (clock_gettime(CLOCK_BOOTTIME, &ts) == 0) {
        return (int64_t)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
    }
#endif
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
}

static void join_path(char *dst, size_t sz, const char *base, const char *rel) {
    size_t blen = strlen(base);
    if (blen > 0 && base[blen - 1] == '/') {
        while (*rel == '/') rel++;
        snprintf(dst, sz, "%s%s", base, rel);
    } else if (rel[0] == '/') {
        snprintf(dst, sz, "%s%s", base, rel);
    } else {
        snprintf(dst, sz, "%s/%s", base, rel);
    }
}

static void sys_path(char *dst, size_t sz, const char *rel) {
    join_path(dst, sz, g_sysfs, rel);
}

static void proc_path(char *dst, size_t sz, const char *rel) {
    join_path(dst, sz, g_procfs, rel);
}

static void conf_path(char *dst, size_t sz, const char *rel) {
    join_path(dst, sz, g_conf_dir, rel);
}

static bool file_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

/* Check owner or group write bit without chmod (matches v1.0.12 P0 invariant) */
static bool is_node_writable(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) return false;
    return (st.st_mode & (S_IWUSR | S_IWGRP)) != 0;
}

static int read_str(const char *path, char *buf, size_t sz) {
    if (!path || !buf || sz == 0) return -1;
    buf[0] = '\0';
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sz - 1);
    close(fd);
    if (n < 0) {
        buf[0] = '\0';
        return -1;
    }
    buf[n] = '\0';
    /* Strip trailing newline/CR and stop at first newline */
    char *nl = strchr(buf, '\n');
    if (nl) *nl = '\0';
    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\r' || buf[len - 1] == '\n')) {
        buf[--len] = '\0';
    }
    return 0;
}

static int64_t read_num(const char *path) {
    char buf[64];
    if (read_str(path, buf, sizeof(buf)) != 0) return 0;
    char *p = buf;
    while (*p == ' ' || *p == '\t') p++;
    if (*p == '\0') return 0;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(p, &end, 10);
    if (errno != 0 || end == p) return 0;
    return (int64_t)v;
}

static int write_str_raw(const char *path, const char *val) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    size_t len = strlen(val);
    ssize_t w = write(fd, val, len);
    close(fd);
    return (w == (ssize_t)len) ? 0 : -1;
}

static int write_node_idempotent(const char *path, const char *val) {
    if (!file_exists(path)) return -1;
    char cur[128];
    if (read_str(path, cur, sizeof(cur)) == 0 && strcmp(cur, val) == 0) {
        return 0;
    }
    if (!is_node_writable(path)) return -1;
    if (write_str_raw(path, val) != 0) {
        /* Fallback with trailing newline */
        char tmp[144];
        snprintf(tmp, sizeof(tmp), "%s\n", val);
        if (write_str_raw(path, tmp) != 0) return -1;
    }
    if (read_str(path, cur, sizeof(cur)) == 0 && strcmp(cur, val) == 0) {
        return 0;
    }
    return -1;
}


static void buf_appendf(char *buf, size_t cap, size_t *pos, const char *fmt, ...) {
    if (!buf || !pos || *pos + 1 >= cap) return;
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf + *pos, cap - *pos, fmt, ap);
    va_end(ap);
    if (n > 0) {
        if ((size_t)n >= cap - *pos) *pos = cap - 1;
        else *pos += (size_t)n;
    }
}

static int write_file_trunc(const char *path, const char *val) {
    int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return -1;
    size_t len = strlen(val);
    ssize_t w = write(fd, val, len);
    close(fd);
    return (w == (ssize_t)len) ? 0 : -1;
}


static void reset_child_signals(void) {
    sigset_t empty;
    sigemptyset(&empty);
    sigprocmask(SIG_SETMASK, &empty, NULL);
    signal(SIGPIPE, SIG_DFL);
}

/* Android-musl-safe stdout capture using pipe+fork+/system/bin/sh (zero popen /bin/sh dependency) */
static int run_shell_capture(const char *cmd, char *out, size_t outsz) {
    if (!cmd || !out || outsz == 0) return -1;
    out[0] = '\0';
    int pfd[2];
    if (pipe(pfd) != 0) return -1;
    fcntl(pfd[0], F_SETFD, FD_CLOEXEC);
    fcntl(pfd[1], F_SETFD, FD_CLOEXEC);

    pid_t pid = fork();
    if (pid < 0) {
        close(pfd[0]);
        close(pfd[1]);
        return -1;
    }
    if (pid == 0) {
        reset_child_signals();
        close(pfd[0]);
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, 0);
            dup2(dn, 2);
            if (dn > 2) close(dn);
        }
        dup2(pfd[1], 1);
        close(pfd[1]);
        execl("/system/bin/sh", "sh", "-c", cmd, (char *)NULL);
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }

    close(pfd[1]);
    size_t pos = 0;
    while (pos + 1 < outsz) {
        ssize_t r = read(pfd[0], out + pos, outsz - 1 - pos);
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (r == 0) break;
        pos += (size_t)r;
    }
    out[pos] = '\0';
    close(pfd[0]);

    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static void buf_append_json_escaped(char *buf, size_t cap, size_t *pos, const char *s) {
    buf_appendf(buf, cap, pos, "\"");
    for (; s && *s; s++) {
        unsigned char ch = (unsigned char)*s;
        if (ch == '"' || ch == '\\') {
            buf_appendf(buf, cap, pos, "\\%c", (char)ch);
        } else if (ch >= 0x20 && ch != 0x7f) {
            buf_appendf(buf, cap, pos, "%c", (char)ch);
        } else {
            buf_appendf(buf, cap, pos, " ");
        }
    }
    buf_appendf(buf, cap, pos, "\"");
}

static int atomic_write_file(const char *path, const char *content) {
    char tmp[PATH_MAX_LEN + 32];
    snprintf(tmp, sizeof(tmp), "%s.tmp.%d", path, (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) return -1;
    size_t len = strlen(content);
    ssize_t w = write(fd, content, len);
    close(fd);
    if (w != (ssize_t)len) {
        unlink(tmp);
        return -1;
    }
    if (rename(tmp, path) != 0) {
        unlink(tmp);
        return -1;
    }
    return 0;
}


/* Bounded ring event log (max 100 lines, written ONLY on state transitions) */
static void log_charge_event(const char *tag, const char *detail) {
    char lp[PATH_MAX_LEN];
    conf_path(lp, sizeof(lp), "charge_events.log");
    time_t now = time(NULL);
    struct tm lt;
    char ts[32] = "0000-00-00 00:00:00";
    if (localtime_r(&now, &lt)) {
        strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &lt);
    }

    static char lines[100][192];
    static char out[100 * 192 + 64];
    int n = 0;
    FILE *rfp = fopen(lp, "r");
    if (rfp) {
        char buf[192];
        while (fgets(buf, sizeof(buf), rfp)) {
            if (n < 100) {
                snprintf(lines[n++], sizeof(lines[0]), "%s", buf);
            } else {
                memmove(lines[0], lines[1], sizeof(lines[0]) * 99);
                snprintf(lines[99], sizeof(lines[0]), "%s", buf);
            }
        }
        fclose(rfp);
    }

    char entry[192];
    snprintf(entry, sizeof(entry), "[%s] %-12s %s\n", ts, tag, detail ? detail : "");
    if (n < 100) {
        snprintf(lines[n++], sizeof(lines[0]), "%s", entry);
    } else {
        memmove(lines[0], lines[1], sizeof(lines[0]) * 99);
        snprintf(lines[99], sizeof(lines[0]), "%s", entry);
    }

    size_t pos = 0;
    out[0] = '\0';
    for (int i = 0; i < n; i++) {
        buf_appendf(out, sizeof(out), &pos, "%s", lines[i]);
    }
    atomic_write_file(lp, out);
}



/* ======================== Config & Custom Nodes ======================== */
static void load_custom_nodes(void) {
    memset(&g_cn, 0, sizeof(g_cn));
    strcpy(g_cn.pause_val, "1");
    strcpy(g_cn.resume_val, "0");

    char p[PATH_MAX_LEN];
    conf_path(p, sizeof(p), "custom_nodes.conf");
    FILE *fp = fopen(p, "r");
    if (!fp) return;
    char line[512];
    while (fgets(line, sizeof(line), fp)) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
        if (line[0] == '\0' || line[0] == '#') continue;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        const char *k = line;
        const char *v = eq + 1;
        if (strcmp(k, "PAUSE_NODE") == 0) {
            if ((strncmp(v, "/sys/", 5) == 0 || strncmp(v, "/proc/", 6) == 0) && strstr(v, "..") == NULL)
                snprintf(g_cn.pause_node, sizeof(g_cn.pause_node), "%s", v);
        } else if (strcmp(k, "PAUSE_VAL") == 0 && v[0]) {
            snprintf(g_cn.pause_val, sizeof(g_cn.pause_val), "%s", v);
        } else if (strcmp(k, "RESUME_VAL") == 0 && v[0]) {
            snprintf(g_cn.resume_val, sizeof(g_cn.resume_val), "%s", v);
        } else if (strcmp(k, "PAUSE_IS_BYPASS") == 0) {
            g_cn.pause_is_bypass = (strcmp(v, "1") == 0) ? 1 : 0;
        } else if (strcmp(k, "SLOW_NODE") == 0) {
            if ((strncmp(v, "/sys/", 5) == 0 || strncmp(v, "/proc/", 6) == 0) && strstr(v, "..") == NULL)
                snprintf(g_cn.slow_node, sizeof(g_cn.slow_node), "%s", v);
        } else if (strcmp(k, "VOLT_NODE") == 0) {
            if ((strncmp(v, "/sys/", 5) == 0 || strncmp(v, "/proc/", 6) == 0) && strstr(v, "..") == NULL)
                snprintf(g_cn.volt_node, sizeof(g_cn.volt_node), "%s", v);
        }
    }
    fclose(fp);
}

static void load_config(void) {
    memset(&g_cfg, 0, sizeof(g_cfg));
    g_cfg.charge_resume_delta = 3;
    strcpy(g_cfg.charge_backend, "auto");
    strcpy(g_cfg.refresh_mode, "keep");
    strcpy(g_cfg.sleep_charge_win, "off");

    char p[PATH_MAX_LEN];
    conf_path(p, sizeof(p), "config.conf");
    FILE *fp = fopen(p, "r");
    if (!fp) return;
    int has_tt = 0;
    char line[256];
    while (fgets(line, sizeof(line), fp)) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
        if (line[0] == '\0' || line[0] == '#') continue;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        const char *k = line;
        const char *v = eq + 1;
        if (strcmp(k, "CHARGE_LIMIT") == 0) g_cfg.charge_limit = atoi(v);
        else if (strcmp(k, "CHARGE_RESUME_DELTA") == 0) {
            int d = atoi(v);
            if (d >= 1 && d <= 20) g_cfg.charge_resume_delta = d;
        }
        else if (strcmp(k, "CHARGE_VOLT_MV") == 0) g_cfg.charge_volt_mv = atoi(v);
        else if (strcmp(k, "CHARGE_BACKEND") == 0) snprintf(g_cfg.charge_backend, sizeof(g_cfg.charge_backend), "%s", v);
        else if (strcmp(k, "THERMAL_GUARD") == 0) g_cfg.thermal_guard = atoi(v);
        else if (strcmp(k, "THERMAL_BYPASS_TEMP") == 0) g_cfg.thermal_bypass_temp = atoi(v);
        else if (strcmp(k, "GAME_BYPASS") == 0) g_cfg.game_bypass = atoi(v);
        else if (strcmp(k, "BYPASS_FORCE") == 0) g_cfg.bypass_force = atoi(v);
        else if (strcmp(k, "BYPASS_NOTIFY") == 0) g_cfg.bypass_notify = atoi(v);
        else if (strcmp(k, "SLOW_CHARGE_MA") == 0) g_cfg.slow_charge_ma = atoi(v);
        else if (strcmp(k, "OVERRIDE_FULL") == 0) g_cfg.override_full = atoi(v);
        else if (strcmp(k, "LOW_BAT_GUARD") == 0) g_cfg.low_bat_guard = atoi(v);
        else if (strcmp(k, "REFRESH_MODE") == 0) snprintf(g_cfg.refresh_mode, sizeof(g_cfg.refresh_mode), "%s", v);
        else if (strcmp(k, "STEP_THERMAL_LIMIT") == 0) g_cfg.step_thermal_limit = atoi(v);
        else if (strcmp(k, "THERMAL_TARGET_TEMP") == 0) { g_cfg.thermal_target_temp = atoi(v); has_tt = 1; }
        else if (strcmp(k, "SLEEP_CHARGE_WIN") == 0) snprintf(g_cfg.sleep_charge_win, sizeof(g_cfg.sleep_charge_win), "%s", v);
    }
    fclose(fp);
    if (!has_tt && g_cfg.step_thermal_limit == 1) {
        g_cfg.thermal_target_temp = 38;
    }
}

static int atomic_set_conf_key(const char *key, const char *val) {
    char p[PATH_MAX_LEN], lockdir[PATH_MAX_LEN], pidf[PATH_MAX_LEN + 16];
    conf_path(p, sizeof(p), "config.conf");
    conf_path(lockdir, sizeof(lockdir), ".conf.lock");
    snprintf(pidf, sizeof(pidf), "%s/pid", lockdir);
    if (!file_exists(p)) return -1;

    int got_lk = 0;
    for (int i = 0; i < 20; i++) {
        if (mkdir(lockdir, 0755) == 0) {
            char ps[32];
            snprintf(ps, sizeof(ps), "%d\n", (int)getpid());
            write_file_trunc(pidf, ps);
            got_lk = 1;
            break;
        }
        if (errno != EEXIST) return -1;
        if (i >= 5) {
            int lp = (int)read_num(pidf);
            if (lp <= 0 || kill(lp, 0) != 0) {
                unlink(pidf);
                rmdir(lockdir);
                continue;
            }
        }
        struct timespec ts = { .tv_sec = 0, .tv_nsec = 50000000L };
        nanosleep(&ts, NULL);
    }
    if (!got_lk) return -1;

    int rc = -1;
    FILE *fp = fopen(p, "r");
    if (fp) {
        static char out[8192];
        size_t pos = 0;
        out[0] = '\0';
        int found = 0;
        char line[256];
        size_t klen = strlen(key);
        while (fgets(line, sizeof(line), fp)) {
            if (strncmp(line, key, klen) == 0 && line[klen] == '=') {
                buf_appendf(out, sizeof(out), &pos, "%s=%s\n", key, val);
                found = 1;
            } else {
                buf_appendf(out, sizeof(out), &pos, "%s", line);
            }
            if (pos >= sizeof(out) - 64) break;
        }
        fclose(fp);
        if (!found && pos < sizeof(out) - 64) {
            buf_appendf(out, sizeof(out), &pos, "%s=%s\n", key, val);
        }
        if (pos > 0) rc = atomic_write_file(p, out);
    }

    if (got_lk) {
        unlink(pidf);
        rmdir(lockdir);
    }
    return rc;
}


/* Returns: 1 = lock acquired, 0 = busy (EEXIST timeout), -1 = fs error (e.g. read-only dir) */
static int acquire_hw_lock(void) {
    char lockdir[PATH_MAX_LEN], pidf[PATH_MAX_LEN + 16];
    mkdir(g_conf_dir, 0755);
    conf_path(lockdir, sizeof(lockdir), ".hw.lock");
    snprintf(pidf, sizeof(pidf), "%s/pid", lockdir);
    for (int i = 0; i < 30; i++) {
        if (mkdir(lockdir, 0755) == 0) {
            char ps[32];
            snprintf(ps, sizeof(ps), "%d\n", (int)getpid());
            write_file_trunc(pidf, ps);
            return 1;
        }
        if (errno != EEXIST) return -1;
        if (i >= 5) {
            int lp = (int)read_num(pidf);
            if (lp <= 0 || kill(lp, 0) != 0) {
                unlink(pidf);
                rmdir(lockdir);
                continue;
            }
        }
        struct timespec ts = { .tv_sec = 0, .tv_nsec = 50000000L };
        nanosleep(&ts, NULL);
    }
    return 0;
}

static void release_hw_lock(int held) {
    if (held != 1) return;
    char lockdir[PATH_MAX_LEN], pidf[PATH_MAX_LEN + 16];
    conf_path(lockdir, sizeof(lockdir), ".hw.lock");
    snprintf(pidf, sizeof(pidf), "%s/pid", lockdir);
    int lp = (int)read_num(pidf);
    if (lp <= 0 || lp == (int)getpid()) {
        unlink(pidf);
        rmdir(lockdir);
    }
}

/* ======================== Hardware Sensors ======================== */
static int is_cable_attached(void) {
    static const char *pres_nodes[] = {
        "class/power_supply/usb/present",
        "class/power_supply/ac/present",
        "class/power_supply/wireless/present",
        "class/power_supply/dc/present",
        NULL
    };
    char p[PATH_MAX_LEN], s[128];
    int has_pres = 0;
    for (int i = 0; pres_nodes[i]; i++) {
        sys_path(p, sizeof(p), pres_nodes[i]);
        if (file_exists(p)) {
            has_pres = 1;
            if (read_num(p) == 1) return 1;
        }
    }

    static const char *on_nodes[] = {
        "class/power_supply/usb/online",
        "class/power_supply/ac/online",
        "class/power_supply/wireless/online",
        "class/power_supply/charger/online",
        "class/power_supply/main/online",
        "class/power_supply/dc/online",
        "class/power_supply/pc_port/online",
        NULL
    };
    for (int i = 0; on_nodes[i]; i++) {
        sys_path(p, sizeof(p), on_nodes[i]);
        if (read_num(p) == 1) return 1;
    }

    sys_path(p, sizeof(p), "class/power_supply/battery/status");
    if (read_str(p, s, sizeof(s)) == 0 && strcmp(s, "Charging") == 0) return 1;

    static const char *tm_nodes[] = {
        "class/qcom-battery/typec_mode",
        "class/power_supply/usb/typec_mode",
        NULL
    };
    int tm_explicit_none = 0;
    for (int i = 0; tm_nodes[i]; i++) {
        sys_path(p, sizeof(p), tm_nodes[i]);
        if (read_str(p, s, sizeof(s)) == 0 && s[0]) {
            if (strcmp(s, "Nothing") != 0 && strcmp(s, "0") != 0 &&
                strcmp(s, "Nothing attached") != 0 && strcasecmp(s, "none") != 0)
                return 1;
            tm_explicit_none = 1;
        }
    }

    /* If hardware explicitly reports typec_mode=Nothing or present=0 (and online=0/not Charging), do NOT trust residual voltage/real_type */
    if (tm_explicit_none || has_pres) return 0;

    static const char *uv_nodes[] = {
        "class/power_supply/usb/voltage_now",
        "class/power_supply/usb/voltage_avg",
        NULL
    };
    for (int i = 0; uv_nodes[i]; i++) {
        sys_path(p, sizeof(p), uv_nodes[i]);
        int64_t v = read_num(p);
        if (v > 3500000 || (v >= 3500 && v <= 30000)) return 1;
    }

    static const char *rt_nodes[] = {
        "class/qcom-battery/real_type",
        "class/qcom-battery/usb_real_type",
        "class/power_supply/usb/real_type",
        NULL
    };
    for (int i = 0; rt_nodes[i]; i++) {
        sys_path(p, sizeof(p), rt_nodes[i]);
        if (read_str(p, s, sizeof(s)) == 0 && s[0]) {
            if (strcasecmp(s, "Unknown") != 0 && strcmp(s, "0") != 0 &&
                strcasecmp(s, "None") != 0 && strcasecmp(s, "Disconnected") != 0)
                return 1;
        }
    }

    sys_path(p, sizeof(p), "class/power_supply/usb/usb_type");
    if (read_str(p, s, sizeof(s)) == 0) {
        char *lb = strchr(s, '[');
        char *rb = lb ? strchr(lb + 1, ']') : NULL;
        if (lb && rb && rb > lb + 1) {
            *rb = '\0';
            const char *act = lb + 1;
            if (strcasecmp(act, "Unknown") != 0 && strcmp(act, "0") != 0 && strcasecmp(act, "None") != 0)
                return 1;
        }
    }
    return 0;
}

static int is_screen_on(void) {
    char dirp[PATH_MAX_LEN], bp[PATH_MAX_LEN + 300];
    int found = 0;

    sys_path(dirp, sizeof(dirp), "class/backlight");
    DIR *d = opendir(dirp);
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            if (ent->d_name[0] == '.') continue;
            snprintf(bp, sizeof(bp), "%s/%s/brightness", dirp, ent->d_name);
            if (file_exists(bp)) {
                found = 1;
                if (read_num(bp) > 0) { closedir(d); return 1; }
            }
        }
        closedir(d);
    }

    sys_path(bp, sizeof(bp), "class/leds/lcd-backlight/brightness");
    if (file_exists(bp)) {
        found = 1;
        if (read_num(bp) > 0) return 1;
    }
    if (found) return 0;

    /* Fallback to dumpsys display only if no backlight sysfs exists (musl-safe, zero popen) */
    char out[256];
    if (run_shell_capture("dumpsys display | grep 'mScreenState=ON' | head -n 1", out, sizeof(out)) == 0 &&
        strstr(out, "mScreenState=ON") != NULL) {
        return 1;
    }
    return 0;
}

static int is_charge_test_locked(void) {
    char p[PATH_MAX_LEN];
    conf_path(p, sizeof(p), ".charge_test.lock");
    if (!file_exists(p)) return 0;
    int pid = (int)read_num(p);
    if (pid > 0 && kill(pid, 0) == 0) {
        char rel[64], cmdp[PATH_MAX_LEN], buf[256];
        snprintf(rel, sizeof(rel), "%d/cmdline", pid);
        proc_path(cmdp, sizeof(cmdp), rel);
        int fd = open(cmdp, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            ssize_t n = read(fd, buf, sizeof(buf) - 1);
            close(fd);
            if (n > 0) {
                for (ssize_t i = 0; i < n; i++) if (buf[i] == '\0') buf[i] = ' ';
                buf[n] = '\0';
                if (strstr(buf, "toolbox.sh")) return 1;
            }
        }
    }
    unlink(p);
    return 0;
}

/* ======================== Multi-Vendor Charge Backends ======================== */
typedef struct {
    const char *name;
    const char *rel_path;
    const char *pause_val;
    const char *resume_val;
    int         is_bypass_pref;
    int         is_night_chg;
    int         is_proc;
} backend_def_t;

static const backend_def_t k_backends[] = {
    { "bypass",           "class/qcom-battery/bypass_charging_enable",           "1", "0", 1, 0, 0 },
    { "mtk_bypass",       "devices/platform/charger/bypass_charger",             "1", "0", 1, 0, 0 },
    { "proc_bypass",      "bypass_charging",                                     "1", "0", 1, 0, 1 },
    { "oplus_mmi",        "class/oplus_chg/battery/mmi_charging_enable",         "0", "1", 1, 0, 0 },
    { "oplus_bat_mmi",    "class/power_supply/battery/mmi_charging_enable",      "0", "1", 1, 0, 0 },
    { "samsung_slate",    "class/power_supply/battery/batt_slate_mode",          "1", "0", 1, 0, 0 },
    { "input_suspend",    "class/qcom-battery/input_suspend",                    "1", "0", 0, 0, 0 },
    { "bat_suspend",      "class/power_supply/battery/input_suspend",            "1", "0", 0, 0, 0 },
    { "pixel_disable",    "class/power_supply/battery/charge_disable",           "1", "0", 0, 0, 0 },
    { "samsung_store",    "class/power_supply/battery/store_mode",               "1", "0", 0, 0, 0 },
    { "night_charging",   "class/qcom-battery/night_charging",                   "1", "0", 0, 1, 0 },
    { "mtk_chg_enabled",  "class/power_supply/mtk-master-charger/charging_enabled", "0", "1", 0, 0, 0 },
    { "charging_enabled", "class/power_supply/battery/charging_enabled",         "0", "1", 0, 0, 0 },
    { "bat_chg_enabled",  "class/power_supply/battery/battery_charging_enabled", "0", "1", 0, 0, 0 },
    { NULL, NULL, NULL, NULL, 0, 0, 0 }
};

static bool get_backend_info(const char *name, char *out_path, size_t psz,
                             char *out_pv, size_t pvsz, char *out_rv, size_t rvsz, int *is_nc) {
    if (is_nc) *is_nc = 0;
    if (strcmp(name, "custom") == 0) {
        if (!g_cn.pause_node[0]) return false;
        snprintf(out_path, psz, "%s", g_cn.pause_node);
        snprintf(out_pv, pvsz, "%s", g_cn.pause_val);
        snprintf(out_rv, rvsz, "%s", g_cn.resume_val);
        return true;
    }
    for (int i = 0; k_backends[i].name; i++) {
        if (strcmp(name, k_backends[i].name) == 0) {
            if (k_backends[i].is_proc) proc_path(out_path, psz, k_backends[i].rel_path); else sys_path(out_path, psz, k_backends[i].rel_path);
            snprintf(out_pv, pvsz, "%s", k_backends[i].pause_val);
            snprintf(out_rv, rvsz, "%s", k_backends[i].resume_val);
            if (is_nc) *is_nc = k_backends[i].is_night_chg;
            return true;
        }
    }
    return false;
}

static bool backend_available(const char *name) {
    char p[PATH_MAX_LEN], pv[32], rv[32];
    if (!get_backend_info(name, p, sizeof(p), pv, sizeof(pv), rv, sizeof(rv), NULL)) return false;
    return is_node_writable(p);
}

static const char *resolve_charge_backend(const char *pref, bool for_bypass) {
    if (pref && pref[0] && strcmp(pref, "auto") != 0) {
        if (backend_available(pref)) return pref;
    }
    if (backend_available("custom")) return "custom";

    if (for_bypass) {
        static const char *byp_order[] = {
            "bypass", "mtk_bypass", "proc_bypass", "oplus_mmi", "oplus_bat_mmi", "samsung_slate",
            "input_suspend", "bat_suspend", "night_charging", NULL
        };
        for (int i = 0; byp_order[i]; i++) {
            if (backend_available(byp_order[i])) return byp_order[i];
        }
    }

    static const char *lim_order[] = {
        "input_suspend", "bat_suspend", "oplus_mmi", "oplus_bat_mmi",
        "samsung_slate", "pixel_disable", "samsung_store", "night_charging",
        "mtk_bypass", "proc_bypass", "mtk_chg_enabled", "charging_enabled", "bat_chg_enabled", NULL
    };
    for (int i = 0; lim_order[i]; i++) {
        if (backend_available(lim_order[i])) return lim_order[i];
    }
    return "none";
}

/* ======================== Exact Per-Node Ownership ======================== */
static bool is_charge_paused_owned(void) {
    char p[PATH_MAX_LEN], np[PATH_MAX_LEN], s[32];
    struct stat st;
    conf_path(p, sizeof(p), ".chg_paused_owned");
    if (stat(p, &st) == 0 && st.st_size > 0) return true;

    conf_path(p, sizeof(p), ".night_chg_owned");
    sys_path(np, sizeof(np), "class/qcom-battery/night_charging");
    if (file_exists(p) && read_str(np, s, sizeof(s)) == 0 && strcmp(s, "1") == 0) return true;
    return false;
}


/* Check whether OUR OWN recorded nodes in .chg_paused_owned are still paused (not overwritten by OEM) */
static bool are_owned_nodes_still_paused(void) {
    char p[PATH_MAX_LEN], line[PATH_MAX_LEN + 64], cur[64];
    conf_path(p, sizeof(p), ".chg_paused_owned");
    FILE *fp = fopen(p, "r");
    if (!fp) return false;
    int checked = 0;
    bool all_still_paused = true;
    while (fgets(line, sizeof(line), fp)) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
        char *sep = strchr(line, '|');
        if (!sep || sep == line || sep[1] == '\0') continue;
        *sep = '\0';
        checked++;
        if (read_str(line, cur, sizeof(cur)) == 0 && strcmp(cur, sep + 1) == 0) {
            all_still_paused = false; /* Externally flipped back to resume_val! */
            break;
        }
    }
    fclose(fp);
    return (checked > 0) && all_still_paused;
}

static bool owned_file_has_line(const char *fpath, const char *target_line) {
    FILE *fp = fopen(fpath, "r");
    if (!fp) return false;
    char line[PATH_MAX_LEN + 64];
    bool found = false;
    while (fgets(line, sizeof(line), fp)) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
        if (strcmp(line, target_line) == 0) { found = true; break; }
    }
    fclose(fp);
    return found;
}

static int record_pause_owned(const char *node, const char *res_val) {
    if (!node || !node[0] || !res_val || !res_val[0]) return -1;
    char p[PATH_MAX_LEN], entry[PATH_MAX_LEN + 48];
    conf_path(p, sizeof(p), ".chg_paused_owned");
    snprintf(entry, sizeof(entry), "%s|%s", node, res_val);
    if (owned_file_has_line(p, entry)) return 0;

    mkdir(g_conf_dir, 0755);
    FILE *fp = fopen(p, "a");
    if (!fp) return -1;
    fprintf(fp, "%s\n", entry);
    int ferr = ferror(fp);
    if (fclose(fp) != 0 || ferr) return -1;
    return owned_file_has_line(p, entry) ? 0 : -1;
}

static void remove_pause_owned(const char *node) {
    char p[PATH_MAX_LEN];
    conf_path(p, sizeof(p), ".chg_paused_owned");
    FILE *fp = fopen(p, "r");
    if (!fp) return;
    static char out[4096];
    size_t pos = 0;
    out[0] = '\0';
    size_t nlen = strlen(node);
    char line[PATH_MAX_LEN + 64];
    while (fgets(line, sizeof(line), fp)) {
        if (strncmp(line, node, nlen) == 0 && line[nlen] == '|') continue;
        buf_appendf(out, sizeof(out), &pos, "%s", line);
        if (pos >= sizeof(out) - 64) break;
    }
    fclose(fp);
    if (pos == 0) {
        unlink(p);
    } else {
        atomic_write_file(p, out);
    }
}

static int resume_all_charging(void) {
    char p[PATH_MAX_LEN], nc_own[PATH_MAX_LEN], nc_node[PATH_MAX_LEN];
    conf_path(p, sizeof(p), ".chg_paused_owned");
    conf_path(nc_own, sizeof(nc_own), ".night_chg_owned");
    sys_path(nc_node, sizeof(nc_node), "class/qcom-battery/night_charging");

    int fail = 0;
    struct stat st;
    if (stat(p, &st) == 0) {
        if (st.st_size > 0) {
            FILE *fp = fopen(p, "r");
            if (!fp) {
                fail = 1;
            } else {
                static char rem[4096];
                size_t rpos = 0;
                rem[0] = '\0';
                char line[PATH_MAX_LEN + 64];
                while (fgets(line, sizeof(line), fp)) {
                    size_t len = strlen(line);
                    while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
                    char *sep = strchr(line, '|');
                    if (!sep || sep == line || sep[1] == '\0') continue;
                    *sep = '\0';
                    const char *nd = line;
                    const char *rv = sep + 1;
                    if (file_exists(nd)) {
                        char cur[64];
                        if (read_str(nd, cur, sizeof(cur)) != 0 || strcmp(cur, rv) != 0) {
                            if (!is_node_writable(nd) || write_node_idempotent(nd, rv) != 0) {
                                fail = 1;
                                buf_appendf(rem, sizeof(rem), &rpos, "%s|%s\n", nd, rv);
                            }
                        }
                    }
                }
                fclose(fp);
                if (rpos > 0) atomic_write_file(p, rem);
                else unlink(p);
            }
        } else {
            /* Legacy empty marker: delete silently without touching OEM nodes */
            unlink(p);
        }
    }

    if (file_exists(nc_own)) {
        int nc_fail = 0;
        char cur[64];
        if (file_exists(nc_node) && (read_str(nc_node, cur, sizeof(cur)) != 0 || strcmp(cur, "0") != 0)) {
            if (!is_node_writable(nc_node) || write_node_idempotent(nc_node, "0") != 0) {
                nc_fail = 1;
                fail = 1;
            }
        }
        if (!nc_fail) unlink(nc_own);
    }

    if (!fail) {
        g_override_cnt = 0;
        g_override_warn = 0;
    }
    return fail ? -1 : 0;
}

static int pause_charging_with(const char *backend) {
    char nd[PATH_MAX_LEN], pv[32], rv[32], cur[64];
    int is_nc = 0;
    if (!get_backend_info(backend, nd, sizeof(nd), pv, sizeof(pv), rv, sizeof(rv), &is_nc)) return -1;
    if (!file_exists(nd)) return -1;

    /* P1-1A: If already at pause value, succeed WITHOUT claiming OEM/3rd-party ownership */
    if (read_str(nd, cur, sizeof(cur)) == 0 && strcmp(cur, pv) == 0) {
        return 0;
    }

    /* Cleanly release mutually exclusive Qcom node ONLY if owned by us */
    char inp_nd[PATH_MAX_LEN], nc_nd[PATH_MAX_LEN], own_p[PATH_MAX_LEN], nc_own[PATH_MAX_LEN];
    sys_path(inp_nd, sizeof(inp_nd), "class/qcom-battery/input_suspend");
    sys_path(nc_nd, sizeof(nc_nd), "class/qcom-battery/night_charging");
    conf_path(own_p, sizeof(own_p), ".chg_paused_owned");
    conf_path(nc_own, sizeof(nc_own), ".night_chg_owned");

    if (strcmp(backend, "bypass") == 0 || strcmp(backend, "night_charging") == 0) {
        char pat[PATH_MAX_LEN + 8];
        snprintf(pat, sizeof(pat), "%s|0", inp_nd);
        if (owned_file_has_line(own_p, pat)) {
            if (write_node_idempotent(inp_nd, "0") == 0) remove_pause_owned(inp_nd);
        }
    }
    if (strcmp(backend, "bypass") == 0 || strcmp(backend, "input_suspend") == 0) {
        if (file_exists(nc_own)) {
            if (write_node_idempotent(nc_nd, "0") == 0) {
                unlink(nc_own);
                remove_pause_owned(nc_nd);
            }
        }
    }

    if (write_node_idempotent(nd, pv) != 0) return -1;
    if (record_pause_owned(nd, rv) != 0) {
        /* Roll back node if ownership recording fails */
        write_node_idempotent(nd, rv);
        return -1;
    }
    if (is_nc) {
        int fd = open(nc_own, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        if (fd >= 0) close(fd);
    }
    return 0;
}

static int is_charge_paused_hw(int cable_attached) {
    char p[PATH_MAX_LEN], s[64];
    if (g_cn.pause_node[0] && read_str(g_cn.pause_node, s, sizeof(s)) == 0 && strcmp(s, g_cn.pause_val) == 0) {
        if (strcmp(g_cn.pause_val, "0") != 0 || cable_attached || is_charge_paused_owned()) return 1;
    }
    for (int i = 0; k_backends[i].name; i++) {
        if (strcmp(k_backends[i].pause_val, "1") == 0) {
            if (k_backends[i].is_proc) proc_path(p, sizeof(p), k_backends[i].rel_path); else sys_path(p, sizeof(p), k_backends[i].rel_path);
            if (read_str(p, s, sizeof(s)) == 0 && strcmp(s, "1") == 0) return 1;
        }
    }
    if (cable_attached || is_charge_paused_owned()) {
        for (int i = 0; k_backends[i].name; i++) {
            if (strcmp(k_backends[i].pause_val, "0") == 0) {
                sys_path(p, sizeof(p), k_backends[i].rel_path);
                if (read_str(p, s, sizeof(s)) == 0 && strcmp(s, "0") == 0) return 1;
            }
        }
    }
    return 0;
}

/* ======================== Slow Charge & Voltage Max ======================== */
static bool is_sysfs_try_writable(const char *path) {
    if (!is_node_writable(path)) return false;
    char cur[64];
    if (read_str(path, cur, sizeof(cur)) != 0 || cur[0] == '\0') return false;
    if (write_str_raw(path, cur) != 0) return false;
    char after[64];
    return read_str(path, after, sizeof(after)) == 0 && strcmp(after, cur) == 0;
}

static void record_slow_boot_max(const char *node, int64_t val) {
    if (!node || !node[0] || val <= 0) return;
    char bid[64], maxf[PATH_MAX_LEN];
    if (read_str("/proc/sys/kernel/random/boot_id", bid, sizeof(bid)) != 0 || !bid[0]) strcpy(bid, "boot");
    conf_path(maxf, sizeof(maxf), ".slow_node_max");
    const char *unit = (val <= 25000) ? "mA" : "uA";

    char line[PATH_MAX_LEN + 128];
    if (read_str(maxf, line, sizeof(line)) == 0) {
        char mb[64] = "", mn[PATH_MAX_LEN] = "", mu[8] = "";
        long long mv = 0;
        if (sscanf(line, "%63[^|]|%511[^|]|%lld|%7s", mb, mn, &mv, mu) == 4) {
            if (strcmp(mb, bid) == 0 && strcmp(mn, node) == 0 && mv >= val) return;
        }
    }
    char out[PATH_MAX_LEN + 128];
    snprintf(out, sizeof(out), "%s|%s|%lld|%s\n", bid, node, (long long)val, unit);
    atomic_write_file(maxf, out);
}

static void read_slow_boot_max(const char *node, int64_t *out_val, char *out_unit, size_t usz) {
    *out_val = 0;
    out_unit[0] = '\0';
    char bid[64], maxf[PATH_MAX_LEN], line[PATH_MAX_LEN + 128];
    if (read_str("/proc/sys/kernel/random/boot_id", bid, sizeof(bid)) != 0 || !bid[0]) strcpy(bid, "boot");
    conf_path(maxf, sizeof(maxf), ".slow_node_max");
    if (read_str(maxf, line, sizeof(line)) == 0) {
        char mb[64] = "", mn[PATH_MAX_LEN] = "", mu[8] = "";
        long long mv = 0;
        if (sscanf(line, "%63[^|]|%511[^|]|%lld|%7s", mb, mn, &mv, mu) == 4) {
            if (strcmp(mb, bid) == 0 && strcmp(mn, node) == 0 && mv > 0) {
                *out_val = mv;
                snprintf(out_unit, usz, "%s", mu);
            }
        }
    }
}

static bool is_none_cache_fresh(const char *val) {
    if (strncmp(val, "NONE|", 5) != 0) return false;
    char *end = NULL;
    long long ts = strtoll(val + 5, &end, 10);
    if (!end || end == val + 5 || ts <= 0) return false;
    long long now = (long long)time(NULL);
    return (now >= ts && (now - ts) < 60);
}

static void invalidate_none_cache(const char *rel) {
    char p[PATH_MAX_LEN], line[PATH_MAX_LEN + 128];
    conf_path(p, sizeof(p), rel);
    if (read_str(p, line, sizeof(line)) == 0 && strstr(line, "|NONE") != NULL) {
        unlink(p);
    }
}

static bool probe_slow_charge_node(char *out_node, size_t sz) {
    out_node[0] = '\0';
    char bid[64], scache[PATH_MAX_LEN], sig[PATH_MAX_LEN + 80], line[PATH_MAX_LEN + 128];
    if (read_str("/proc/sys/kernel/random/boot_id", bid, sizeof(bid)) != 0 || !bid[0]) strcpy(bid, "boot");
    conf_path(scache, sizeof(scache), ".slow_node_cache");
    snprintf(sig, sizeof(sig), "%s:%s", bid, g_cn.slow_node);

    if (read_str(scache, line, sizeof(line)) == 0) {
        char *sep = strchr(line, '|');
        if (sep) {
            *sep = '\0';
            if (strcmp(line, sig) == 0 && sep[1]) {
                if (strncmp(sep + 1, "NONE", 4) == 0) {
                    if (is_none_cache_fresh(sep + 1)) return false;
                } else if (is_node_writable(sep + 1)) {
                    snprintf(out_node, sz, "%s", sep + 1);
                    return true;
                }
            }
        }
    }

    char found[PATH_MAX_LEN] = "";
    int seen_writable_cand = 0;
    if (g_cn.slow_node[0] && is_node_writable(g_cn.slow_node)) {
        seen_writable_cand = 1;
        if (is_sysfs_try_writable(g_cn.slow_node))
            snprintf(found, sizeof(found), "%s", g_cn.slow_node);
    }
    if (!found[0]) {
        static const char *slow_candidates[] = {
            "class/qcom-battery/constant_charge_current_max",
            "class/power_supply/battery/constant_charge_current_max",
            "class/power_supply/battery/constant_charge_current",
            "class/qcom-battery/input_current_limit",
            "class/power_supply/usb/input_current_limit",
            "class/power_supply/usb/current_max",
            "class/power_supply/mtk-master-charger/constant_charge_current_max",
            NULL
        };
        char p[PATH_MAX_LEN];
        for (int i = 0; slow_candidates[i]; i++) {
            sys_path(p, sizeof(p), slow_candidates[i]);
            if (is_node_writable(p)) {
                seen_writable_cand = 1;
                if (is_sysfs_try_writable(p)) {
                    snprintf(found, sizeof(found), "%s", p);
                    break;
                }
            }
        }
    }

    if (found[0]) {
        char out[PATH_MAX_LEN * 2 + 128];
        snprintf(out, sizeof(out), "%s|%s\n", sig, found);
        atomic_write_file(scache, out);
        record_slow_boot_max(found, read_num(found));
        snprintf(out_node, sz, "%s", found);
        return true;
    }
    if (seen_writable_cand) {
        char out[PATH_MAX_LEN + 128];
        snprintf(out, sizeof(out), "%s|NONE|%lld\n", sig, (long long)time(NULL));
        atomic_write_file(scache, out);
    }
    return false;
}

/* Returns: 0 = applied/restored, 1 = write error, 2 = yielded to stricter OEM limit */
static int apply_slow_charge_ma(int ma) {
    char orig[PATH_MAX_LEN];
    conf_path(orig, sizeof(orig), ".orig_charge_limit");

    if (ma > 0) {
        char node[PATH_MAX_LEN];
        if (!probe_slow_charge_node(node, sizeof(node))) return 1;
        int64_t cur = read_num(node);
        record_slow_boot_max(node, cur);
        int64_t bm_val = 0;
        char bm_unit[8] = "";
        read_slow_boot_max(node, &bm_val, bm_unit, sizeof(bm_unit));

        int64_t ref_v = (bm_val > cur) ? bm_val : cur;
        int64_t ov = 0;
        char saved_u[8] = "";
        bool has_orig = false;

        char oline[PATH_MAX_LEN + 64];
        if (read_str(orig, oline, sizeof(oline)) == 0) {
            char on[PATH_MAX_LEN] = "", ou[8] = "";
            long long tmp_ov = 0;
            if (sscanf(oline, "%511[^|]|%lld|%7s", on, &tmp_ov, ou) >= 2) {
                if (on[0] && strcmp(on, node) != 0) {
                    char ovs[32];
                    snprintf(ovs, sizeof(ovs), "%lld", tmp_ov);
                    if (file_exists(on) && write_node_idempotent(on, ovs) != 0) {
                        return 1; /* Keep old snapshot intact if restoring old node fails */
                    }
                    unlink(orig);
                } else {
                    has_orig = true;
                    ov = tmp_ov;
                    if (ov > ref_v) ref_v = ov;
                    snprintf(saved_u, sizeof(saved_u), "%s", ou);
                }
            }
        }

        const char *unit = "uA";
        if (ref_v > 100000) unit = "uA";
        else if (strcmp(saved_u, "mA") == 0) unit = "mA";
        else if (strcmp(saved_u, "uA") == 0) unit = "uA";
        else if (bm_unit[0]) unit = bm_unit;
        else if (ref_v > 0 && ref_v <= 25000) unit = "mA";

        int64_t target = (strcmp(unit, "uA") == 0) ? ((int64_t)ma * 1000LL) : (int64_t)ma;
        bool created_orig = false;

        int64_t save_base = (bm_val > cur) ? bm_val : cur;
        if (!has_orig) {
            if (save_base <= 0) return 1; /* Cannot determine safe original current limit */
            if (cur > 0 && target >= cur) return 2; /* Yield to OEM thermald */
            char out[PATH_MAX_LEN + 64];
            snprintf(out, sizeof(out), "%s|%lld|%s\n", node, (long long)save_base, unit);
            if (atomic_write_file(orig, out) != 0) return 1; /* P1-1: NEVER mutate node without snapshot */
            created_orig = true;
        } else if (ov > 0 && target > ov) {
            target = ov;
        }

        char tstr[32];
        snprintf(tstr, sizeof(tstr), "%lld", (long long)target);
        if (write_node_idempotent(node, tstr) == 0) return 0;
        if (created_orig) {
            /* Only remove newly created snapshot if node is confirmed back at pre-write value */
            int64_t rb_val = (cur > 0) ? cur : save_base;
            char rstr[32];
            snprintf(rstr, sizeof(rstr), "%lld", (long long)rb_val);
            if (read_num(node) == cur || write_node_idempotent(node, rstr) == 0) {
                unlink(orig);
            }
        }
        return 1;
    }

    if (file_exists(orig)) {
        FILE *fp = fopen(orig, "r");
        if (!fp) return 1;
        int rfail = 0;
        char line[PATH_MAX_LEN + 64];
        while (fgets(line, sizeof(line), fp)) {
            char nd[PATH_MAX_LEN] = "", vl[32] = "";
            if (sscanf(line, "%511[^|]|%31[^|\r\n]", nd, vl) == 2) {
                if (file_exists(nd) && vl[0]) {
                    if (write_node_idempotent(nd, vl) != 0) {
                        int64_t now_v = read_num(nd);
                        int64_t orig_v = strtoll(vl, NULL, 10);
                        if (now_v < orig_v) rfail = 1;
                    }
                }
            }
        }
        fclose(fp);
        if (!rfail) unlink(orig);
        return rfail;
    }
    return 0;
}

static bool probe_volt_node(char *out_node, size_t sz) {
    out_node[0] = '\0';
    char bid[64], vcache[PATH_MAX_LEN], sig[PATH_MAX_LEN + 80], line[PATH_MAX_LEN + 128];
    if (read_str("/proc/sys/kernel/random/boot_id", bid, sizeof(bid)) != 0 || !bid[0]) strcpy(bid, "boot");
    conf_path(vcache, sizeof(vcache), ".volt_node_cache");
    snprintf(sig, sizeof(sig), "%s:%s", bid, g_cn.volt_node);

    if (read_str(vcache, line, sizeof(line)) == 0) {
        char *sep = strchr(line, '|');
        if (sep) {
            *sep = '\0';
            if (strcmp(line, sig) == 0 && sep[1]) {
                if (strncmp(sep + 1, "NONE", 4) == 0) {
                    if (is_none_cache_fresh(sep + 1)) return false;
                } else if (is_node_writable(sep + 1)) {
                    snprintf(out_node, sz, "%s", sep + 1);
                    return true;
                }
            }
        }
    }

    char found[PATH_MAX_LEN] = "";
    int seen_writable_cand = 0;
    if (g_cn.volt_node[0] && is_node_writable(g_cn.volt_node)) {
        seen_writable_cand = 1;
        if (is_sysfs_try_writable(g_cn.volt_node))
            snprintf(found, sizeof(found), "%s", g_cn.volt_node);
    }
    if (!found[0]) {
        static const char *vcands[] = {
            "class/power_supply/battery/voltage_max",
            "class/power_supply/bms/voltage_max",
            "class/qcom-battery/voltage_max",
            NULL
        };
        char p[PATH_MAX_LEN];
        for (int i = 0; vcands[i]; i++) {
            sys_path(p, sizeof(p), vcands[i]);
            if (is_node_writable(p)) {
                seen_writable_cand = 1;
                if (is_sysfs_try_writable(p)) {
                    snprintf(found, sizeof(found), "%s", p);
                    break;
                }
            }
        }
    }

    if (found[0]) {
        char out[PATH_MAX_LEN * 2 + 128];
        snprintf(out, sizeof(out), "%s|%s\n", sig, found);
        atomic_write_file(vcache, out);
        snprintf(out_node, sz, "%s", found);
        return true;
    }
    if (seen_writable_cand) {
        char out[PATH_MAX_LEN + 128];
        snprintf(out, sizeof(out), "%s|NONE|%lld\n", sig, (long long)time(NULL));
        atomic_write_file(vcache, out);
    }
    return false;
}

/* Returns: 0 = applied/restored, 1 = write error, 2 = yielded to stricter factory voltage_max */
static int apply_charge_volt_mv(int mv) {
    char orig[PATH_MAX_LEN];
    conf_path(orig, sizeof(orig), ".orig_volt_limit");

    if (mv >= 3900 && mv <= 4450) {
        char node[PATH_MAX_LEN];
        if (!probe_volt_node(node, sizeof(node))) return 1;
        int64_t cur = read_num(node);
        int64_t ov = 0;
        char saved_u[8] = "";
        bool has_orig = false;

        char oline[PATH_MAX_LEN + 64];
        if (read_str(orig, oline, sizeof(oline)) == 0) {
            char on[PATH_MAX_LEN] = "", ou[8] = "";
            long long tmp_ov = 0;
            if (sscanf(oline, "%511[^|]|%lld|%7s", on, &tmp_ov, ou) >= 2) {
                if (on[0] && strcmp(on, node) != 0) {
                    char ovs[32];
                    snprintf(ovs, sizeof(ovs), "%lld", tmp_ov);
                    if (file_exists(on) && write_node_idempotent(on, ovs) != 0) {
                        return 1; /* Keep old snapshot intact if restoring old node fails */
                    }
                    unlink(orig);
                } else {
                    has_orig = true;
                    ov = tmp_ov;
                    snprintf(saved_u, sizeof(saved_u), "%s", ou);
                }
            }
        }

        int64_t ref_v = (ov > cur) ? ov : cur;
        const char *unit = "mV";
        if (ref_v > 100000) unit = "uV";
        else if (strcmp(saved_u, "uV") == 0) unit = "uV";
        int64_t target = (strcmp(unit, "uV") == 0) ? ((int64_t)mv * 1000LL) : (int64_t)mv;
        bool created_orig = false;

        if (!has_orig) {
            if (cur <= 0) return 1; /* P1-2: unknown unit/original voltage, refuse to write */
            if (target >= cur) return 2; /* Lower-only: never raise above factory/thermal limit */
            char out[PATH_MAX_LEN + 64];
            snprintf(out, sizeof(out), "%s|%lld|%s\n", node, (long long)cur, unit);
            if (atomic_write_file(orig, out) != 0) return 1; /* P1-1: NEVER mutate node without snapshot */
            created_orig = true;
        } else if (ov > 0 && target > ov) {
            target = ov;
        }

        char tstr[32];
        snprintf(tstr, sizeof(tstr), "%lld", (long long)target);
        if (write_node_idempotent(node, tstr) == 0) return 0;
        if (created_orig) {
            char rstr[32];
            snprintf(rstr, sizeof(rstr), "%lld", (long long)cur);
            if (read_num(node) == cur || write_node_idempotent(node, rstr) == 0) {
                unlink(orig);
            }
        }
        return 1;
    }

    if (file_exists(orig)) {
        char line[PATH_MAX_LEN + 64];
        if (read_str(orig, line, sizeof(line)) != 0) return 1;
        char nd[PATH_MAX_LEN] = "", vl[32] = "";
        if (sscanf(line, "%511[^|]|%31[^|\r\n]", nd, vl) == 2 && file_exists(nd) && vl[0]) {
            if (write_node_idempotent(nd, vl) != 0) return 1;
        }
        unlink(orig);
    }
    return 0;
}

/* ======================== Sleep Window & Integer PI Thermal ======================== */
static int is_in_sleep_window(const char *win) {
    int sh = 0, sm = 0, eh = 0, em = 0;
    if (strcmp(win, "2300_0630") == 0)      { sh = 23; sm = 0;  eh = 6; em = 30; }
    else if (strcmp(win, "2230_0700") == 0) { sh = 22; sm = 30; eh = 7; em = 0; }
    else if (strcmp(win, "0000_0600") == 0) { sh = 0;  sm = 0;  eh = 6; em = 0; }
    else return 0;

    time_t now = time(NULL);
    struct tm lt;
    if (!localtime_r(&now, &lt)) return 0;
    int cur = lt.tm_hour * 60 + lt.tm_min;
    int smin = sh * 60 + sm;
    int emin = eh * 60 + em;
    if (smin <= emin) return (cur >= smin && cur < emin) ? 1 : 0;
    return (cur >= smin || cur < emin) ? 1 : 0;
}

static void write_active_slow_ma(int ma) {
    int norm = (ma > 0) ? ma : 0;
    g_active_slow_ma = norm;
    char p[PATH_MAX_LEN];
    conf_path(p, sizeof(p), ".active_slow_ma");
    if (g_uds_active && g_disk_slow_ma == norm && (norm <= 0 || file_exists(p))) {
        return; /* Change-only mirror: self-heals if unlinked, zero steady-state flash writes */
    }
    if (norm <= 0) {
        unlink(p);
        g_disk_slow_ma = 0;
    } else {
        char buf[32];
        snprintf(buf, sizeof(buf), "%d\n", norm);
        if (atomic_write_file(p, buf) == 0) g_disk_slow_ma = norm;
    }
}

static void write_daemon_state(void) {
    char p[PATH_MAX_LEN], buf[128];
    conf_path(p, sizeof(p), ".daemon_state");
    if (g_uds_active &&
        strcmp(g_disk_pi_st, g_pi_state) == 0 &&
        g_disk_pi_ma == g_pi_ma &&
        g_disk_ov_warn == g_override_warn &&
        file_exists(p)) {
        return; /* Change-only mirror: self-heals if unlinked, zero steady-state flash writes */
    }
    snprintf(buf, sizeof(buf), "%s|%d|%d|%d\n", g_pi_state, g_pi_ma, g_pi_slope_ema, g_override_warn);
    if (atomic_write_file(p, buf) == 0) {
        snprintf(g_disk_pi_st, sizeof(g_disk_pi_st), "%s", g_pi_state);
        g_disk_pi_ma = g_pi_ma;
        g_disk_ov_warn = g_override_warn;
    }
}

static void reset_pi(const char *state) {
    g_pi_int_x100 = 0;
    g_pi_active = 0;
    g_pi_ma = 0;
    g_pi_slope_ema = 0;
    snprintf(g_pi_state, sizeof(g_pi_state), "%s", state);
}

static int compute_pi_ma(int temp_dc, int tgt_c, int cap, int paused) {
    int64_t now = mono_ms();
    int tgt_dc = tgt_c * 10;

    if (tgt_c <= 0) {
        reset_pi("idle");
        return 0;
    }
    if (cap > 0 && cap <= 15 && temp_dc < 400) {
        reset_pi("exempt");
        return 0;
    }
    if (paused) {
        g_pi_ma = 0;
        if (temp_dc <= tgt_dc - 20) {
            g_pi_int_x100 = 0;
            g_pi_active = 0;
            g_pi_slope_ema = 0;
        }
        snprintf(g_pi_state, sizeof(g_pi_state), "paused");
        g_pi_last_ms = now;
        g_pi_last_temp = temp_dc;
        return 0;
    }

    int dt_s = 2;
    if (g_pi_last_ms > 0 && now > g_pi_last_ms) {
        dt_s = (int)((now - g_pi_last_ms) / 1000LL);
        if (dt_s < 1) dt_s = 1;
        if (dt_s > 30) dt_s = 30;
        int raw_slope = ((temp_dc - g_pi_last_temp) * 60) / dt_s; /* 0.1C per minute */
        g_pi_slope_ema = (g_pi_slope_ema * 3 + raw_slope) / 4;
    }
    g_pi_last_ms = now;
    g_pi_last_temp = temp_dc;

    int err = temp_dc - tgt_dc; /* in 0.1C */
    if (!g_pi_active && temp_dc < tgt_dc - 15) {
        g_pi_int_x100 = 0;
        g_pi_ma = 0;
        snprintf(g_pi_state, sizeof(g_pi_state), "idle");
        return 0;
    }

    g_pi_active = 1;
    /* Determine upper ceiling from boot max (default 3500 mA) */
    int max_ma = 3500;
    char snode[PATH_MAX_LEN];
    if (probe_slow_charge_node(snode, sizeof(snode))) {
        int64_t bmv = 0;
        char bmu[8] = "";
        read_slow_boot_max(snode, &bmv, bmu, sizeof(bmu));
        if (bmv > 0) {
            int64_t m = (strcmp(bmu, "uA") == 0 || bmv > 25000) ? (bmv / 1000) : bmv;
            if (m >= 1500 && m <= 12000) max_ma = (int)m;
        }
    }

    /* Update integer integral: +150 mA*100 per 0.1C*10s -> +15*err*dt_s */
    g_pi_int_x100 += (int64_t)err * (int64_t)dt_s * 15LL;
    int64_t max_int = (int64_t)(max_ma - 600) * 100LL;
    if (g_pi_int_x100 < 0) g_pi_int_x100 = 0;
    if (g_pi_int_x100 > max_int) g_pi_int_x100 = max_int;

    /* P term: 100 mA per 0.1C; D feedforward (rising only): 40 mA per (0.1C/min) */
    int64_t p_term = (err > 0) ? ((int64_t)err * 100LL) : ((int64_t)err * 50LL);
    int64_t d_term = (g_pi_slope_ema > 0) ? ((int64_t)g_pi_slope_ema * 40LL) : 0;
    int64_t reduction = p_term + (g_pi_int_x100 / 100LL) + d_term;

    int out_ma = (int)((int64_t)max_ma - reduction);
    if (out_ma < 600) out_ma = 600;
    if (out_ma >= max_ma - 100 && temp_dc <= tgt_dc - 20) {
        reset_pi("idle");
        return 0;
    }
    if (out_ma > max_ma) out_ma = max_ma;
    /* Quantize to 100mA steps */
    out_ma = ((out_ma + 50) / 100) * 100;
    if (out_ma < 600) out_ma = 600;

    g_pi_ma = out_ma;
    snprintf(g_pi_state, sizeof(g_pi_state), "active");
    return out_ma;
}

static void apply_smart_slow_c(int cap, int temp_dc) {
    char slp_own[PATH_MAX_LEN], orig[PATH_MAX_LEN];
    conf_path(slp_own, sizeof(slp_own), ".sleep_slow_owned");
    conf_path(orig, sizeof(orig), ".orig_charge_limit");

    if (g_cfg.override_full == 1) {
        int rrc = apply_slow_charge_ma(0);
        reset_pi("idle");
        if (rrc == 0) {
            write_active_slow_ma(0);
            unlink(slp_own);
        }
        write_daemon_state();
        return;
    }

    int low_exempt = (cap > 0 && cap <= 15) ? 1 : 0;
    int desired_ma = 0;
    int need_sleep = 0;

    if (!low_exempt && g_cfg.slow_charge_ma > 0) {
        desired_ma = g_cfg.slow_charge_ma;
    }

    if (!low_exempt && strcmp(g_cfg.sleep_charge_win, "off") != 0 && is_in_sleep_window(g_cfg.sleep_charge_win)) {
        int slp_ma = (cap >= 80) ? 1000 : 1500;
        if (desired_ma == 0 || slp_ma < desired_ma) {
            desired_ma = slp_ma;
            if (g_cfg.slow_charge_ma <= 0) need_sleep = 1;
        }
    } else {
        unlink(slp_own);
    }

    int eff_tgt = g_cfg.thermal_target_temp > 0 ? g_cfg.thermal_target_temp : (g_cfg.step_thermal_limit ? 38 : 0);
    int64_t saved_int = g_pi_int_x100;
    int pi_ma = compute_pi_ma(temp_dc, eff_tgt, cap, g_paused);
    if (pi_ma > 0 && desired_ma > 0 && pi_ma > desired_ma) {
        /* Manual or sleep limit is stricter than PI -> freeze integral to prevent windup */
        g_pi_int_x100 = saved_int;
    } else if (pi_ma > 0 && (desired_ma == 0 || pi_ma <= desired_ma)) {
        desired_ma = pi_ma;
        need_sleep = 0;
    }

    if (desired_ma > 0) {
        int rc = apply_slow_charge_ma(desired_ma);
        if (rc == 0) {
            if (need_sleep) {
                int fd = open(slp_own, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
                if (fd >= 0) close(fd);
            } else {
                unlink(slp_own);
            }
            write_active_slow_ma(desired_ma);
        } else if (rc == 2) {
            /* OEM thermald stricter -> freeze PI integral to prevent windup */
            g_pi_int_x100 = saved_int;
            if (eff_tgt > 0) snprintf(g_pi_state, sizeof(g_pi_state), "yield");
            unlink(slp_own);
            write_active_slow_ma(0);
        } else {
            /* Hardware write error -> freeze PI integral & do not report fake active state */
            g_pi_int_x100 = saved_int;
            g_pi_ma = 0;
            if (eff_tgt > 0) snprintf(g_pi_state, sizeof(g_pi_state), "error");
        }
    } else {
        int rrc = file_exists(orig) ? apply_slow_charge_ma(0) : 0;
        if (rrc == 0) {
            unlink(slp_own);
            write_active_slow_ma(0);
        }
    }
    write_daemon_state();
}

/* ======================== Coulomb Integration ======================== */
static int detect_curr_is_ua(int64_t curr_raw, bool latch) {
    int64_t abs_c = curr_raw < 0 ? -curr_raw : curr_raw;
    char p[PATH_MAX_LEN];
    sys_path(p, sizeof(p), "class/power_supply/battery/current_avg");
    int64_t cavg = read_num(p);
    if (cavg < 0) cavg = -cavg;
    if (cavg > 25000 && cavg < 50000000) {
        if (latch) {
            g_ua_hits = 2;
            g_curr_is_ua = 1;
        }
        return 1;
    }
    if (abs_c > 25000 && abs_c < 50000000) {
        if (latch) {
            if (g_ua_hits < 10) g_ua_hits++;
            if (g_ua_hits >= 2) g_curr_is_ua = 1;
        }
        return 1;
    }
    if (latch && g_curr_is_ua != 1) {
        g_ua_hits = 0; /* Reject 1-sample sensor glitch from accumulating */
    }
    return (g_curr_is_ua == 1) ? 1 : 0;
}

static void update_coulomb(int cable, int cap, const char *status, int64_t curr_raw) {
    char cf[PATH_MAX_LEN];
    conf_path(cf, sizeof(cf), ".coulomb_state");
    int is_ua = detect_curr_is_ua(curr_raw, true);
    if (!cable) {
        if (g_coul_active) {
            g_coul_active = 0;
            g_coul_last_ms = 0;
            g_coul_uah = 0;
            g_coul_added_mah = 0;
            g_coul_est_mah = 0;
            unlink(cf);
            g_disk_coul_add = -1;
            g_disk_coul_est = -1;
        }
        return;
    }
    int64_t now = mono_ms();
    int64_t abs_c = curr_raw < 0 ? -curr_raw : curr_raw;
    int64_t curr_ma = is_ua ? (abs_c / 1000) : abs_c;

    if (!g_coul_active) {
        g_coul_active = 1;
        g_coul_start_soc = cap;
        g_coul_last_ms = now;
        g_coul_uah = 0;
        g_coul_added_mah = 0;
        g_coul_est_mah = 0;
        unlink(cf);
        g_disk_coul_add = -1;
        g_disk_coul_est = -1;
        return;
    }

    int64_t dt_ms = now - g_coul_last_ms;
    g_coul_last_ms = now;
    if (dt_ms > 0 && dt_ms <= 60000 && strcmp(status, "Charging") == 0 && curr_ma >= 50 && curr_ma <= 25000) {
        g_coul_uah += (curr_ma * dt_ms) / 3600LL; /* mA * ms / 3600 = uAh */
    }
    int delta_soc = cap - g_coul_start_soc;
    g_coul_added_mah = (int)(g_coul_uah / 1000LL);
    if (delta_soc >= 20 && g_coul_added_mah >= 300) {
        g_coul_est_mah = (g_coul_added_mah * 100) / delta_soc;
    }
    if (g_coul_added_mah > 0) {
        bool need_disk = !g_uds_active ||
                         g_disk_coul_add < 0 ||
                         (g_coul_added_mah - g_disk_coul_add >= 50) ||
                         (g_coul_est_mah != g_disk_coul_est);
        if (need_disk) {
            char buf[128];
            snprintf(buf, sizeof(buf), "%d|%d|%d|%d\n", g_coul_start_soc, cap, g_coul_added_mah, g_coul_est_mah);
            if (atomic_write_file(cf, buf) == 0) {
                g_disk_coul_add = g_coul_added_mah;
                g_disk_coul_est = g_coul_est_mah;
            }
        }
    }
}

/* ======================== Auxiliary Commands ======================== */
static void post_notify(int paused, const char *msg) {
    if (g_cfg.bypass_notify != 1) return;
    pid_t pid = fork();
    if (pid == 0) {
        reset_child_signals();
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, 0); dup2(dn, 1); dup2(dn, 2);
            if (dn > 2) close(dn);
        }
        const char *title = paused ? "通用控充保护已介入" : "通用控充已恢复正常充电";
        execl("/system/bin/cmd", "cmd", "notification", "post", "-t", title, "universal_chg_tag", msg, (char *)NULL);
        execlp("cmd", "cmd", "notification", "post", "-t", title, "universal_chg_tag", msg, (char *)NULL);
        _exit(127);
    } else if (pid > 0) {
        int st = 0;
        while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    }
}

static int apply_refresh_raw(const char *mode) {
    if (!mode || !mode[0]) return -1;
    pid_t pid = fork();
    if (pid == 0) {
        reset_child_signals();
        int dn = open("/dev/null", O_RDWR);
        if (dn >= 0) {
            dup2(dn, 0); dup2(dn, 1); dup2(dn, 2);
            if (dn > 2) close(dn);
        }
        execl("/system/bin/sh", "sh", g_toolbox, "_apply_refresh_raw", mode, (char *)NULL);
        execl("/bin/sh", "sh", g_toolbox, "_apply_refresh_raw", mode, (char *)NULL);
        _exit(127);
    } else if (pid > 0) {
        int st = 0;
        while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
        if (WIFEXITED(st)) return WEXITSTATUS(st);
    }
    return -1;
}

static void restore_low_bat_refresh(const char *lbf) {
    char saved[16] = "";
    if (file_exists(lbf) && read_str(lbf, saved, sizeof(saved)) == 0 && saved[0]) {
        snprintf(g_saved_refresh, sizeof(g_saved_refresh), "%s", saved);
    }
    const char *tgt = "auto";
    if (strcmp(g_saved_refresh, "60") == 0 || strcmp(g_saved_refresh, "120") == 0) {
        tgt = g_saved_refresh;
    } else if (strcmp(g_cfg.refresh_mode, "60") == 0 || strcmp(g_cfg.refresh_mode, "120") == 0) {
        tgt = g_cfg.refresh_mode;
    }
    if (apply_refresh_raw(tgt) == 0) {
        unlink(lbf);
        g_low_bat_active = 0;
    }
}

static int match_pkg_exact(const char *procname, char **pkgs, int npkg) {
    if (!procname || !procname[0]) return 0;
    for (int i = 0; i < npkg; i++) {
        size_t plen = strlen(pkgs[i]);
        if (plen == 0) continue;
        if (strcmp(procname, pkgs[i]) == 0 ||
            (strncmp(procname, pkgs[i], plen) == 0 && procname[plen] == ':')) {
            return 1;
        }
    }
    return 0;
}

static void free_pkg_list(char **pkgs, int npkg) {
    if (!pkgs) return;
    for (int i = 0; i < npkg; i++) free(pkgs[i]);
    free(pkgs);
}

static int is_game_foreground(void) {
    char gp[PATH_MAX_LEN];
    conf_path(gp, sizeof(gp), "game_pkgs.list");
    FILE *gfp = fopen(gp, "r");
    if (!gfp) return 0;

    char **pkgs = NULL;
    int npkg = 0, cap_pkg = 0;
    char line[256];
    while (npkg < 2048 && fgets(line, sizeof(line), gfp)) {
        size_t len = strlen(line);
        while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
        if (line[0] == '\0' || line[0] == '#') continue;
        if (npkg >= cap_pkg) {
            int ncap = cap_pkg ? cap_pkg * 2 : 32;
            char **tmp = (char **)realloc(pkgs, (size_t)ncap * sizeof(char *));
            if (!tmp) break;
            pkgs = tmp;
            cap_pkg = ncap;
        }
        char *dup = (char *)malloc(len + 1);
        if (!dup) break;
        memcpy(dup, line, len + 1);
        pkgs[npkg++] = dup;
    }
    fclose(gfp);
    if (npkg == 0) {
        free_pkg_list(pkgs, npkg);
        return 0;
    }

    int found = 0;
    /* Fast path: zero-fork pure C scan of cpuset/top-app cgroup + /proc/<pid>/cmdline (<0.3ms) */
    char cg_paths[5][PATH_MAX_LEN];
    int ncg = 0;
    if (g_cpuset[0]) {
        join_path(cg_paths[ncg++], sizeof(cg_paths[0]), g_cpuset, "top-app/cgroup.procs");
        join_path(cg_paths[ncg++], sizeof(cg_paths[0]), g_cpuset, "top-app/tasks");
    } else {
        snprintf(cg_paths[ncg++], sizeof(cg_paths[0]), "/dev/cpuset/top-app/cgroup.procs");
        snprintf(cg_paths[ncg++], sizeof(cg_paths[0]), "/sys/fs/cgroup/top-app/cgroup.procs");
        snprintf(cg_paths[ncg++], sizeof(cg_paths[0]), "/dev/cpuctl/top-app/cgroup.procs");
        snprintf(cg_paths[ncg++], sizeof(cg_paths[0]), "/dev/cpuset/top-app/tasks");
        snprintf(cg_paths[ncg++], sizeof(cg_paths[0]), "/dev/cpuctl/top-app/tasks");
    }

    int scanned_cgroup = 0;
    for (int ci = 0; ci < ncg; ci++) {
        FILE *cfp = fopen(cg_paths[ci], "r");
        if (!cfp) continue;
        int seen_pid = 0;
        char pline[32];
        while (fgets(pline, sizeof(pline), cfp)) {
            long pid = strtol(pline, NULL, 10);
            if (pid <= 0) continue;
            seen_pid = 1;
            char rel[64], cmdp[PATH_MAX_LEN], cbuf[256];
            snprintf(rel, sizeof(rel), "%ld/cmdline", pid);
            proc_path(cmdp, sizeof(cmdp), rel);
            int fd = open(cmdp, O_RDONLY | O_CLOEXEC);
            if (fd < 0) continue;
            ssize_t nr = read(fd, cbuf, sizeof(cbuf) - 1);
            close(fd);
            if (nr <= 0) continue;
            cbuf[nr] = '\0'; /* argv[0] ends at first NUL byte */
            if (match_pkg_exact(cbuf, pkgs, npkg)) {
                found = 1;
                break;
            }
        }
        fclose(cfp);
        if (seen_pid) scanned_cgroup = 1;
        if (found) break;
    }

    if (!scanned_cgroup) {
        /* Fallback only on legacy kernels lacking top-app cpuset cgroup (zero popen, package-boundary match) */
        static const char *cmds[2] = {
            "dumpsys window displays | grep -E 'mCurrentFocus|mFocusedApp' | head -n 2",
            "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' | head -n 2"
        };
        char out[1024];
        for (int ci = 0; ci < 2; ci++) {
            if (run_shell_capture(cmds[ci], out, sizeof(out)) != 0 || !out[0]) continue;
            for (int i = 0; i < npkg && !found; i++) {
                size_t plen = strlen(pkgs[i]);
                if (plen == 0) continue;
                const char *cur = out;
                while ((cur = strstr(cur, pkgs[i])) != NULL) {
                    bool left_ok = (cur == out) ||
                                   (!isalnum((unsigned char)cur[-1]) && cur[-1] != '.' && cur[-1] != '_' && cur[-1] != '-');
                    char rc = cur[plen];
                    bool right_ok = (rc == '\0') ||
                                    (!isalnum((unsigned char)rc) && rc != '.' && rc != '_' && rc != '-');
                    if (left_ok && right_ok) { found = 1; break; }
                    cur += plen;
                }
            }
            break;
        }
    }

    free_pkg_list(pkgs, npkg);
    return found;
}

/* ======================== AF_UNIX (SO_PEERCRED) Control Plane & Fast Status ======================== */
static uint64_t fnv1a_64(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    for (; s && *s; s++) {
        h ^= (unsigned char)*s;
        h *= 1099511628211ULL;
    }
    return h;
}

static socklen_t build_uds_addr(struct sockaddr_un *sa) {
    memset(sa, 0, sizeof(*sa));
    sa->sun_family = AF_UNIX;
    sa->sun_path[0] = '\0'; /* Linux abstract namespace: zero filesystem footprint */
    int n = snprintf(sa->sun_path + 1, sizeof(sa->sun_path) - 1, "utb_chgd_%016" PRIx64, fnv1a_64(g_conf_dir));
    if (n < 0) n = 0;
    if ((size_t)n >= sizeof(sa->sun_path) - 1) n = (int)(sizeof(sa->sun_path) - 2);
    return (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + (size_t)n);
}

static int open_uds_server(void) {
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    struct sockaddr_un sa;
    socklen_t slen = build_uds_addr(&sa);
    if (bind(fd, (struct sockaddr *)&sa, slen) != 0 || listen(fd, 8) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static int query_uds_daemon(const char *cmd, char *resp, size_t rsz) {
    if (!cmd || !resp || rsz == 0) return -1;
    resp[0] = '\0';
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;

    struct timeval tv = { .tv_sec = 0, .tv_usec = 200000 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_un sa;
    socklen_t slen = build_uds_addr(&sa);
    if (connect(fd, (struct sockaddr *)&sa, slen) != 0) {
        close(fd);
        return -1;
    }
    size_t clen = strlen(cmd);
    ssize_t w = send(fd, cmd, clen, MSG_NOSIGNAL);
    if (w != (ssize_t)clen) {
        close(fd);
        return -1;
    }
    shutdown(fd, SHUT_WR);

    size_t pos = 0;
    while (pos + 1 < rsz) {
        ssize_t r = recv(fd, resp + pos, rsz - 1 - pos, 0);
        if (r < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return -1;
        }
        if (r == 0) break;
        pos += (size_t)r;
    }
    resp[pos] = '\0';
    close(fd);
    return (pos > 0) ? 0 : -1;
}

static void format_fast_status_json(char *out, size_t outsz, bool from_daemon) {
    if (!from_daemon) {
        load_custom_nodes();
        load_config();
    }

    char p[PATH_MAX_LEN], bs[64] = "Unknown", rt[64] = "";
    sys_path(p, sizeof(p), "class/power_supply/battery/capacity"); int64_t bl = read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/temp");     int64_t bt = read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/current_now"); int64_t bc = read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/voltage_now"); int64_t bv = read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/status");
    if (read_str(p, bs, sizeof(bs)) != 0 || !bs[0]) strcpy(bs, "Unknown");

    sys_path(p, sizeof(p), "class/qcom-battery/real_type");
    if (read_str(p, rt, sizeof(rt)) != 0 || !rt[0]) {
        sys_path(p, sizeof(p), "class/power_supply/usb/real_type");
        read_str(p, rt, sizeof(rt));
    }
    if (!rt[0]) {
        char ut[128];
        sys_path(p, sizeof(p), "class/power_supply/usb/usb_type");
        if (read_str(p, ut, sizeof(ut)) == 0) {
            char *lb = strchr(ut, '[');
            char *rb = lb ? strchr(lb + 1, ']') : NULL;
            if (lb && rb && rb > lb + 1) {
                *rb = '\0';
                if (strcasecmp(lb + 1, "Unknown") != 0 && strcasecmp(lb + 1, "None") != 0)
                    snprintf(rt, sizeof(rt), "%s", lb + 1);
            }
        }
    }
    if (!rt[0]) {
        sys_path(p, sizeof(p), "class/power_supply/usb/type");
        read_str(p, rt, sizeof(rt));
    }

    int ca = is_cable_attached();
    int cp = is_charge_paused_hw(ca);

    long long mt = 0, ma = 0;
    FILE *mfp = fopen("/proc/meminfo", "r");
    if (mfp) {
        char line[128];
        while (fgets(line, sizeof(line), mfp)) {
            long long v = 0;
            if (sscanf(line, "MemTotal: %lld kB", &v) == 1) mt = v / 1024;
            else if (sscanf(line, "MemAvailable: %lld kB", &v) == 1) ma = v / 1024;
            if (mt > 0 && ma > 0) break;
        }
        fclose(mfp);
    }

    int64_t asm_ma = 0;
    char pi_st[24] = "idle";
    int pi_ma = 0, ov_warn = 0;
    int c_added = 0, c_est = 0;

    if (ca) {
        if (from_daemon) {
            asm_ma = g_active_slow_ma;
            snprintf(pi_st, sizeof(pi_st), "%s", g_pi_state);
            pi_ma = g_pi_ma;
            ov_warn = g_override_warn;
            c_added = g_coul_added_mah;
            c_est = g_coul_est_mah;
        } else {
            conf_path(p, sizeof(p), ".active_slow_ma");
            asm_ma = read_num(p);
            char ds[128];
            conf_path(p, sizeof(p), ".daemon_state");
            if (read_str(p, ds, sizeof(ds)) == 0) {
                int slope_dummy = 0;
                sscanf(ds, "%23[^|]|%d|%d|%d", pi_st, &pi_ma, &slope_dummy, &ov_warn);
            }
            char cs[128];
            conf_path(p, sizeof(p), ".coulomb_state");
            if (read_str(p, cs, sizeof(cs)) == 0) {
                int s0 = 0, s1 = 0;
                sscanf(cs, "%d|%d|%d|%d", &s0, &s1, &c_added, &c_est);
            }
        }
    }

    size_t pos = 0;
    out[0] = '\0';
    int cua = detect_curr_is_ua(bc, false);
    buf_appendf(out, outsz, &pos,
                "{\"bat_level\":%lld,\"bat_temp\":%lld,\"bat_curr\":%lld,\"bat_volt\":%lld,\"curr_is_ua\":%d,\"bat_status\":",
                (long long)bl, (long long)bt, (long long)bc, (long long)bv, cua);
    buf_append_json_escaped(out, outsz, &pos, bs);
    buf_appendf(out, outsz, &pos, ",\"real_type\":");
    buf_append_json_escaped(out, outsz, &pos, rt);
    buf_appendf(out, outsz, &pos,
                ",\"cable_attached\":%d,\"charge_paused_hw\":%d,\"mem_total\":%lld,\"mem_avail\":%lld,"
                "\"override_full\":%d,\"active_slow_ma\":%lld,\"pi_state\":",
                ca, cp, mt, ma, g_cfg.override_full ? 1 : 0, (long long)asm_ma);
    buf_append_json_escaped(out, outsz, &pos, pi_st);
    buf_appendf(out, outsz, &pos,
                ",\"pi_ma\":%d,\"override_warn\":%d,\"coulomb_added_mah\":%d,\"coulomb_est_mah\":%d}\n",
                pi_ma, ov_warn, c_added, c_est);
}

static int run_fast_status(void) {
    char resp[1024];
    if (query_uds_daemon("FAST_STATUS\n", resp, sizeof(resp)) == 0 && resp[0] == '{') {
        fputs(resp, stdout);
        return 0;
    }
    format_fast_status_json(resp, sizeof(resp), false);
    fputs(resp, stdout);
    return 0;
}

static int run_state_kv(void) {
    char resp[256];
    if (query_uds_daemon("STATE_KV\n", resp, sizeof(resp)) == 0 && strchr(resp, '|') != NULL) {
        fputs(resp, stdout);
        return 0;
    }
    /* Offline fallback: read persisted files */
    char p[PATH_MAX_LEN], pi_st[24] = "idle";
    int64_t asm_ma = 0;
    int pi_ma = 0, ov_warn = 0, c_added = 0, c_est = 0;
    if (is_cable_attached()) {
        conf_path(p, sizeof(p), ".active_slow_ma");
        asm_ma = read_num(p);
        char ds[128];
        conf_path(p, sizeof(p), ".daemon_state");
        if (read_str(p, ds, sizeof(ds)) == 0) {
            int sd = 0;
            sscanf(ds, "%23[^|]|%d|%d|%d", pi_st, &pi_ma, &sd, &ov_warn);
        }
        char cs[128];
        conf_path(p, sizeof(p), ".coulomb_state");
        if (read_str(p, cs, sizeof(cs)) == 0) {
            int s0 = 0, s1 = 0;
            sscanf(cs, "%d|%d|%d|%d", &s0, &s1, &c_added, &c_est);
        }
    }
    printf("%lld|%s|%d|%d|%d|%d\n", (long long)asm_ma, pi_st, pi_ma, ov_warn, c_added, c_est);
    return 0;
}

static void handle_uds_clients(int uds_fd, bool *need_eval) {
    for (;;) {
        int cfd = accept(uds_fd, NULL, NULL);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            break;
        }
        struct ucred cred;
        socklen_t clen = sizeof(cred);
        if (getsockopt(cfd, SOL_SOCKET, SO_PEERCRED, &cred, &clen) != 0 ||
            (cred.uid != 0 && cred.uid != geteuid())) {
            close(cfd);
            continue;
        }
        struct timeval tv = { .tv_sec = 0, .tv_usec = 80000 };
        setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        char req[64];
        ssize_t r = recv(cfd, req, sizeof(req) - 1, 0);
        if (r > 0) {
            req[r] = '\0';
            char *nl = strchr(req, '\n');
            if (nl) *nl = '\0';
            char resp[1024];
            if (strcmp(req, "FAST_STATUS") == 0) {
                format_fast_status_json(resp, sizeof(resp), true);
                (void)send(cfd, resp, strlen(resp), MSG_NOSIGNAL);
            } else if (strcmp(req, "STATE_KV") == 0) {
                if (is_cable_attached()) {
                    snprintf(resp, sizeof(resp), "%d|%s|%d|%d|%d|%d\n",
                             g_active_slow_ma, g_pi_state, g_pi_ma, g_override_warn,
                             g_coul_added_mah, g_coul_est_mah);
                } else {
                    snprintf(resp, sizeof(resp), "0|idle|0|0|0|0\n");
                }
                (void)send(cfd, resp, strlen(resp), MSG_NOSIGNAL);
            } else if (strcmp(req, "PING") == 0) {
                (void)send(cfd, "OK\n", 3, MSG_NOSIGNAL);
            } else if (strcmp(req, "RELOAD") == 0) {
                if (need_eval) *need_eval = true;
                (void)send(cfd, "OK\n", 3, MSG_NOSIGNAL);
            }
        }
        close(cfd);
    }
}

/* ======================== Core Policy Evaluation ======================== */
/* Returns recommended next timer interval in seconds (0 = disarm timerfd, pure uevent sleep!) */
static int evaluate_once_locked(bool has_netlink);

static int evaluate_once(bool has_netlink) {
    int held = acquire_hw_lock();
    if (held == 0) return 1; /* Busy (e.g. toolbox.sh mutating hw+conf): retry in 1s */
    int next_s = evaluate_once_locked(has_netlink);
    release_hw_lock(held);
    return next_s;
}

static int evaluate_once_locked(bool has_netlink) {
    if (is_charge_test_locked()) return 2;

    load_custom_nodes();
    load_config();

    int cable = is_cable_attached();
    char p[PATH_MAX_LEN], status[64] = "Unknown";
    sys_path(p, sizeof(p), "class/power_supply/battery/capacity"); int cap = (int)read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/temp");     int temp = (int)read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/current_now"); int64_t curr = read_num(p);
    sys_path(p, sizeof(p), "class/power_supply/battery/status");
    read_str(p, status, sizeof(status));

    update_coulomb(cable, cap, status, curr);

    if (g_last_cable != -1 && g_last_cable != cable) {
        if (cable) {
            invalidate_none_cache(".slow_node_cache");
            invalidate_none_cache(".volt_node_cache");
        }
        char evm[96];
        int t_abs = temp < 0 ? -temp : temp; snprintf(evm, sizeof(evm), "soc=%d%% temp=%s%d.%dC", cap, temp < 0 ? "-" : "", t_abs / 10, t_abs % 10);
        log_charge_event(cable ? "PLUG" : "UNPLUG", evm);
    }
    g_last_cable = cable;

    if (!cable) {
        if (g_cold_start && is_charge_paused_owned()) {
            g_unplug_streak = 2; /* Immediate orphan pause cleanup on cold boot unplugged */
        } else {
            g_unplug_streak++;
        }
        g_cold_start = 0;
        if (g_unplug_streak >= 2) {
            int changed = 0;
            if (g_cfg.override_full == 1 && atomic_set_conf_key("OVERRIDE_FULL", "0") == 0) { g_cfg.override_full = 0; changed = 1; }
            if (g_cfg.bypass_force == 1 && atomic_set_conf_key("BYPASS_FORCE", "0") == 0) { g_cfg.bypass_force = 0; changed = 1; }

            char orig_slow[PATH_MAX_LEN], orig_volt[PATH_MAX_LEN];
            conf_path(orig_slow, sizeof(orig_slow), ".orig_charge_limit");
            conf_path(orig_volt, sizeof(orig_volt), ".orig_volt_limit");
            if (file_exists(orig_slow)) apply_slow_charge_ma(0);
            if (file_exists(orig_volt)) apply_charge_volt_mv(0);

            if (g_paused || changed || is_charge_paused_owned()) {
                if (resume_all_charging() == 0) {
                    if (g_paused) { post_notify(0, "已物理拔线，恢复默认充电策略"); log_charge_event("RESUME", "unplugged"); }
                    g_paused = 0;
                    g_pause_cause[0] = '\0';
                }
            }
            if (!file_exists(orig_slow)) {
                char f1[PATH_MAX_LEN], f2[PATH_MAX_LEN];
                conf_path(f1, sizeof(f1), ".sleep_slow_owned");
                conf_path(f2, sizeof(f2), ".step_therm_level");
                unlink(f1); unlink(f2);
                write_active_slow_ma(0);
            }
            reset_pi("idle");
            write_daemon_state();

            char lbf[PATH_MAX_LEN];
            conf_path(lbf, sizeof(lbf), ".low_bat_refresh_owned");
            if (g_cfg.low_bat_guard == 1) {
                if (cap > 0 && cap <= 20 && !g_low_bat_active) {
                    if (file_exists(lbf)) {
                        char saved[16] = "";
                        if (read_str(lbf, saved, sizeof(saved)) == 0 && saved[0]) {
                            snprintf(g_saved_refresh, sizeof(g_saved_refresh), "%s", saved);
                        }
                        if (apply_refresh_raw("60") == 0) g_low_bat_active = 1;
                    } else {
                        snprintf(g_saved_refresh, sizeof(g_saved_refresh), "%s", g_cfg.refresh_mode);
                        if (apply_refresh_raw("60") == 0) {
                            char buf[32];
                            snprintf(buf, sizeof(buf), "%s\n", g_saved_refresh);
                            atomic_write_file(lbf, buf);
                            g_low_bat_active = 1;
                        }
                    }
                } else if (cap >= 25 && (g_low_bat_active || file_exists(lbf))) {
                    restore_low_bat_refresh(lbf);
                }
            } else if (g_low_bat_active || file_exists(lbf)) {
                restore_low_bat_refresh(lbf);
            }

            /* Ultra-low-power Netlink sleep with 300s safety heartbeat (prevents permanent miss if kernel drops uevent) */
            if (has_netlink && g_cfg.low_bat_guard == 0 && !is_charge_paused_owned() &&
                !file_exists(orig_slow) && !file_exists(orig_volt)) {
                return 300;
            }
            return is_screen_on() ? 20 : 60;
        }
        return 3;
    }

    /* Plugged in */
    g_cold_start = 0;
    g_unplug_streak = 0;
    char lbf[PATH_MAX_LEN];
    conf_path(lbf, sizeof(lbf), ".low_bat_refresh_owned");
    if (g_low_bat_active || file_exists(lbf)) {
        restore_low_bat_refresh(lbf);
    }

    /* Apply voltage_max if configured */
    if (g_cfg.charge_volt_mv >= 3900 && g_cfg.override_full != 1) {
        apply_charge_volt_mv(g_cfg.charge_volt_mv);
    } else {
        char ovf[PATH_MAX_LEN];
        conf_path(ovf, sizeof(ovf), ".orig_volt_limit");
        if (file_exists(ovf)) apply_charge_volt_mv(0);
    }

    /* Sync memory PAUSED bi-directionally with .chg_paused_owned */
    if (g_paused && !is_charge_paused_owned()) {
        g_paused = 0;
        g_pause_cause[0] = '\0';
        g_override_cnt = 0;
        g_override_warn = 0;
    } else if (!g_paused && is_charge_paused_owned()) {
        g_paused = 1;
        if (!g_pause_cause[0]) {
            if (g_cfg.bypass_force == 1) strcpy(g_pause_cause, "force");
            else if (g_cfg.charge_limit > 0) strcpy(g_pause_cause, "limit");
        }
    }

    /* Detect OEM fighting OUR OWN pause node(s) specifically */
    if (g_paused && is_charge_paused_owned()) {
        if (!are_owned_nodes_still_paused()) {
            g_override_cnt++;
            if (g_override_cnt == 3) {
                g_override_warn = 1;
                log_charge_event("OEM_FIGHT", "owned pause node overwritten 3x by system; yielding");
            }
        } else {
            g_override_cnt = 0;
            g_override_warn = 0;
        }
    }

    apply_smart_slow_c(cap, temp);

    /* Emergency low-battery <= 15% redline */
    if (cap > 0 && cap <= 15) {
        if (g_cfg.thermal_guard == 1 && temp >= 430) {
            const char *be = resolve_charge_backend(g_cfg.charge_backend, false);
            if (pause_charging_with(be) == 0 && is_charge_paused_owned()) {
                if (!g_paused) post_notify(1, "电池达到 43℃ 紧急温控暂停");
                g_paused = 1; strcpy(g_pause_cause, "thermal");
            }
        } else {
            if (g_cfg.bypass_force == 1 && atomic_set_conf_key("BYPASS_FORCE", "0") == 0) g_cfg.bypass_force = 0;
            if (g_paused || is_charge_paused_owned()) {
                if (resume_all_charging() == 0) {
                    char msg[128];
                    snprintf(msg, sizeof(msg), "电量仅 %d%%，触发防关机红线已放行充电", cap);
                    post_notify(0, msg);
                    g_paused = 0; g_pause_cause[0] = '\0';
                }
            }
        }
        write_daemon_state();
        return 10;
    }

    if (g_cfg.bypass_force == 1) {
        if (g_override_cnt < 3) {
            const char *be = resolve_charge_backend(g_cfg.charge_backend, true);
            if (pause_charging_with(be) == 0 && is_charge_paused_owned()) {
                if (!g_paused) { post_notify(1, "手动停充保护已生效"); log_charge_event("PAUSE", "force"); }
                g_paused = 1; strcpy(g_pause_cause, "force");
            }
        }
        write_daemon_state();
        return 6;
    }

    if (g_cfg.override_full == 1) {
        if (g_cfg.thermal_guard == 1 && temp >= 430) {
            const char *be = resolve_charge_backend(g_cfg.charge_backend, false);
            if (pause_charging_with(be) == 0 && is_charge_paused_owned()) {
                if (!g_paused) post_notify(1, "电池达到 43℃ 紧急温控暂停");
                g_paused = 1; strcpy(g_pause_cause, "thermal");
            }
        } else if (g_paused || is_charge_paused_owned()) {
            if (resume_all_charging() == 0) {
                if (g_paused) post_notify(0, "临时充满放行中");
                g_paused = 0; g_pause_cause[0] = '\0';
            }
        }
        write_daemon_state();
        return 10;
    }

    int has_policy = (g_cfg.charge_limit > 0 || g_cfg.thermal_guard == 1 ||
                      g_cfg.thermal_bypass_temp > 0 || g_cfg.game_bypass == 1);
    int scr_on = is_screen_on();

    if (has_policy) {
        int need_pause = 0;
        bool for_bypass = false;
        const char *new_cause = "";
        char reason[128] = "";

        if (g_cfg.game_bypass == 1 && scr_on && is_game_foreground()) {
            need_pause = 1; for_bypass = true; new_cause = "game";
            snprintf(reason, sizeof(reason), "前台游戏 (%d%%)", cap);
        } else if (g_cfg.thermal_bypass_temp > 0 && temp >= g_cfg.thermal_bypass_temp * 10) {
            need_pause = 1; for_bypass = true; new_cause = "tb";
            snprintf(reason, sizeof(reason), "电池达到 %d℃ 高温保护", g_cfg.thermal_bypass_temp);
        } else if (g_cfg.thermal_guard == 1 && temp >= 420) {
            need_pause = 1; new_cause = "thermal";
            snprintf(reason, sizeof(reason), "电池 ≥ 42℃ 紧急高温");
        } else if (g_cfg.charge_limit > 0 && cap >= g_cfg.charge_limit) {
            need_pause = 1; new_cause = "limit";
            snprintf(reason, sizeof(reason), "已达 %d%% 充电上限", g_cfg.charge_limit);
        }

        if (need_pause) {
            if (g_override_cnt < 3) {
                const char *be = resolve_charge_backend(g_cfg.charge_backend, for_bypass);
                if (pause_charging_with(be) == 0 && is_charge_paused_owned()) {
                    if (!g_paused) { post_notify(1, reason); char evd[160]; int ta = temp < 0 ? -temp : temp; snprintf(evd, sizeof(evd), "%s (%s, %d%%, %s%d.%dC)", new_cause, be, cap, temp < 0 ? "-" : "", ta / 10, ta % 10); log_charge_event("PAUSE", evd); }
                    g_paused = 1;
                    snprintf(g_pause_cause, sizeof(g_pause_cause), "%s", new_cause);
                }
            }
        } else if (g_paused) {
            int can_resume = 1;
            if (strcmp(g_pause_cause, "limit") == 0) {
                if (g_cfg.charge_limit > 0 && cap > g_cfg.charge_limit - g_cfg.charge_resume_delta) can_resume = 0;
            } else if (strcmp(g_pause_cause, "thermal") == 0) {
                if (g_cfg.thermal_guard == 1 && temp > 390) can_resume = 0;
            } else if (strcmp(g_pause_cause, "tb") == 0) {
                if (g_cfg.thermal_bypass_temp > 0 && temp > (g_cfg.thermal_bypass_temp - 2) * 10) can_resume = 0;
            }
            if (can_resume) {
                if (resume_all_charging() == 0) {
                    post_notify(0, "保护条件已解除，恢复正常充电"); log_charge_event("RESUME", "policy cleared");
                    g_paused = 0; g_pause_cause[0] = '\0';
                }
            } else if (g_override_cnt < 3) {
                bool kp_byp = (strcmp(g_pause_cause, "tb") == 0);
                pause_charging_with(resolve_charge_backend(g_cfg.charge_backend, kp_byp));
            }
        }
    } else if (g_paused || is_charge_paused_owned()) {
        if (resume_all_charging() == 0) {
            g_paused = 0; g_pause_cause[0] = '\0';
        }
    }

    write_daemon_state();
    int eff_tgt = g_cfg.thermal_target_temp > 0 ? g_cfg.thermal_target_temp : (g_cfg.step_thermal_limit ? 38 : 0);
    if (eff_tgt > 0 && temp >= (eff_tgt - 2) * 10) return scr_on ? 2 : 5;
    if (g_cfg.game_bypass == 1 && scr_on) return 4;
    return scr_on ? 10 : 20;
}

/* ======================== Event Loop Setup ======================== */
static void set_timer_sec(int tfd, int sec) {
    struct itimerspec its;
    memset(&its, 0, sizeof(its));
    if (sec > 0) {
        its.it_value.tv_sec = sec;
        its.it_interval.tv_sec = 0;
    }
    timerfd_settime(tfd, 0, &its, NULL);
}

static int acquire_instance_lock(void) {
    char lp[PATH_MAX_LEN], pf[PATH_MAX_LEN];
    mkdir(g_conf_dir, 0755);
    conf_path(lp, sizeof(lp), ".chgd.lock");
    g_lock_fd = open(lp, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (g_lock_fd < 0) return -1;
    struct flock fl = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_start = 0, .l_len = 0 };
    if (fcntl(g_lock_fd, F_SETLK, &fl) < 0) {
        close(g_lock_fd);
        g_lock_fd = -1;
        return -1;
    }
    conf_path(pf, sizeof(pf), "daemon.pid");
    char ps[32];
    snprintf(ps, sizeof(ps), "%d\n", (int)getpid());
    atomic_write_file(pf, ps);
    return 0;
}

static int open_uevent_nl(void) {
    int fd = socket(PF_NETLINK, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, NETLINK_KOBJECT_UEVENT);
    if (fd < 0) return -1;
    int rcv = 256 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcv, sizeof(rcv));
    struct sockaddr_nl sa;
    memset(&sa, 0, sizeof(sa));
    sa.nl_family = AF_NETLINK;
    sa.nl_pid = 0;
    sa.nl_groups = 1; /* kernel uevents */
    if (bind(fd, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void print_usage(FILE *fp) {
    fprintf(fp,
            "Usage: utb_chgd [OPTIONS]\n"
            "  --version               Print version and exit\n"
            "  --help, -h              Show this help and exit\n"
            "  --fast-status           Print live telemetry JSON (via UDS or fallback)\n"
            "  --state-kv              Print daemon state KV line (via UDS or fallback)\n"
            "  --ping                  Ping running daemon UDS (exit 0 if alive)\n"
            "  --once                  Run one policy evaluation pass and exit\n"
            "  --conf-dir <dir>        Config directory\n"
            "  --toolbox <path>        Path to toolbox.sh\n"
            "  --sysfs-root <dir>      Override /sys root (testing)\n"
            "  --proc-root <dir>       Override /proc root (testing)\n"
            "  --cpuset-root <dir>     Override cpuset root (testing)\n");
}

int main(int argc, char **argv) {
    bool fast_status = false;
    bool state_kv = false;
    bool do_ping = false;
    bool run_once = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0) {
            printf("utb_chgd %s\n", UTB_VERSION);
            return 0;
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            print_usage(stdout);
            return 0;
        } else if (strcmp(argv[i], "--fast-status") == 0) {
            fast_status = true;
        } else if (strcmp(argv[i], "--state-kv") == 0) {
            state_kv = true;
        } else if (strcmp(argv[i], "--ping") == 0) {
            do_ping = true;
        } else if (strcmp(argv[i], "--once") == 0) {
            run_once = true;
        } else if (strcmp(argv[i], "--conf-dir") == 0) {
            if (i + 1 >= argc) { fprintf(stderr, "utb_chgd: --conf-dir requires a value\n"); return 2; }
            snprintf(g_conf_dir, sizeof(g_conf_dir), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--toolbox") == 0) {
            if (i + 1 >= argc) { fprintf(stderr, "utb_chgd: --toolbox requires a value\n"); return 2; }
            snprintf(g_toolbox, sizeof(g_toolbox), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--sysfs-root") == 0) {
            if (i + 1 >= argc) { fprintf(stderr, "utb_chgd: --sysfs-root requires a value\n"); return 2; }
            snprintf(g_sysfs, sizeof(g_sysfs), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--proc-root") == 0) {
            if (i + 1 >= argc) { fprintf(stderr, "utb_chgd: --proc-root requires a value\n"); return 2; }
            snprintf(g_procfs, sizeof(g_procfs), "%s", argv[++i]);
        } else if (strcmp(argv[i], "--cpuset-root") == 0) {
            if (i + 1 >= argc) { fprintf(stderr, "utb_chgd: --cpuset-root requires a value\n"); return 2; }
            snprintf(g_cpuset, sizeof(g_cpuset), "%s", argv[++i]);
        } else {
            fprintf(stderr, "utb_chgd: unknown option: %s\n", argv[i]);
            print_usage(stderr);
            return 2;
        }
    }

    signal(SIGPIPE, SIG_IGN);
    if (do_ping) {
        char resp[32];
        return (query_uds_daemon("PING\n", resp, sizeof(resp)) == 0 && strncmp(resp, "OK", 2) == 0) ? 0 : 1;
    }
    if (fast_status) return run_fast_status();
    if (state_kv) return run_state_kv();

    if (run_once) {
        evaluate_once(false);
        return 0;
    }

    if (acquire_instance_lock() != 0) {
        fprintf(stderr, "utb_chgd: already running or lock failed\n");
        return 1;
    }

    sigset_t mask;
    sigemptyset(&mask);
    sigaddset(&mask, SIGTERM);
    sigaddset(&mask, SIGINT);
    sigaddset(&mask, SIGHUP);
    sigaddset(&mask, SIGUSR1);
    sigprocmask(SIG_BLOCK, &mask, NULL);

    int sfd   = signalfd(-1, &mask, SFD_NONBLOCK | SFD_CLOEXEC);
#ifdef CLOCK_BOOTTIME
    int tfd   = timerfd_create(CLOCK_BOOTTIME, TFD_NONBLOCK | TFD_CLOEXEC);
    if (tfd < 0) tfd = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK | TFD_CLOEXEC);
#else
    int tfd   = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK | TFD_CLOEXEC);
#endif
    int nlfd  = open_uevent_nl();
    int inofd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    int udsfd = open_uds_server();
    int epfd  = epoll_create1(EPOLL_CLOEXEC);
    if (sfd < 0 || tfd < 0 || epfd < 0) {
        char pf_err[PATH_MAX_LEN];
        conf_path(pf_err, sizeof(pf_err), "daemon.pid");
        if ((int)read_num(pf_err) == (int)getpid()) unlink(pf_err);
        if (udsfd >= 0) close(udsfd);
        if (epfd >= 0) close(epfd);
        if (inofd >= 0) close(inofd);
        if (nlfd >= 0) close(nlfd);
        if (tfd >= 0) close(tfd);
        if (sfd >= 0) close(sfd);
        if (g_lock_fd >= 0) close(g_lock_fd);
        return 2;
    }

    if (udsfd >= 0) {
        g_uds_active = 1;
    }

    if (inofd >= 0) {
        inotify_add_watch(inofd, g_conf_dir, IN_CLOSE_WRITE | IN_MOVED_TO | IN_DELETE);
    }

    struct epoll_event ev = { .events = EPOLLIN };
    ev.data.fd = sfd; epoll_ctl(epfd, EPOLL_CTL_ADD, sfd, &ev);
    ev.data.fd = tfd; epoll_ctl(epfd, EPOLL_CTL_ADD, tfd, &ev);
    if (nlfd >= 0)  { ev.data.fd = nlfd;  epoll_ctl(epfd, EPOLL_CTL_ADD, nlfd, &ev); }
    if (inofd >= 0) { ev.data.fd = inofd; epoll_ctl(epfd, EPOLL_CTL_ADD, inofd, &ev); }
    if (udsfd >= 0) { ev.data.fd = udsfd; epoll_ctl(epfd, EPOLL_CTL_ADD, udsfd, &ev); }

    log_charge_event("START", nlfd >= 0
        ? (udsfd >= 0 ? "utb_chgd v2.0.0 (netlink+inotify+timerfd+uds)" : "utb_chgd v2.0.0 (netlink+inotify+timerfd)")
        : (udsfd >= 0 ? "utb_chgd v2.0.0 (timer+inotify+uds)" : "utb_chgd v2.0.0 (timer+inotify)"));
    /* Initial evaluation on start */
    int next_s = evaluate_once(nlfd >= 0);
    set_timer_sec(tfd, next_s);

    int running = 1;
    struct epoll_event events[8];
    char ubuf[4096];

    while (running) {
        int n = epoll_wait(epfd, events, 8, -1);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        bool need_eval = false;
        for (int i = 0; i < n; i++) {
            int fd = events[i].data.fd;
            if (fd == sfd) {
                struct signalfd_siginfo si;
                while (read(sfd, &si, sizeof(si)) == sizeof(si)) {
                    if (si.ssi_signo == SIGTERM || si.ssi_signo == SIGINT) {
                        running = 0;
                    } else {
                        need_eval = true; /* SIGHUP / SIGUSR1 */
                    }
                }
            } else if (fd == tfd) {
                uint64_t exp = 0;
                while (read(tfd, &exp, sizeof(exp)) == sizeof(exp)) {}
                need_eval = true;
            } else if (fd == nlfd) {
                for (;;) {
                    ssize_t r = recv(nlfd, ubuf, sizeof(ubuf) - 1, 0);
                    if (r <= 0) break;
                    ubuf[r] = '\0';
                    /* Match SUBSYSTEM=power_supply anywhere in NUL-separated uevent */
                    for (ssize_t off = 0; off < r; ) {
                        const char *kv = ubuf + off;
                        if (strcmp(kv, "SUBSYSTEM=power_supply") == 0) {
                            need_eval = true;
                            break;
                        }
                        off += (ssize_t)strlen(kv) + 1;
                    }
                }
            } else if (fd == inofd) {
                char ibuf[2048] __attribute__((aligned(__alignof__(struct inotify_event))));
                for (;;) {
                    ssize_t r = read(inofd, ibuf, sizeof(ibuf));
                    if (r <= 0) break;
                    ssize_t off = 0;
                    while (off + (ssize_t)sizeof(struct inotify_event) <= r) {
                        const struct inotify_event *ie = (const struct inotify_event *)(ibuf + off);
                        ssize_t ev_sz = (ssize_t)(sizeof(struct inotify_event) + ie->len);
                        if (ev_sz <= 0 || off + ev_sz > r) break;
                        if (ie->len > 0) {
                            if (strcmp(ie->name, "config.conf") == 0 ||
                                strcmp(ie->name, "custom_nodes.conf") == 0 ||
                                strcmp(ie->name, "game_pkgs.list") == 0) {
                                need_eval = true;
                            }
                        }
                        off += ev_sz;
                    }
                }
            } else if (fd == udsfd) {
                handle_uds_clients(udsfd, &need_eval);
            }
        }
        if (running && need_eval) {
            next_s = evaluate_once(nlfd >= 0);
            set_timer_sec(tfd, next_s);
        }
    }

    char pf[PATH_MAX_LEN];
    conf_path(pf, sizeof(pf), "daemon.pid");
    if ((int)read_num(pf) == (int)getpid()) unlink(pf);

    if (udsfd >= 0) close(udsfd);
    if (epfd >= 0) close(epfd);
    if (inofd >= 0) close(inofd);
    if (nlfd >= 0) close(nlfd);
    if (tfd >= 0) close(tfd);
    if (sfd >= 0) close(sfd);
    if (g_lock_fd >= 0) close(g_lock_fd);
    return 0;
}
