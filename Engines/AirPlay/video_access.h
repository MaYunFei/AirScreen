// HTTP video sessions use separate connections from RTSP mirroring. Challenge
// each control connection using the same user-configured AirPlay password.
#include "crypto.h"
#include <openssl/crypto.h>
#include <uuid/uuid.h>

static bool airscreen_digest_matches(const char *header, const char *nonce, const char *pin,
                                    const char *method, const char *path) {
    if (!header || !*nonce || strncasecmp(header, "Digest ", 7)) return false;
    const char *fields[] = {"username", "realm", "nonce", "uri", "response"};
    char *values[5] = {0};
    char *buffer = strdup(header + 7);
    if (!buffer) return false;
    char *cursor = buffer;
    bool match = false;
    while (*cursor) {
        cursor += strspn(cursor, " \t,");
        if (!*cursor) break;
        char *key = cursor;
        size_t key_length = strcspn(cursor, " =\t,");
        cursor += key_length;
        cursor += strspn(cursor, " \t");
        if (*cursor++ != '=') goto done;
        cursor += strspn(cursor, " \t");
        bool quoted = *cursor == '"';
        if (quoted) ++cursor;
        char *value = cursor;
        cursor += strcspn(cursor, quoted ? "\"" : ", \t");
        if (quoted && *cursor != '"') goto done;
        if (*cursor) *cursor++ = 0;
        for (size_t i = 0; i < 5; ++i) {
            if (strlen(fields[i]) == key_length && !strncasecmp(key, fields[i], key_length)) {
                if (values[i]) goto done;
                values[i] = value;
            }
        }
        if (key_length == 3 && !strncasecmp(key, "qop", 3)) goto done;
    }
    for (size_t i = 0; i < 5; ++i) if (!values[i]) goto done;
    if (strcmp(values[1], "AirPlay") || strcmp(values[2], nonce) || strcmp(values[3], path) ||
        strlen(values[4]) != 32) goto done;
    char a1[1100], a2[1100], digest_input[128];
    if (snprintf(a1, sizeof(a1), "%s:AirPlay:%s", values[0], pin) >= sizeof(a1) ||
        snprintf(a2, sizeof(a2), "%s:%s", method, path) >= sizeof(a2)) goto done;
    char *h1 = get_md5(a1), *h2 = get_md5(a2);
    if (h1 && h2) {
        snprintf(digest_input, sizeof(digest_input), "%s:%s:%s", h1, nonce, h2);
        char *expected = get_md5(digest_input);
        if (expected) match = CRYPTO_memcmp(expected, values[4], 32) == 0;
        free(expected);
    }
    free(h1);
    free(h2);
done:
    free(buffer);
    return match;
}

static bool airscreen_video_access(raop_conn_t *conn, http_request_t *request, http_response_t *response) {
    int length = 0;
    raop_t *raop = conn->raop;
    const char *pin = raop->callbacks.passwd ? raop->callbacks.passwd(raop->callbacks.cls, &length) : NULL;
    if (!length || conn->authenticated) return true;
    const char *auth = http_request_get_header(request, "Authorization");
    if (pin && airscreen_digest_matches(auth, conn->video_nonce, pin,
                                        http_request_get_method(request), http_request_get_url(request))) {
        conn->authenticated = true;
        conn->video_nonce[0] = 0;
        return true;
    }
    uuid_t nonce;
    uuid_generate_random(nonce);
    uuid_unparse_lower(nonce, conn->video_nonce);
    char challenge[100];
    snprintf(challenge, sizeof(challenge), "Digest realm=\"AirPlay\", nonce=\"%s\", algorithm=MD5", conn->video_nonce);
    http_response_init(response, "HTTP/1.1", 401, "Unauthorized");
    http_response_add_header(response, "WWW-Authenticate", challenge);
    http_response_add_header(response, "Content-Length", "0");
    return false;
}
