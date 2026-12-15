#include "PublicHTTPS.h"
#include <arpa/inet.h>
#include <curl/curl.h>
#include <pthread.h>
#include <string.h>

// Restrict actual connection destinations, not a separate DNS preflight that can go stale.
bool DaybreakPublicIPv4(uint32_t ip) {
    uint32_t a = ip >> 24, b = ip >> 16 & 255, c = ip >> 8 & 255;
    if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
    if (a == 100 && b >= 64 && b <= 127) return false;
    if (a == 169 && b == 254) return false;
    if (a == 172 && b >= 16 && b <= 31) return false;
    if (a == 192 && (b == 168 || (b == 0 && (c == 0 || c == 2)) || (b == 88 && c == 99))) return false;
    if (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) return false;
    if (a == 203 && b == 0 && c == 113) return false;
    return true;
}

static curl_socket_t public_socket(void *context, curlsocktype purpose, struct curl_sockaddr *address) {
    if (purpose != CURLSOCKTYPE_IPCXN || address->family != AF_INET) return CURL_SOCKET_BAD;
    const struct sockaddr_in *peer = (const struct sockaddr_in *)&address->addr;
    if (ntohs(peer->sin_port) != 443 || !DaybreakPublicIPv4(ntohl(peer->sin_addr.s_addr))) return CURL_SOCKET_BAD;
    return socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
}

struct buffer { uint8_t *bytes; size_t used, capacity; };

static size_t receive_bytes(char *bytes, size_t size, size_t count, void *context) {
    struct buffer *out = context;
    if (size != 1 || count > out->capacity - out->used) return 0;
    memcpy(out->bytes + out->used, bytes, count);
    out->used += count;
    return count;
}

static CURLcode ready;
static void initialize(void) { ready = curl_global_init(CURL_GLOBAL_DEFAULT); }

size_t DaybreakPublicGET(const char *url, uint8_t *destination, size_t capacity) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, initialize);
    if (ready != CURLE_OK || !url || !destination || strncmp(url, "https://", 8)) return 0;
    CURL *request = curl_easy_init();
    if (!request) return 0;
    // Fresh handle. No credentials, cookies, redirects, proxy or connection reuse.
    struct buffer out = { destination, 0, capacity };
    long status = 0;
    if (curl_easy_setopt(request, CURLOPT_URL, url) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_DISALLOW_USERNAME_IN_URL, 1L) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_OPENSOCKETFUNCTION, public_socket) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_IPRESOLVE, (long)CURL_IPRESOLVE_V4) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_PROXY, "") == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_NOSIGNAL, 1L) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_TIMEOUT, 6L) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_WRITEFUNCTION, receive_bytes) == CURLE_OK &&
        curl_easy_setopt(request, CURLOPT_WRITEDATA, &out) == CURLE_OK &&
        curl_easy_perform(request) == CURLE_OK) {
        curl_easy_getinfo(request, CURLINFO_RESPONSE_CODE, &status);
    }
    curl_easy_cleanup(request);
    return status == 200 ? out.used : 0;
}
