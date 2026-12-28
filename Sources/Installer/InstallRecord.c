#include "InstallRecord.h"
#include <dns_sd.h>

// Track A and AAAA independently. A shared connection sometimes delivered
// only the AAAA acknowledgement during cold-start tests.
typedef struct {
    DNSServiceRef connection;
    DNSRecordRef record;
} LocalRecord;

static LocalRecord ipv4, ipv6;
static int ready;
static int failed;
static void (*report)(int32_t);

static void registered(DNSServiceRef ref, DNSRecordRef record, DNSServiceFlags flags,
                       DNSServiceErrorType error, void *context) {
    if (!report || failed || !ref) return;
    const LocalRecord *entry = ref == ipv4.connection ? &ipv4 : &ipv6;
    if (ref != entry->connection) return;
    if (error) {
        failed = 1;
        report(error);
        return;
    }
    if (record != entry->record) return;
    const int bit = entry == &ipv4 ? 1 : 2;
    if (ready & bit) return;
    ready |= bit;
    if (ready == 3) report(0);
}

int32_t gan_install_record_ready_mask(void) { return ready; }

void gan_remove_install_record(void) {
    report = NULL;
    if (ipv4.connection) DNSServiceRefDeallocate(ipv4.connection);
    if (ipv6.connection) DNSServiceRefDeallocate(ipv6.connection);
    ipv4 = ipv6 = (LocalRecord){0};
    ready = failed = 0;
}

static DNSServiceErrorType register_address(LocalRecord *entry, dispatch_queue_t queue,
                                           DNSServiceFlags flags, uint16_t type,
                                           uint16_t length, const uint8_t *address) {
    DNSServiceErrorType error = DNSServiceCreateConnection(&entry->connection);
    if (error) return error;
    error = DNSServiceRegisterRecord(entry->connection, &entry->record, flags,
        kDNSServiceInterfaceIndexLocalOnly, "ipa-gan-install.local.", type,
        kDNSServiceClass_IN, length, address, 10, registered, NULL);
    if (error) return error;
    return DNSServiceSetDispatchQueue(entry->connection, queue);
}

int32_t gan_register_install_record(dispatch_queue_t queue, int32_t retry, void (*status)(int32_t)) {
    gan_remove_install_record();
    report = status;
    const DNSServiceFlags flags = retry ? kDNSServiceFlagsKnownUnique : kDNSServiceFlagsUnique;
    const uint8_t address4[] = {127,0,0,1};
    const uint8_t address6[16] = { [15] = 1 };
    DNSServiceErrorType error = register_address(&ipv4, queue, flags, kDNSServiceType_A,
                                                sizeof(address4), address4);
    if (!error) error = register_address(&ipv6, queue, flags, kDNSServiceType_AAAA,
                                         sizeof(address6), address6);
    if (error) gan_remove_install_record();
    return error;
}
