#include "InstallRecord.h"
#include <dns_sd.h>

static DNSServiceRef connection;
static void (*report)(int32_t);

static void registered(DNSServiceRef ref, DNSRecordRef record, DNSServiceFlags flags,
                       DNSServiceErrorType error, void *context) {
    if (ref == connection && report) report(error);
}

void gan_remove_install_record(void) {
    if (connection) DNSServiceRefDeallocate(connection);
    connection = NULL;
    report = NULL;
}

int32_t gan_register_install_record(dispatch_queue_t queue, void (*status)(int32_t)) {
    gan_remove_install_record();
    DNSServiceRef ref = NULL;
    DNSServiceErrorType error = DNSServiceCreateConnection(&ref);
    if (error) return error;
    connection = ref;
    report = status;
    error = DNSServiceSetDispatchQueue(ref, queue);
    DNSRecordRef record = NULL;
    const uint8_t address[] = {127,0,0,1};
    if (!error) error = DNSServiceRegisterRecord(ref, &record, kDNSServiceFlagsUnique,
        kDNSServiceInterfaceIndexLocalOnly, "ipa-gan-install.local.", kDNSServiceType_A,
        kDNSServiceClass_IN, sizeof(address), address, 10, registered, NULL);
    if (error) gan_remove_install_record();
    return error;
}
