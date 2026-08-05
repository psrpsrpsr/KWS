#ifndef NPU_DRIVER_H
#define NPU_DRIVER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t (*npu_mmio_read32_fn)(void *context, uint32_t offset);
typedef void (*npu_mmio_write32_fn)(void *context, uint32_t offset,
                                    uint32_t value);
typedef void (*npu_mmio_fence_fn)(void *context);

/*
 * The callback form keeps the driver portable. A bare-metal adapter can use
 * volatile accesses; unit tests can provide a deterministic host model.
 */
typedef struct {
    void *context;
    npu_mmio_read32_fn read32;
    npu_mmio_write32_fn write32;
    npu_mmio_fence_fn fence;
} npu_device_t;

typedef struct {
    uint64_t input_addr;
    uint64_t weight_addr;
    uint64_t output_addr;
    uint32_t element_count;
    uint32_t opcode;
    int32_t quant_multiplier;
    uint32_t quant_shift;
    int32_t output_zero_point;
    uint32_t tag;
    uint8_t irq_enable;
} npu_descriptor_t;

typedef struct {
    uint32_t raw_status;
    uint32_t error_code;
    uint8_t busy;
    uint8_t done;
    uint8_t error;
    uint8_t irq_pending;
    uint8_t descriptor_queue_full;
} npu_status_t;

typedef enum {
    NPU_OK = 0,
    NPU_EINVAL = -1,
    NPU_EBUSY = -2,
    NPU_ETIMEOUT = -3,
    NPU_EHW = -4,
    NPU_EVERSION = -5
} npu_result_t;

/* Probe the block and reject incompatible major versions. */
npu_result_t npu_probe(const npu_device_t *device, uint32_t *version_out);

/* Validate and submit one descriptor. START is always the final MMIO write. */
npu_result_t npu_submit(const npu_device_t *device,
                        const npu_descriptor_t *descriptor);

/* Read a coherent software snapshot of status and error code. */
npu_result_t npu_get_status(const npu_device_t *device,
                            npu_status_t *status_out);

/* Poll at most max_poll_count times; completion remains sticky on return. */
npu_result_t npu_wait(const npu_device_t *device, uint32_t max_poll_count,
                      npu_status_t *status_out);

/* Clear sticky completion/error/interrupt state after it has been consumed. */
npu_result_t npu_ack_completion(const npu_device_t *device);

const char *npu_result_string(npu_result_t result);

#ifdef __cplusplus
}
#endif

#endif /* NPU_DRIVER_H */
