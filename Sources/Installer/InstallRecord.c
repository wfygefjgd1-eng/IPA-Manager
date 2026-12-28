#include "InstallRecord.h"
#include <dns_sd.h>

static DNSServiceRef connection;
static DNSRecordRef ipv4, ipv6;
static int ready;
static int failed;
static void (*report)(int32_t);

static void registered(DNSServiceRef ref, DNSRecordRef record, DNSServiceFlags flags,
                       DNSServiceErrorType error, void *context) {
    if (ref != connection || !report || failed) return;
    if (error) {
        failed = 1;
        report(error);
        return;
    }
    if (record == ipv4) ready |= 1;
    if (record == ipv6) ready |= 2;
    if (ready == 3) report(0);
}

int32_t gan_install_record_ready_mask(void) { return ready; }

void gan_remove_install_record(void) {
    if (connection) DNSServiceRefDeallocate(connection);
    connection = NULL;
    report = NULL;
    ipv4 = ipv6 = NULL;
    ready = failed = 0;
}

int32_t gan_register_install_record(dispatch_queue_t queue, int32_t retry, void (*status)(int32_t)) {
    gan_remove_install_record();
    DNSServiceRef ref = NULL;
    DNSServiceErrorType error = DNSServiceCreateConnection(&ref);
    if (error) return error;
    connection = ref;
    report = status;
    // A reconnect reasserts the same two fixed, local-only records. KnownUnique
    // avoids waiting for new probes on a duplicate and retains conflict handling.
    const DNSServiceFlags flags = retry ? kDNSServiceFlagsKnownUnique : kDNSServiceFlagsUnique;
    const uint8_t loopback6[16] = { [15] = 1 };
    const uint8_t address[] = {127,0,0,1};
    if (!error) error = DNSServiceRegisterRecord(ref, &ipv4, flags,
        kDNSServiceInterfaceIndexLocalOnly, "ipa-gan-install.local.", kDNSServiceType_A,
        kDNSServiceClass_IN, sizeof(address), address, 10, registered, NULL);
    if (!error) error = DNSServiceRegisterRecord(ref, &ipv6, flags,
        kDNSServiceInterfaceIndexLocalOnly, "ipa-gan-install.local.", kDNSServiceType_AAAA,
        kDNSServiceClass_IN, sizeof(loopback6), loopback6, 10, registered, NULL);
    // Start event delivery only after both DNSRecordRef values are available.
    if (!error) error = DNSServiceSetDispatchQueue(ref, queue);
    if (error) gan_remove_install_record();
    return error;
}
