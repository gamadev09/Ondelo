/*
 * Ondelo PS3 Receiver — Native PSL1GHT Homebrew
 *
 * Pure OLED (#000000) 720p receiver for PlayStation 3 (HEN / CFW).
 * Speaks Ondelo's existing LAN TV bridge (:8767/remote/poll?name=PS3)
 * with zero changes required to Ondelo Android or Desktop.
 *
 * Controls (DualShock 3):
 *   Cross (X)       : Play / Pause
 *   Right / R2      : Next track
 *   Left / L2       : Previous track
 *   R1 / L1         : Cycle lyrics zoom (90%, 100%, 125%, 150%, 200%)
 *   Triangle        : Force LAN rescan
 */

#include <stdio.h>
#include <stdlib.h>
#include <malloc.h>
#include <string.h>
#include <stdint.h>
#include <stdarg.h>
#include <unistd.h>
#include <math.h>
#include <errno.h>
#include <fcntl.h>

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <net/net.h>
#include <net/poll.h>
#include <net/netctl.h>

#include <sys/thread.h>
#include <sys/mutex.h>
#include <sys/process.h>
#include <sys/systime.h>
#include <sysmodule/sysmodule.h>
#include <sysutil/sysutil.h>
#include <sysutil/video.h>

#include <rsx/rsx.h>
#include <rsx/gcm_sys.h>
#include <io/pad.h>
#include <audio/audio.h>

SYS_PROCESS_PARAM(1001, 0x100000);

#define SCREEN_W        1280
#define SCREEN_H        720
#define BRIDGE_PORT     8767
#define RECEIVER_NAME   "PS3"
#define MAX_LYRICS      256
#define MAX_LINE_LEN    128
#define MAX_HOSTS       8

/* ── Minimal 8x8 ASCII bitmap font (32..126) ─────────────────────────────── */
#include "font8x8.h"

/* ── Shared Receiver State ───────────────────────────────────────────────── */
typedef struct {
    int64_t time_ms;
    char text[MAX_LINE_LEN];
} LyricLine;

typedef struct {
    char ip[32];
    char name[64];
    int online;
} HostEntry;

static sys_mutex_t g_mutex;
static volatile int g_running = 1;
static volatile int g_rescan_req = 0;

static int g_playing_mode = 0;
static char g_active_host[32] = "";
static char g_stream_url[512] = "";
static volatile int g_stream_gen = 0;

static char g_title[128] = "";
static char g_artist[128] = "";
static int64_t g_duration_ms = 0;
static int64_t g_sync_pos_ms = 0;
static double g_sync_stream_sec = 0.0;
static int64_t g_sync_wall_ms = 0;
static int g_is_playing = 0;
static float g_volume = 1.0f;

static LyricLine g_lyrics[MAX_LYRICS];
static int g_lyrics_count = 0;

static HostEntry g_hosts[MAX_HOSTS];
static int g_host_count = 0;
static char g_status_msg[160] = "Scanning local network for Ondelo...";

static const float ZOOM_STOPS[5] = { 0.90f, 1.00f, 1.25f, 1.50f, 2.00f };
static int g_zoom_idx = 1; /* 100% */

/* Audio stream position in seconds */
static volatile double g_audio_stream_sec = 0.0;

static int64_t now_ms(void) {
    u64 sec = 0, nsec = 0;
    sysGetCurrentTime(&sec, &nsec);
    return (int64_t)(sec * 1000ULL + nsec / 1000000ULL);
}

/* ── Minimal JSON Helpers ────────────────────────────────────────────────── */
static int json_get_string(const char *json, const char *key, char *out, size_t out_sz) {
    char pat[96];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == ':') p++;
    if (*p != '"') return 0;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i + 1 < out_sz) {
        if (*p == '\\' && p[1]) {
            p++;
            if (*p == 'n') out[i++] = ' ';
            else if (*p == 't') out[i++] = ' ';
            else if (*p == '"' || *p == '\\' || *p == '/') out[i++] = *p;
            else if (*p == 'u' && p[1] && p[2] && p[3] && p[4]) {
                p += 4;
                out[i++] = '?';
            } else {
                out[i++] = *p;
            }
            p++;
        } else {
            unsigned char c = (unsigned char)*p++;
            out[i++] = (c >= 32 && c < 127) ? (char)c : ' ';
        }
    }
    out[i] = '\0';
    return 1;
}

static int json_get_double(const char *json, const char *key, double *out) {
    char pat[96];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == ':') p++;
    if (*p == '-' || (*p >= '0' && *p <= '9')) {
        *out = strtod(p, NULL);
        return 1;
    }
    return 0;
}

static int json_get_bool(const char *json, const char *key, int *out) {
    char pat[96];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return 0;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == ':') p++;
    if (strncmp(p, "true", 4) == 0) { *out = 1; return 1; }
    if (strncmp(p, "false", 5) == 0) { *out = 0; return 1; }
    return 0;
}

/* ── Minimal HTTP Client over PS3 Native libnet Sockets ──────────────────── */
static void set_nonblock(int fd, int enable) {
    int val = enable ? 1 : 0;
#ifdef SO_NBIO
    netSetSockOpt(fd, SOL_SOCKET, SO_NBIO, &val, sizeof(val));
#else
    netSetSockOpt(fd, SOL_SOCKET, 0x1200, &val, sizeof(val));
#endif
}

static int tcp_connect_timeout(const char *ip, int port, int timeout_ms) {
    int fd = netSocket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    set_nonblock(fd, 1);

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = inet_addr(ip);

    int rc = netConnect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (rc < 0) {
        struct pollfd pfd;
        pfd.fd = fd;
        pfd.events = POLLOUT;
        pfd.revents = 0;
        if (netPoll(&pfd, 1, timeout_ms) <= 0 || !(pfd.revents & POLLOUT) || (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) {
            netClose(fd);
            return -1;
        }
        int err = 0;
        socklen_t elen = sizeof(err);
        if (netGetSockOpt(fd, SOL_SOCKET, SO_ERROR, &err, &elen) < 0 || err != 0) {
            netClose(fd);
            return -1;
        }
    }

    set_nonblock(fd, 0);
    struct timeval tv;
    tv.tv_sec = timeout_ms / 1000;
    tv.tv_usec = (timeout_ms % 1000) * 1000;
    netSetSockOpt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    netSetSockOpt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    return fd;
}

static int http_request(const char *ip, int port, const char *method, const char *path,
                        const char *body, char *resp_buf, size_t resp_sz, int timeout_ms) {
    int fd = tcp_connect_timeout(ip, port, timeout_ms);
    if (fd < 0) return -1;

    char req[1024];
    int req_len;
    if (body && body[0]) {
        req_len = snprintf(req, sizeof(req),
            "%s %s HTTP/1.1\r\n"
            "Host: %s:%d\r\n"
            "Content-Type: application/json\r\n"
            "Content-Length: %u\r\n"
            "Connection: close\r\n\r\n%s",
            method, path, ip, port, (unsigned)strlen(body), body);
    } else {
        req_len = snprintf(req, sizeof(req),
            "%s %s HTTP/1.1\r\n"
            "Host: %s:%d\r\n"
            "Connection: close\r\n\r\n",
            method, path, ip, port);
    }

    if (netSend(fd, req, req_len, 0) <= 0) {
        netClose(fd);
        return -1;
    }

    size_t total = 0;
    while (total + 1 < resp_sz) {
        ssize_t n = netRecv(fd, resp_buf + total, resp_sz - 1 - total, 0);
        if (n <= 0) break;
        total += (size_t)n;
    }
    resp_buf[total] = '\0';
    netClose(fd);

    char *body_start = strstr(resp_buf, "\r\n\r\n");
    if (!body_start) return -1;
    int status = 0;
    sscanf(resp_buf, "HTTP/%*d.%*d %d", &status);
    body_start += 4;
    size_t body_len = strlen(body_start);
    memmove(resp_buf, body_start, body_len + 1);
    return status;
}

static void send_remote_action(const char *action) {
    char host[32];
    sysMutexLock(g_mutex, 0);
    strncpy(host, g_active_host, sizeof(host) - 1);
    host[sizeof(host) - 1] = '\0';
    sysMutexUnlock(g_mutex);
    if (!host[0]) return;

    char body[128];
    char resp[256];
    snprintf(body, sizeof(body), "{\"action\":\"%s\"}", action);
    http_request(host, BRIDGE_PORT, "POST", "/remote/command", body, resp, sizeof(resp), 2000);
}

/* ── Parse Incoming Bridge Commands ──────────────────────────────────────── */
static void parse_lyrics_array(const char *cmd_json) {
    const char *p = strstr(cmd_json, "\"lines\"");
    if (!p) return;
    p = strchr(p, '[');
    if (!p) return;
    p++;

    int count = 0;
    while (*p && *p != ']' && count < MAX_LYRICS) {
        const char *obj = strchr(p, '{');
        if (!obj) break;
        /* Match balanced braces so nested "words":[{...}] don't cut off the line */
        int depth = 0;
        int in_str = 0;
        const char *q = obj;
        while (*q) {
            if (*q == '"' && (q == obj || q[-1] != '\\')) in_str = !in_str;
            else if (!in_str) {
                if (*q == '{') depth++;
                else if (*q == '}') {
                    depth--;
                    if (depth == 0) break;
                }
            }
            q++;
        }
        if (depth != 0) break;
        const char *end = q;

        size_t len = (size_t)(end - obj + 1);
        char *slice = (char *)malloc(len + 1);
        if (!slice) break;
        memcpy(slice, obj, len);
        slice[len] = '\0';

        double t = 0;
        char txt[MAX_LINE_LEN] = "";
        json_get_double(slice, "timeMs", &t);
        /* Find top-level "text" (after "timeMs" or before "words") */
        const char *words_pos = strstr(slice, "\"words\"");
        if (words_pos) {
            /* Temporarily check before "words" first so we don't grab a word's text */
            char saved = *words_pos;
            *(char *)words_pos = '\0';
            json_get_string(slice, "text", txt, sizeof(txt));
            *(char *)words_pos = saved;
        }
        if (!txt[0]) json_get_string(slice, "text", txt, sizeof(txt));
        free(slice);

        if (txt[0]) {
            g_lyrics[count].time_ms = (int64_t)t;
            strncpy(g_lyrics[count].text, txt, MAX_LINE_LEN - 1);
            g_lyrics[count].text[MAX_LINE_LEN - 1] = '\0';
            count++;
        }
        p = end + 1;
    }
    g_lyrics_count = count;
}

static void handle_command_object(const char *obj, const char *host) {
    char action[64] = "";
    if (!json_get_string(obj, "action", action, sizeof(action))) return;

    if (strcmp(action, "receiver_start") == 0) {
        char url[512] = "";
        if (!json_get_string(obj, "streamUrl", url, sizeof(url))) return;
        char title[128] = "", artist[128] = "";
        double dur = 0, vol = -1;
        json_get_string(obj, "title", title, sizeof(title));
        json_get_string(obj, "artist", artist, sizeof(artist));
        json_get_double(obj, "durationMs", &dur);
        json_get_double(obj, "volume", &vol);

        sysMutexLock(g_mutex, 0);
        strncpy(g_active_host, host, sizeof(g_active_host) - 1);
        strncpy(g_stream_url, url, sizeof(g_stream_url) - 1);
        strncpy(g_title, title, sizeof(g_title) - 1);
        strncpy(g_artist, artist, sizeof(g_artist) - 1);
        g_duration_ms = (int64_t)dur;
        if (vol >= 0.0 && vol <= 1.0) g_volume = (float)vol;
        g_sync_pos_ms = 0;
        g_sync_stream_sec = 0.0;
        g_sync_wall_ms = now_ms();
        g_is_playing = 1;
        g_lyrics_count = 0;
        g_playing_mode = 1;
        g_stream_gen++;
        sysMutexUnlock(g_mutex);
        return;
    }

    sysMutexLock(g_mutex, 0);
    int is_active = (strcmp(host, g_active_host) == 0);
    if (!is_active) {
        sysMutexUnlock(g_mutex);
        return;
    }

    if (strcmp(action, "track") == 0) {
        char title[128] = "", artist[128] = "";
        double dur = 0;
        if (json_get_string(obj, "title", title, sizeof(title)))
            strncpy(g_title, title, sizeof(g_title) - 1);
        if (json_get_string(obj, "artist", artist, sizeof(artist)))
            strncpy(g_artist, artist, sizeof(g_artist) - 1);
        if (json_get_double(obj, "durationMs", &dur))
            g_duration_ms = (int64_t)dur;
        g_lyrics_count = 0;
    } else if (strcmp(action, "sync") == 0) {
        double pos = 0, dur = 0, ssec = 0;
        int playing = g_is_playing;
        if (json_get_double(obj, "positionMs", &pos)) g_sync_pos_ms = (int64_t)pos;
        if (json_get_double(obj, "durationMs", &dur) && dur > 0) g_duration_ms = (int64_t)dur;
        if (json_get_double(obj, "streamSec", &ssec)) g_sync_stream_sec = ssec;
        if (json_get_bool(obj, "playing", &playing)) g_is_playing = playing;
        g_sync_wall_ms = now_ms();
    } else if (strcmp(action, "volume") == 0) {
        double lvl = 1.0;
        if (json_get_double(obj, "level", &lvl)) {
            if (lvl < 0.0) lvl = 0.0;
            if (lvl > 1.0) lvl = 1.0;
            g_volume = (float)lvl;
        }
    } else if (strcmp(action, "lyrics_sub") == 0) {
        parse_lyrics_array(obj);
    } else if (strcmp(action, "receiver_stop") == 0) {
        g_playing_mode = 0;
        g_stream_url[0] = '\0';
        g_active_host[0] = '\0';
        g_is_playing = 0;
        g_stream_gen++;
    }
    sysMutexUnlock(g_mutex);
}

static void dispatch_poll_response(const char *json, const char *host) {
    const char *p = strstr(json, "\"commands\"");
    if (!p) return;
    p = strchr(p, '[');
    if (!p) return;
    p++;

    while (*p) {
        while (*p && *p != '{' && *p != ']') p++;
        if (*p != '{') break;
        const char *start = p;
        int depth = 0;
        int in_str = 0;
        while (*p) {
            if (*p == '"' && (p == start || p[-1] != '\\')) in_str = !in_str;
            else if (!in_str) {
                if (*p == '{') depth++;
                else if (*p == '}') {
                    depth--;
                    if (depth == 0) { p++; break; }
                }
            }
            p++;
        }
        size_t len = (size_t)(p - start);
        char *cmd_copy = (char *)malloc(len + 1);
        if (cmd_copy) {
            memcpy(cmd_copy, start, len);
            cmd_copy[len] = '\0';
            handle_command_object(cmd_copy, host);
            free(cmd_copy);
        }
    }
}

/* ── Audio Streaming Thread (PS3 libaudio 48kHz stereo float) ────────────── */
static void audio_thread(void *arg) {
    (void)arg;
    audioInit();
    audioPortParam params;
    memset(&params, 0, sizeof(params));
    params.numChannels = AUDIO_PORT_2CH;
    params.numBlocks = AUDIO_BLOCK_8;
    params.attrib = 0;
    params.level = 1.0f;

    u32 port_num = 0;
    audioPortConfig config;
    if (audioPortOpen(&params, &port_num) != 0) {
        sysThreadExit(0);
        return;
    }
    audioGetPortConfig(port_num, &config);
    audioPortStart(port_num);

    float *ring = (float *)(uintptr_t)config.audioDataStart;
    u64 *read_idx_ptr = (u64 *)(uintptr_t)config.readIndex;
    u32 write_block = 0;
    int active_gen = 0;
    int fd = -1;
    uint64_t total_samples = 0;
    uint32_t sample_rate = 48000;

    static int16_t pcm_in[AUDIO_BLOCK_SAMPLES * 2];

    while (g_running) {
        int want_gen = g_stream_gen;
        if (want_gen != active_gen) {
            if (fd >= 0) { netClose(fd); fd = -1; }
            active_gen = want_gen;
            total_samples = 0;
            g_audio_stream_sec = 0.0;

            char url[512];
            sysMutexLock(g_mutex, 0);
            strncpy(url, g_stream_url, sizeof(url) - 1);
            url[sizeof(url) - 1] = '\0';
            sysMutexUnlock(g_mutex);

            if (strncmp(url, "http://", 7) == 0) {
                char host[64] = "";
                int port = 80;
                const char *slash = strchr(url + 7, '/');
                const char *path = slash ? slash : "/";
                size_t hlen = slash ? (size_t)(slash - (url + 7)) : strlen(url + 7);
                if (hlen >= sizeof(host)) hlen = sizeof(host) - 1;
                memcpy(host, url + 7, hlen);
                host[hlen] = '\0';
                char *colon = strchr(host, ':');
                if (colon) {
                    *colon = '\0';
                    port = atoi(colon + 1);
                }

                fd = tcp_connect_timeout(host, port, 4000);
                if (fd >= 0) {
                    char req[512];
                    int rlen = snprintf(req, sizeof(req),
                        "GET %s HTTP/1.1\r\nHost: %s:%d\r\nConnection: close\r\n\r\n",
                        path, host, port);
                    netSend(fd, req, rlen, 0);

                    /* Skip HTTP headers */
                    char hdr[1024];
                    size_t hpos = 0;
                    int found = 0;
                    while (hpos + 1 < sizeof(hdr)) {
                        ssize_t n = netRecv(fd, hdr + hpos, 1, 0);
                        if (n <= 0) break;
                        hpos++;
                        if (hpos >= 4 &&
                            hdr[hpos - 4] == '\r' && hdr[hpos - 3] == '\n' &&
                            hdr[hpos - 2] == '\r' && hdr[hpos - 1] == '\n') {
                            found = 1;
                            break;
                        }
                    }
                    if (found) {
                        /* Skip 44-byte WAV header and read sample rate */
                        unsigned char wav[44];
                        size_t got = 0;
                        while (got < 44) {
                            ssize_t n = netRecv(fd, wav + got, 44 - got, 0);
                            if (n <= 0) break;
                            got += (size_t)n;
                        }
                        if (got == 44 && wav[0] == 'R' && wav[1] == 'I') {
                            uint32_t sr = (uint32_t)wav[24] | ((uint32_t)wav[25] << 8) |
                                          ((uint32_t)wav[26] << 16) | ((uint32_t)wav[27] << 24);
                            if (sr >= 22050 && sr <= 96000) sample_rate = sr;
                        }
                    } else {
                        netClose(fd);
                        fd = -1;
                    }
                }
            }
        }

        if (fd < 0) {
            usleep(20000);
            continue;
        }

        /* Read one hardware block (256 stereo frames = 1024 bytes) */
        size_t need = sizeof(pcm_in);
        size_t got = 0;
        while (got < need && g_running && g_stream_gen == active_gen) {
            ssize_t n = netRecv(fd, ((char *)pcm_in) + got, need - got, 0);
            if (n <= 0) {
                netClose(fd);
                fd = -1;
                break;
            }
            got += (size_t)n;
        }
        if (fd < 0 || got < need) continue;

        /* Wait until write_block is free */
        while (g_running && g_stream_gen == active_gen) {
            u32 read_block = (u32)(*read_idx_ptr);
            u32 next_block = (write_block + 1) % AUDIO_BLOCK_8;
            if (next_block != read_block) break;
            usleep(2000);
        }

        float *dst = ring + (write_block * AUDIO_BLOCK_SAMPLES * 2);
        float vol = g_volume;
        for (int i = 0; i < AUDIO_BLOCK_SAMPLES * 2; i++) {
            /* Little-endian signed 16-bit PCM -> PS3 big-endian float */
            unsigned char *b = (unsigned char *)&pcm_in[i];
            int16_t s = (int16_t)((uint16_t)b[0] | ((uint16_t)b[1] << 8));
            dst[i] = ((float)s / 32768.0f) * vol;
        }
        write_block = (write_block + 1) % AUDIO_BLOCK_8;
        total_samples += AUDIO_BLOCK_SAMPLES;
        g_audio_stream_sec = (double)total_samples / (double)sample_rate;
    }

    if (fd >= 0) netClose(fd);
    audioPortStop(port_num);
    audioPortClose(port_num);
    audioQuit();
    sysThreadExit(0);
}

/* ── LAN Discovery & Long-Poll Thread ────────────────────────────────────── */
static void detect_lan_prefix(char *prefix, size_t sz) {
    strncpy(prefix, "192.168.1", sz - 1);
    prefix[sz - 1] = '\0';

    /* 1) Try netCtlGetInfo (real PS3) */
    union net_ctl_info info;
    memset(&info, 0, sizeof(info));
    if (netCtlGetInfo(NET_CTL_INFO_IP_ADDRESS, &info) == 0 &&
        info.ip_address[0] &&
        strcmp(info.ip_address, "0.0.0.0") != 0 &&
        strncmp(info.ip_address, "127.", 4) != 0) {
        strncpy(prefix, info.ip_address, sz - 1);
        prefix[sz - 1] = '\0';
        char *dot = strrchr(prefix, '.');
        if (dot) *dot = '\0';
        return;
    }

    /* 2) Fallback: UDP route probe (works on RPCS3 + real PS3) */
    int ufd = netSocket(AF_INET, SOCK_DGRAM, 0);
    if (ufd >= 0) {
        struct sockaddr_in dst, local;
        memset(&dst, 0, sizeof(dst));
        dst.sin_family = AF_INET;
        dst.sin_port = htons(53);
        dst.sin_addr.s_addr = inet_addr("8.8.8.8");
        if (netConnect(ufd, (struct sockaddr *)&dst, sizeof(dst)) == 0) {
            socklen_t llen = sizeof(local);
            if (netGetSockName(ufd, (struct sockaddr *)&local, &llen) == 0) {
                const char *ip = inet_ntoa(local.sin_addr);
                if (ip && strcmp(ip, "0.0.0.0") != 0 && strncmp(ip, "127.", 4) != 0) {
                    strncpy(prefix, ip, sz - 1);
                    prefix[sz - 1] = '\0';
                    char *dot = strrchr(prefix, '.');
                    if (dot) *dot = '\0';
                }
            }
        }
        netClose(ufd);
    }
}

static void register_ondelo_host(const char *ip) {
    char resp[512];
    int st = http_request(ip, BRIDGE_PORT, "GET", "/status", NULL, resp, sizeof(resp), 800);
    if (st != 200 || !strstr(resp, "\"ok\":true")) return;

    char dname[64] = "Ondelo";
    json_get_string(resp, "deviceName", dname, sizeof(dname));

    sysMutexLock(g_mutex, 0);
    int exists = 0;
    for (int h = 0; h < g_host_count; h++) {
        if (strcmp(g_hosts[h].ip, ip) == 0) {
            g_hosts[h].online = 1;
            strncpy(g_hosts[h].name, dname, sizeof(g_hosts[h].name) - 1);
            exists = 1;
            break;
        }
    }
    if (!exists && g_host_count < MAX_HOSTS) {
        strncpy(g_hosts[g_host_count].ip, ip, sizeof(g_hosts[g_host_count].ip) - 1);
        strncpy(g_hosts[g_host_count].name, dname, sizeof(g_hosts[g_host_count].name) - 1);
        g_hosts[g_host_count].online = 1;
        g_host_count++;
    }
    snprintf(g_status_msg, sizeof(g_status_msg),
        "Ready as \"%s\" - Connected to %s (%s)", RECEIVER_NAME, dname, ip);
    sysMutexUnlock(g_mutex);
}

static void scan_subnet_fast(const char *prefix) {
    /* Also check localhost (handy when running RPCS3 + Ondelo Desktop on same PC) */
    register_ondelo_host("127.0.0.1");

    const int BATCH = 32;
    for (int base = 1; base <= 254 && g_running; base += BATCH) {
        struct pollfd pfds[32];
        char ips[32][32];
        int n = 0;

        for (int k = 0; k < BATCH && (base + k) <= 254; k++) {
            snprintf(ips[n], sizeof(ips[n]), "%s.%d", prefix, base + k);
            int fd = netSocket(AF_INET, SOCK_STREAM, 0);
            if (fd < 0) continue;
            set_nonblock(fd, 1);

            struct sockaddr_in addr;
            memset(&addr, 0, sizeof(addr));
            addr.sin_family = AF_INET;
            addr.sin_port = htons(BRIDGE_PORT);
            addr.sin_addr.s_addr = inet_addr(ips[n]);

            netConnect(fd, (struct sockaddr *)&addr, sizeof(addr));
            pfds[n].fd = fd;
            pfds[n].events = POLLOUT;
            pfds[n].revents = 0;
            n++;
        }

        if (n > 0) {
            int ready = netPoll(pfds, n, 600);
            for (int i = 0; i < n; i++) {
                int open_ok = 0;
                if (ready > 0 && (pfds[i].revents & POLLOUT) &&
                    !(pfds[i].revents & (POLLERR | POLLHUP | POLLNVAL))) {
                    int err = 0;
                    socklen_t elen = sizeof(err);
                    if (netGetSockOpt(pfds[i].fd, SOL_SOCKET, SO_ERROR, &err, &elen) == 0 && err == 0) {
                        open_ok = 1;
                    }
                }
                netClose(pfds[i].fd);
                if (open_ok) {
                    register_ondelo_host(ips[i]);
                }
            }
        }
    }
}

static void network_thread(void *arg) {
    (void)arg;
    char prefix[32];
    detect_lan_prefix(prefix, sizeof(prefix));

    static char poll_buf[65536];
    int64_t last_scan_ms = 0;

    while (g_running) {
        int64_t now = now_ms();
        int has_hosts = 0;
        sysMutexLock(g_mutex, 0);
        has_hosts = (g_host_count > 0);
        sysMutexUnlock(g_mutex);

        if (g_rescan_req || !has_hosts || (now - last_scan_ms > 20000 && !g_playing_mode)) {
            g_rescan_req = 0;
            last_scan_ms = now;
            detect_lan_prefix(prefix, sizeof(prefix));
            sysMutexLock(g_mutex, 0);
            if (g_host_count == 0) {
                snprintf(g_status_msg, sizeof(g_status_msg),
                    "Scanning %s.1-254 for Ondelo...", prefix);
            }
            sysMutexUnlock(g_mutex);

            scan_subnet_fast(prefix);
        }

        /* Poll discovered hosts */
        int count = 0;
        HostEntry snap[MAX_HOSTS];
        sysMutexLock(g_mutex, 0);
        count = g_host_count;
        memcpy(snap, g_hosts, sizeof(HostEntry) * count);
        sysMutexUnlock(g_mutex);

        if (count == 0) {
            usleep(500000);
            continue;
        }

        for (int h = 0; h < count && g_running; h++) {
            char path[128];
            snprintf(path, sizeof(path), "/remote/poll?name=%s", RECEIVER_NAME);
            int timeout = (count == 1) ? 16000 : 4000;
            int st = http_request(snap[h].ip, BRIDGE_PORT, "GET", path, NULL, poll_buf, sizeof(poll_buf), timeout);
            if (st == 200) {
                dispatch_poll_response(poll_buf, snap[h].ip);
            }
        }
    }

    sysThreadExit(0);
}

/* ── Software 720p Pure OLED Renderer ────────────────────────────────────── */
static void put_px(uint32_t *fb, int x, int y, uint32_t col) {
    if (x >= 0 && x < SCREEN_W && y >= 0 && y < SCREEN_H) {
        fb[y * SCREEN_W + x] = col;
    }
}

static void fill_rect(uint32_t *fb, int x, int y, int w, int h, uint32_t col) {
    int x0 = x < 0 ? 0 : x;
    int y0 = y < 0 ? 0 : y;
    int x1 = x + w > SCREEN_W ? SCREEN_W : x + w;
    int y1 = y + h > SCREEN_H ? SCREEN_H : y + h;
    for (int py = y0; py < y1; py++) {
        uint32_t *row = fb + py * SCREEN_W;
        for (int px = x0; px < x1; px++) row[px] = col;
    }
}

static void draw_char(uint32_t *fb, int x, int y, char c, int scale, uint32_t col) {
    if (c < 32 || c > 126) c = ' ';
    const uint8_t *glyph = FONT8X8[(int)c - 32];
    for (int row = 0; row < 8; row++) {
        uint8_t bits = glyph[row];
        for (int bit = 0; bit < 8; bit++) {
            if (bits & (1 << bit)) {
                fill_rect(fb, x + bit * scale, y + row * scale, scale, scale, col);
            }
        }
    }
}

static void draw_text(uint32_t *fb, int x, int y, const char *s, int scale, uint32_t col, int max_w) {
    int cx = x;
    int step = 8 * scale;
    while (*s) {
        if (max_w > 0 && cx + step > x + max_w) break;
        draw_char(fb, cx, y, *s++, scale, col);
        cx += step;
    }
}

static void draw_text_centered(uint32_t *fb, int y, const char *s, int scale, uint32_t col) {
    int w = (int)strlen(s) * 8 * scale;
    draw_text(fb, (SCREEN_W - w) / 2, y, s, scale, col, 0);
}

/* Ondelo Split-Circle Wave mark */
static void draw_ondelo_logo(uint32_t *fb, int cx, int cy, int r_outer, uint32_t col) {
    int r_outer_in = (int)(r_outer * 0.77f);
    int r_inner = (int)(r_outer * 0.55f);
    int r_inner_in = (int)(r_outer * 0.33f);
    for (int dy = -r_outer; dy <= r_outer; dy++) {
        for (int dx = -r_outer; dx <= r_outer; dx++) {
            int d2 = dx * dx + dy * dy;
            int hit = 0;
            if (d2 <= r_outer * r_outer && d2 >= r_outer_in * r_outer_in) {
                if ((dx <= 0 && dy <= 0) || (dx >= 0 && dy >= 0)) hit = 1;
            } else if (d2 <= r_inner * r_inner && d2 >= r_inner_in * r_inner_in) {
                if ((dx >= 0 && dy <= 0) || (dx <= 0 && dy >= 0)) hit = 1;
            }
            if (hit) put_px(fb, cx + dx, cy + dy, col);
        }
    }
}

static void format_ms(int64_t ms, char *out, size_t sz) {
    if (ms < 0) ms = 0;
    int total = (int)(ms / 1000);
    snprintf(out, sz, "%d:%02d", total / 60, total % 60);
}

static void render_frame(uint32_t *fb) {
    /* Pure OLED black */
    memset(fb, 0, SCREEN_W * SCREEN_H * sizeof(uint32_t));

    sysMutexLock(g_mutex, 0);
    int playing_mode = g_playing_mode;
    char title[128], artist[128], status[160];
    strncpy(title, g_title, sizeof(title));
    strncpy(artist, g_artist, sizeof(artist));
    strncpy(status, g_status_msg, sizeof(status));
    int64_t dur = g_duration_ms;
    int64_t pos = g_sync_pos_ms;
    if (g_is_playing) {
        double asec = g_audio_stream_sec;
        if (asec > 0.0 && g_sync_stream_sec > 0.0) {
            pos = g_sync_pos_ms + (int64_t)((asec - g_sync_stream_sec) * 1000.0);
        } else {
            pos = g_sync_pos_ms + (now_ms() - g_sync_wall_ms);
        }
    }
    int lcount = g_lyrics_count;
    static LyricLine lcopy[MAX_LYRICS];
    if (lcount > 0) memcpy(lcopy, g_lyrics, sizeof(LyricLine) * lcount);
    float zoom = ZOOM_STOPS[g_zoom_idx];
    sysMutexUnlock(g_mutex);

    if (!playing_mode) {
        draw_ondelo_logo(fb, SCREEN_W / 2, 200, 68, 0x00FFFFFF);
        draw_text_centered(fb, 305, "ONDELO", 5, 0x00FFFFFF);
        draw_text_centered(fb, 365, "PS3 RECEIVER  -  PURE OLED", 2, 0x009AA0AA);
        fill_rect(fb, 260, 425, 760, 52, 0x00141518);
        draw_text_centered(fb, 443, status, 2, 0x00E0E4EC);
        draw_text_centered(fb, 530, "OPEN ONDELO ON PHONE OR DESKTOP -> CAST -> PS3", 2, 0x007E8490);
        char zbuf[64];
        snprintf(zbuf, sizeof(zbuf), "LYRICS ZOOM: %d%% (L1/R1)   |   TRIANGLE: RESCAN", (int)(zoom * 100.0f + 0.5f));
        draw_text_centered(fb, 610, zbuf, 2, 0x00555B66);
        return;
    }

    /* Now Playing — Left: Brand + Track + Progress, Right: Synced Lyrics */
    draw_ondelo_logo(fb, 110, 120, 42, 0x00FFFFFF);
    draw_text(fb, 175, 102, "ONDELO", 3, 0x00FFFFFF, 300);
    draw_text(fb, 175, 134, "PS3 RECEIVER", 2, 0x007E8490, 300);

    draw_text(fb, 70, 260, title[0] ? title : "Playing...", 3, 0x00FFFFFF, 440);
    draw_text(fb, 70, 304, artist, 2, 0x009AA0AA, 440);

    /* Progress bar */
    fill_rect(fb, 70, 370, 420, 6, 0x0023262E);
    if (dur > 0) {
        int fw = (int)((double)pos / (double)dur * 420.0);
        if (fw < 0) fw = 0;
        if (fw > 420) fw = 420;
        fill_rect(fb, 70, 370, fw, 6, 0x00FFFFFF);
    }
    char tcur[16], tdur[16];
    format_ms(pos, tcur, sizeof(tcur));
    format_ms(dur, tdur, sizeof(tdur));
    draw_text(fb, 70, 386, tcur, 2, 0x007E8490, 100);
    draw_text(fb, 420, 386, tdur, 2, 0x007E8490, 100);

    char ctrl[96];
    snprintf(ctrl, sizeof(ctrl), "X: PLAY/PAUSE   L2/R2: PREV/NEXT   L1/R1: ZOOM %d%%", (int)(zoom * 100.0f + 0.5f));
    draw_text(fb, 70, 640, ctrl, 1, 0x00555B66, 460);

    /* Right column: Synced Lyrics */
    int lx = 550;
    int lw = 680;
    if (lcount == 0) {
        draw_text(fb, lx, 340, "No synced lyrics for this track.", 2, 0x00555B66, lw);
        return;
    }

    int active = 0;
    for (int i = 0; i < lcount; i++) {
        if (lcopy[i].time_ms <= pos + 150) active = i;
        else break;
    }

    int scale = (zoom >= 1.75f) ? 4 : (zoom >= 1.2f) ? 3 : 2;
    int line_h = 8 * scale + 24;
    int center_y = 330;

    for (int i = active - 5; i <= active + 6; i++) {
        if (i < 0 || i >= lcount) continue;
        int y = center_y + (i - active) * line_h;
        if (y < 40 || y > SCREEN_H - 60) continue;
        uint32_t col = (i == active) ? 0x00FFFFFF : (i < active ? 0x003A3E46 : 0x005C626E);
        draw_text(fb, lx, y, lcopy[i].text, scale, col, lw);
    }
}

static void sysutil_cb(u64 status, u64 param, void *userdata) {
    (void)param; (void)userdata;
    if (status == SYSUTIL_EXIT_GAME) g_running = 0;
}

int main(int argc, char **argv) {
    (void)argc; (void)argv;

    sysModuleLoad(SYSMODULE_NET);
    sysModuleLoad(SYSMODULE_NETCTL);
    netInitialize();
    netCtlInit();
    ioPadInit(7);
    sysUtilRegisterCallback(SYSUTIL_EVENT_SLOT0, sysutil_cb, NULL);

    sys_mutex_attr_t mattr;
    sysMutexAttrInitialize(mattr);
    sysMutexCreate(&g_mutex, &mattr);

    /* RSX 720p double-buffered framebuffer */
    void *host_addr = memalign(1024 * 1024, 1024 * 1024);
    gcmContextData *ctx = NULL;
    rsxInit(&ctx, 0x10000, 1024 * 1024, host_addr);

    videoState state;
    videoGetState(0, 0, &state);
    videoConfiguration vcfg;
    memset(&vcfg, 0, sizeof(vcfg));
    vcfg.resolution = VIDEO_RESOLUTION_720;
    vcfg.format = VIDEO_BUFFER_FORMAT_XRGB;
    vcfg.aspect = VIDEO_ASPECT_AUTO;
    vcfg.pitch = SCREEN_W * 4;
    videoConfigure(0, &vcfg, NULL, 0);
    do {
        usleep(1000);
        videoGetState(0, 0, &state);
    } while (state.state != 0);
    gcmSetFlipMode(GCM_FLIP_VSYNC);

    uint32_t *buf[2];
    u32 offset[2];
    for (int i = 0; i < 2; i++) {
        buf[i] = (uint32_t *)rsxMemalign(64, SCREEN_W * SCREEN_H * 4);
        rsxAddressToOffset(buf[i], &offset[i]);
        gcmSetDisplayBuffer(i, offset[i], SCREEN_W * 4, SCREEN_W, SCREEN_H);
    }

    sys_ppu_thread_t net_tid, aud_tid;
    sysThreadCreate(&net_tid, network_thread, NULL, 1000, 0x20000, THREAD_JOINABLE, "ondelo_net");
    sysThreadCreate(&aud_tid, audio_thread, NULL, 900, 0x20000, THREAD_JOINABLE, "ondelo_aud");

    int cur = 0;
    int first_frame = 1;
    padInfo padinfo;
    padData paddata;
    int prev_cross = 0, prev_l1 = 0, prev_r1 = 0, prev_l2 = 0, prev_r2 = 0, prev_tri = 0;

    while (g_running) {
        sysUtilCheckCallback();
        ioPadGetInfo(&padinfo);
        if (padinfo.status[0]) {
            ioPadGetData(0, &paddata);
            if (paddata.BTN_CROSS && !prev_cross) send_remote_action("playPause");
            if (paddata.BTN_R2 && !prev_r2) send_remote_action("next");
            if (paddata.BTN_L2 && !prev_l2) send_remote_action("previous");
            if (paddata.BTN_R1 && !prev_r1) g_zoom_idx = (g_zoom_idx + 1) % 5;
            if (paddata.BTN_L1 && !prev_l1) g_zoom_idx = (g_zoom_idx + 4) % 5;
            if (paddata.BTN_TRIANGLE && !prev_tri) g_rescan_req = 1;
            prev_cross = paddata.BTN_CROSS;
            prev_r2 = paddata.BTN_R2;
            prev_l2 = paddata.BTN_L2;
            prev_r1 = paddata.BTN_R1;
            prev_l1 = paddata.BTN_L1;
            prev_tri = paddata.BTN_TRIANGLE;
        }

        render_frame(buf[cur]);
        if (!first_frame) {
            while (gcmGetFlipStatus() != 0) usleep(200);
        }
        first_frame = 0;
        gcmResetFlipStatus();
        while (gcmSetFlip(ctx, cur) != 0) usleep(200);
        rsxFlushBuffer(ctx);
        gcmSetWaitFlip(ctx);
        cur ^= 1;
    }

    u64 retval = 0;
    sysThreadJoin(net_tid, &retval);
    sysThreadJoin(aud_tid, &retval);
    sysMutexDestroy(g_mutex);
    netCtlTerm();
    netDeinitialize();
    return 0;
}
