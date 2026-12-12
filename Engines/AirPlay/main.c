#include "raop.h"
#include <arpa/inet.h>
#include <libkern/OSByteOrder.h>
#include <pthread.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

void airscreen_withdraw(dnssd_t *service);
static pthread_mutex_t output = PTHREAD_MUTEX_INITIALIZER;
static const char *password;
static FILE *frames;

// Binary frames travel over an inherited pipe, never over a network listener.
// Header: kind, format, two reserved bytes, big-endian length and nanoseconds.
static void frame(char kind, unsigned char format, uint64_t timestamp, const void *bytes, size_t length) {
    if (length > 16 * 1024 * 1024) return;
    uint8_t header[16] = {(uint8_t)kind, format};
    OSWriteBigInt32(header, 4, (uint32_t)length);
    OSWriteBigInt64(header, 8, timestamp);
    pthread_mutex_lock(&output);
    if (fwrite(header, 1, sizeof(header), frames) != sizeof(header) ||
        (length && fwrite(bytes, 1, length, frames) != length) || fflush(frames)) _exit(0);
    pthread_mutex_unlock(&output);
}
static void video(void *ctx, raop_ntp_t *clock, video_decode_struct *data) {
    if (data->data_len > 0) frame('V', data->is_h265, data->ntp_time_remote, data->data, data->data_len);
}
static void audio(void *ctx, raop_ntp_t *clock, audio_decode_struct *data) {
    if (data->data_len > 0) frame('A', data->ct, data->ntp_time_remote, data->data, data->data_len);
}

static pthread_mutex_t state_lock = PTHREAD_MUTEX_INITIALIZER;
static playback_info_t playback;
void airscreen_video_peer(const char *host) { if (host) frame('P', 0, 0, host, strnlen(host, 63)); }
static void play_hls(void *ctx, const char *url, float start) {
    pthread_mutex_lock(&state_lock);
    memset(&playback, 0, sizeof(playback));
    pthread_mutex_unlock(&state_lock);
    if (url) frame('H', 0, start > 0 ? (uint64_t)(start * 1e9) : 0, url, strlen(url));
}
void airscreen_play_direct(const char *url, double start, bool fraction) {
    pthread_mutex_lock(&state_lock);
    memset(&playback, 0, sizeof(playback));
    pthread_mutex_unlock(&state_lock);
    frame('U', fraction, (uint64_t)(start * 1e9), url, strlen(url));
}
static void seek_hls(void *ctx, float position) {
    frame('S', 0, position > 0 ? (uint64_t)(position * 1e9) : 0, NULL, 0);
}
static void rate_hls(void *ctx, float rate) { frame('T', rate > 0 ? 1 : 0, isfinite(rate) && rate > 0 && rate <= 2 ? (uint64_t)(rate * 1e9) : 0, NULL, 0); }
static void stop_hls(void *ctx) { frame('E', 0, 0, NULL, 0); }
static void report_hls(void *ctx, playback_info_t *result) {
    pthread_mutex_lock(&state_lock);
    *result = playback;
    pthread_mutex_unlock(&state_lock);
}
static float remove_hls(void *ctx) {
    playback_info_t info;
    report_hls(ctx, &info);
    return (float)info.position;
}

static int connections;
static void connected(void *ctx) { ++connections; }
static void disconnected(void *ctx) {
    if (--connections == 0) frame('E', 0, 0, NULL, 0);
}
static void noop(void *ctx) {}
static void ended(void *ctx, reset_type_t why) {
    if (why != RESET_TYPE_RTP_TO_HLS_TEARDOWN && why != RESET_TYPE_ON_VIDEO_PLAY)
        frame('E', 0, 0, NULL, 0);
}
static void reset(void *ctx, int why) { frame('E', 0, 0, NULL, 0); }
static void report(void *ctx, char *id, char *model, char *name, bool *admit) {
    *admit = true;
    const char *label = name && *name ? name : (model ? model : "AirPlay");
    frame('N', 0, 0, label, strnlen(label, 255));
}
static void changed_volume(void *ctx, float db) {
    char value[32];
    int count = snprintf(value, sizeof(value), "%.3f", db);
    frame('L', 0, 0, value, count);
}
static double volume(void *ctx) { return 0.0; }
static int codec(void *ctx, video_codec_t type) { return type == VIDEO_CODEC_H264 ? 0 : -1; }
static const char *get_password(void *ctx, int *len) {
    *len = password ? (int)strlen(password) : 0;
    return password;
}
static void log_message(void *ctx, int level, const char *message) {
    if (level <= LOGGER_ERR || getenv("AIRSCREEN_TRACE")) fprintf(stderr, "%s\n", message);
}
int main(int argc, char **argv) {
    if (argc != 4 || !strlen(argv[1]) || strlen(argv[1]) > 50) return 64;
    frames = fdopen(dup(STDOUT_FILENO), "wb");
    if (!frames || !freopen("/dev/null", "w", stdout)) return 1;
    umask(0077);
    unsigned char address[6];
    if (sscanf(argv[2], "%hhx:%hhx:%hhx:%hhx:%hhx:%hhx", &address[0], &address[1],
               &address[2], &address[3], &address[4], &address[5]) != 6) return 64;
    password = getenv("AIRSCREEN_PIN");
    raop_callbacks_t callbacks = {0};
    callbacks.video_process = video;
    callbacks.audio_process = audio;
    callbacks.video_pause = callbacks.video_resume = callbacks.conn_feedback = noop;
    callbacks.video_reset = ended;
    callbacks.conn_reset = reset;
    callbacks.video_set_codec = codec;
    callbacks.audio_set_client_volume = volume;
    callbacks.audio_set_volume = changed_volume;
    callbacks.report_client_request = report;
    callbacks.passwd = get_password;
    callbacks.on_video_play = play_hls;
    callbacks.on_video_scrub = seek_hls;
    callbacks.on_video_rate = rate_hls;
    callbacks.on_video_stop = stop_hls;
    callbacks.on_video_acquire_playback_info = report_hls;
    callbacks.on_video_playlist_remove = remove_hls;
    callbacks.conn_init = connected;
    callbacks.conn_destroy = disconnected;
    raop_t *server = raop_init(&callbacks);
    if (!server) return 1;
    raop_set_log_callback(server, log_message, NULL);
    if (getenv("AIRSCREEN_TRACE")) raop_set_log_level(server, LOGGER_DEBUG);
    if (raop_init2(server, 0, argv[2], argv[3])) return 2;
    int error = 0;
    dnssd_t *discovery = dnssd_init(argv[1], (int)strlen(argv[1]), (char *)address,
                                    6, &error, password && *password ? 2 : 0);
    if (error || !discovery) return 3;
    raop_set_plist(server, "hls", 1);
    dnssd_set_airplay_features(discovery, 0, 1);
    dnssd_set_airplay_features(discovery, 4, 1);
    dnssd_set_airplay_features(discovery, 2, 0); // Protected video is unavailable.
    raop_set_dnssd(server, discovery);
    unsigned short port = 0;
    if (raop_start_httpd(server, &port) < 0 || !port) return 4;
    raop_set_port(server, port);
    if (dnssd_register_raop(discovery, port) || dnssd_register_airplay(discovery, port)) return 5;
    char ready[16];
    int length = snprintf(ready, sizeof(ready), "%u", port);
    frame('R', 0, 0, ready, length);
    char line[192];
    while (fgets(line, sizeof(line), stdin)) {
        if (!strcmp(line, "withdraw\n")) {
            airscreen_withdraw(discovery);
            frame('W', 0, 0, NULL, 0);
        } else if (!strcmp(line, "eos\n")) {
            frame('E', 0, 0, NULL, 0);
        } else if (!strncmp(line, "state ", 6)) {
            double duration, position, rate;
            int ready = 1, keeping_up = 1;
            if (sscanf(line + 6, "%lf %lf %lf %d %d", &duration, &position, &rate, &ready, &keeping_up) >= 3 &&
                isfinite(duration) && isfinite(position) && isfinite(rate)) {
                pthread_mutex_lock(&state_lock);
                playback.duration = duration; playback.position = position; playback.rate = rate;
                playback.ready_to_play = ready != 0; playback.playback_likely_to_keep_up = keeping_up != 0;
                playback.seek_duration = duration;
                pthread_mutex_unlock(&state_lock);
            }
        } else if (!strcmp(line, "quit\n")) break;
    }
    // Closing the private control pipe tears down listeners even if the GUI crashes.
    _exit(0);
}
