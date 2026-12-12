#include "CResolv.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <resolv.h>
#include <string.h>
#include <sys/socket.h>

int matgate_unicast_ipv4(const char *name, char *address, int addressLength, char *servers, int serversLength) {
    if (address && addressLength > 0) address[0] = 0;
    if (servers && serversLength > 0) servers[0] = 0;

    struct __res_state state;
    memset(&state, 0, sizeof(state));
    if (res_ninit(&state) != 0) return -1;
    // a quick answer or none: 2 s per try, two tries per server
    state.retrans = 2;
    state.retry = 2;

    if (servers && serversLength > 0) {
        union res_sockaddr_union list[8];
        int count = res_getservers(&state, list, 8);
        for (int i = 0; i < count; i++) {
            char text[INET6_ADDRSTRLEN] = {0};
            if (list[i].sin.sin_family == AF_INET) {
                inet_ntop(AF_INET, &list[i].sin.sin_addr, text, sizeof(text));
            } else if (list[i].sin6.sin6_family == AF_INET6) {
                inet_ntop(AF_INET6, &list[i].sin6.sin6_addr, text, sizeof(text));
            }
            if (text[0]) {
                if (servers[0]) strlcat(servers, ",", (size_t)serversLength);
                strlcat(servers, text, (size_t)serversLength);
            }
        }
    }

    unsigned char answer[4096];
    int length = res_nsearch(&state, name, ns_c_in, ns_t_a, answer, sizeof(answer));
    int found = 0;
    if (length > 0) {
        ns_msg message;
        if (ns_initparse(answer, length, &message) == 0) {
            int records = ns_msg_count(message, ns_s_an);
            for (int i = 0; i < records && !found; i++) {
                ns_rr record;
                if (ns_parserr(&message, ns_s_an, i, &record) != 0) continue;
                if (ns_rr_type(record) == ns_t_a && ns_rr_rdlen(record) == 4 && address && addressLength >= INET_ADDRSTRLEN) {
                    inet_ntop(AF_INET, ns_rr_rdata(record), address, (socklen_t)addressLength);
                    found = 1;
                }
            }
        }
    }
    res_ndestroy(&state);
    return found;
}
