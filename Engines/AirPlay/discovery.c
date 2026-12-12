// Compile the upstream Bonjour implementation in this translation unit so a
// renamed receiver can withdraw its advertisements while old sessions drain.
#include "dnssd.c"

void airscreen_withdraw(dnssd_t *service) {
    if (service->raop_service) {
        service->DNSServiceRefDeallocate(service->raop_service);
        service->raop_service = NULL;
    }
    if (service->airplay_service) {
        service->DNSServiceRefDeallocate(service->airplay_service);
        service->airplay_service = NULL;
    }
}
