#pragma once
#include <stdint.h>
// All calls and callbacks are serialized on the supplied queue.
#include <dispatch/dispatch.h>
int32_t gan_register_install_record(dispatch_queue_t queue, void (*status)(int32_t));
void gan_remove_install_record(void);
