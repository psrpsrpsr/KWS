#include "npu_driver.h"

#include <stddef.h>

#include "npu_regs.h"

static int npu_device_is_valid(const npu_device_t *device)
{
    return device != NULL && device->read32 != NULL && device->write32 != NULL;
}

static uint32_t npu_u64_low(uint64_t value)
{
    return (uint32_t)(value & UINT64_C(0xffffffff));
}

static uint32_t npu_u64_high(uint64_t value)
{
    return (uint32_t)(value >> 32);
}

static int npu_descriptor_is_valid(const npu_descriptor_t *descriptor)
{
    const uint64_t alignment_mask = UINT64_C(0x3);

    if (descriptor == NULL) {
        return 0;
    }
    if (descriptor->input_addr == 0 || descriptor->weight_addr == 0 ||
        descriptor->output_addr == 0) {
        return 0;
    }
    if (((descriptor->input_addr | descriptor->weight_addr |
          descriptor->output_addr) & alignment_mask) != 0) {
        return 0;
    }
    if (descriptor->element_count == 0 ||
        descriptor->element_count > NPU_V01_MAX_ELEMENTS) {
        return 0;
    }
    if (descriptor->opcode != NPU_OPCODE_DOT || descriptor->quant_shift > 31) {
        return 0;
    }
    if (descriptor->quant_multiplier < INT16_MIN ||
        descriptor->quant_multiplier > INT16_MAX || descriptor->tag > UINT8_MAX ||
        descriptor->irq_enable > 1) {
        return 0;
    }
    if (descriptor->output_zero_point < -128 ||
        descriptor->output_zero_point > 127) {
        return 0;
    }
    return 1;
}

npu_result_t npu_probe(const npu_device_t *device, uint32_t *version_out)
{
    uint32_t version;

    if (!npu_device_is_valid(device)) {
        return NPU_EINVAL;
    }

    version = device->read32(device->context, NPU_REG_VERSION);
    if (version_out != NULL) {
        *version_out = version;
    }
    if (NPU_VERSION_MAJOR(version) != NPU_VERSION_MAJOR(NPU_VERSION_0_1_0)) {
        return NPU_EVERSION;
    }
    if (NPU_VERSION_MINOR(version) < NPU_VERSION_MINOR(NPU_VERSION_0_1_0)) {
        return NPU_EVERSION;
    }
    return NPU_OK;
}

npu_result_t npu_submit(const npu_device_t *device,
                        const npu_descriptor_t *descriptor)
{
    uint32_t status;
    uint32_t control;

    if (!npu_device_is_valid(device) ||
        !npu_descriptor_is_valid(descriptor)) {
        return NPU_EINVAL;
    }

    status = device->read32(device->context, NPU_REG_STATUS);
    if ((status & (NPU_STATUS_BUSY | NPU_STATUS_DESC_QUEUE_FULL)) != 0) {
        return NPU_EBUSY;
    }

    /* Discard sticky state belonging to the preceding descriptor. */
    device->write32(device->context, NPU_REG_CONTROL,
                    NPU_CONTROL_IRQ_CLEAR | NPU_CONTROL_STATUS_CLEAR);

    device->write32(device->context, NPU_REG_DESC_INPUT_ADDR_LO,
                    npu_u64_low(descriptor->input_addr));
    device->write32(device->context, NPU_REG_DESC_INPUT_ADDR_HI,
                    npu_u64_high(descriptor->input_addr));
    device->write32(device->context, NPU_REG_DESC_WEIGHT_ADDR_LO,
                    npu_u64_low(descriptor->weight_addr));
    device->write32(device->context, NPU_REG_DESC_WEIGHT_ADDR_HI,
                    npu_u64_high(descriptor->weight_addr));
    device->write32(device->context, NPU_REG_DESC_OUTPUT_ADDR_LO,
                    npu_u64_low(descriptor->output_addr));
    device->write32(device->context, NPU_REG_DESC_OUTPUT_ADDR_HI,
                    npu_u64_high(descriptor->output_addr));
    device->write32(device->context, NPU_REG_DESC_ELEMENT_COUNT,
                    descriptor->element_count);
    device->write32(device->context, NPU_REG_DESC_QUANT_MULTIPLIER,
                    (uint32_t)(uint16_t)descriptor->quant_multiplier);
    device->write32(device->context, NPU_REG_DESC_PARAMS,
                    NPU_PARAMS_PACK(descriptor->quant_shift,
                                    descriptor->output_zero_point,
                                    descriptor->opcode, descriptor->tag));

    if (device->fence != NULL) {
        device->fence(device->context);
    }

    control = NPU_CONTROL_START;
    if (descriptor->irq_enable != 0) {
        control |= NPU_CONTROL_IRQ_ENABLE;
    }
    device->write32(device->context, NPU_REG_CONTROL, control);
    return NPU_OK;
}

npu_result_t npu_get_status(const npu_device_t *device,
                            npu_status_t *status_out)
{
    uint32_t status;

    if (!npu_device_is_valid(device) || status_out == NULL) {
        return NPU_EINVAL;
    }

    status = device->read32(device->context, NPU_REG_STATUS);
    status_out->raw_status = status;
    status_out->busy = (uint8_t)((status & NPU_STATUS_BUSY) != 0);
    status_out->done = (uint8_t)((status & NPU_STATUS_DONE) != 0);
    status_out->error = (uint8_t)((status & NPU_STATUS_ERROR) != 0);
    status_out->irq_pending = (uint8_t)(
        (device->read32(device->context, NPU_REG_IRQ_STATUS) &
         NPU_IRQ_PENDING) != 0);
    status_out->descriptor_queue_full =
        (uint8_t)((status & NPU_STATUS_DESC_QUEUE_FULL) != 0);
    status_out->error_code = status_out->error
                                 ? device->read32(device->context,
                                                  NPU_REG_ERROR_CODE)
                                 : NPU_HW_ERROR_NONE;
    return NPU_OK;
}

npu_result_t npu_wait(const npu_device_t *device, uint32_t max_poll_count,
                      npu_status_t *status_out)
{
    npu_status_t local_status = {0};
    uint32_t poll_index;

    if (!npu_device_is_valid(device)) {
        return NPU_EINVAL;
    }

    for (poll_index = 0; poll_index < max_poll_count; ++poll_index) {
        npu_result_t result = npu_get_status(device, &local_status);
        if (result != NPU_OK) {
            return result;
        }
        if (local_status.error) {
            if (status_out != NULL) {
                *status_out = local_status;
            }
            return NPU_EHW;
        }
        if (local_status.done) {
            if (status_out != NULL) {
                *status_out = local_status;
            }
            return NPU_OK;
        }
    }

    if (status_out != NULL) {
        *status_out = local_status;
    }
    return NPU_ETIMEOUT;
}

npu_result_t npu_ack_completion(const npu_device_t *device)
{
    uint32_t control;

    if (!npu_device_is_valid(device)) {
        return NPU_EINVAL;
    }
    control = device->read32(device->context, NPU_REG_CONTROL) &
              NPU_CONTROL_IRQ_ENABLE;
    device->write32(device->context, NPU_REG_CONTROL,
                    control | NPU_CONTROL_IRQ_CLEAR |
                        NPU_CONTROL_STATUS_CLEAR);
    return NPU_OK;
}

const char *npu_result_string(npu_result_t result)
{
    switch (result) {
    case NPU_OK:
        return "ok";
    case NPU_EINVAL:
        return "invalid argument";
    case NPU_EBUSY:
        return "device busy";
    case NPU_ETIMEOUT:
        return "poll timeout";
    case NPU_EHW:
        return "hardware error";
    case NPU_EVERSION:
        return "incompatible hardware version";
    default:
        return "unknown driver result";
    }
}
