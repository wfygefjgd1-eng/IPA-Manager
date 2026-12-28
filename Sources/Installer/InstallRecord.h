#pragma once
#include <stdint.h>
// All calls and callbacks are serialized on the supplied queue.
#include <dispatch/dispatch.h>
int32_t gan_register_install_record(dispatch_queue_t queue, int32_t retry, void (*status)(int32_t));
// Bit 0 is the A acknowledgement, bit 1 the AAAA acknowledgement.
int32_t gan_install_record_ready_mask(void);
void gan_remove_install_record(void);
