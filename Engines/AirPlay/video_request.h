// Included by UxPlay's HTTP handlers in the macOS receiver build.
#include <CoreFoundation/CoreFoundation.h>
#include <math.h>
#include <uuid/uuid.h>

// AirPlay senders use a binary property list or a text/parameters body.
static plist_t airscreen_play_parameters(const char *body, size_t size) {
    plist_t root = NULL;
    if (!body || !size || size > 1024 * 1024) return NULL;
    if (size >= 8 && !memcmp(body, "bplist00", 8)) {
        plist_from_bin(body, (uint32_t)size, &root);
        if (PLIST_IS_DICT(root)) return root;
        if (root) plist_free(root);
        return NULL;
    }
    if (memchr(body, 0, size)) return NULL;
    char *lines = strndup(body, size);
    if (!lines) return NULL;
    root = plist_new_dict();
    char *context = NULL;
    for (char *line = strtok_r(lines, "\r\n", &context); line; line = strtok_r(NULL, "\r\n", &context)) {
        char *value = strchr(line, ':');
        if (!value) continue;
        *value++ = 0;
        value += strspn(value, " \t");
        if (!strcasecmp(line, "Content-Location")) {
            plist_dict_set_item(root, "Content-Location", plist_new_string(value));
        } else if (!strcasecmp(line, "Start-Position") || !strcasecmp(line, "Start-Position-Seconds")) {
            char *end = NULL;
            double number = strtod(value, &end);
            if (end != value && !*end && isfinite(number))
                plist_dict_set_item(root, !strcasecmp(line, "Start-Position") ? "Start-Position" : "Start-Position-Seconds",
                                    plist_new_real(number));
        }
    }
    free(lines);
    return root;
}

static double airscreen_position(plist_t value) {
    double position = 0;
    if (PLIST_IS_REAL(value)) plist_get_real_val(value, &position);
    if (PLIST_IS_UINT(value)) {
        uint64_t number = 0;
        plist_get_uint_val(value, &number);
        position = (double)number;
    }
    return isfinite(position) && position > 0 && position <= 1e9 ? position : 0;
}

static bool airscreen_web_url(const char *location) {
    if (!location || strlen(location) > 16384) return false;
    if (strncasecmp(location, "http://", 7) && strncasecmp(location, "https://", 8)) return false;
    for (const unsigned char *c = (const unsigned char *)location; *c; ++c)
        if (*c <= 32 || *c == 127 || *c == '\\') return false;
    CFURLRef url = CFURLCreateWithBytes(NULL, (const UInt8 *)location, (CFIndex)strlen(location),
                                        kCFStringEncodingUTF8, NULL);
    if (!url) return false;
    CFStringRef host = CFURLCopyHostName(url);
    CFStringRef user = CFURLCopyUserName(url);
    CFStringRef password = CFURLCopyPassword(url);
    bool valid = host && CFStringGetLength(host) && !user && !password;
    if (host) CFRelease(host);
    if (user) CFRelease(user);
    if (password) CFRelease(password);
    CFRelease(url);
    return valid;
}

void airscreen_video_peer(const char *host);
void airscreen_play_direct(const char *location, double start, bool fraction);

static void airscreen_get_scrub(raop_conn_t *conn, http_request_t *request, http_response_t *response,
                                char **data, int *size) {
    playback_info_t state = {0};
    conn->raop->callbacks.on_video_acquire_playback_info(conn->raop->callbacks.cls, &state);
    *size = asprintf(data, "duration: %.6f\r\nposition: %.6f\r\n", state.duration, state.position);
    if (*size < 0) { *size = 0; return; }
    http_response_add_header(response, "Content-Type", "text/parameters");
}
