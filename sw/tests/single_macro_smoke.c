#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "npu_driver.h"
#include "npu_regs.h"

#define MOCK_REGISTER_WORDS 64U
#define MOCK_COMPLETION_POLLS 3U

#define CHECK(condition)                                                        \
    do {                                                                        \
        if (!(condition)) {                                                     \
            (void)fprintf(stderr, "FAIL: %s:%d: %s\n", __FILE__, __LINE__,     \
                          #condition);                                          \
            return 1;                                                           \
        }                                                                       \
    } while (0)

typedef struct {
    uint32_t registers[MOCK_REGISTER_WORDS];
    uint32_t polls_remaining;
} mock_npu_t;

static uint32_t mock_index(uint32_t offset)
{
    return offset / (uint32_t)sizeof(uint32_t);
}

static void mock_complete_if_ready(mock_npu_t *mock)
{
    uint32_t *status = &mock->registers[mock_index(NPU_REG_STATUS)];

    if ((*status & NPU_STATUS_BUSY) == 0) {
        return;
    }
    if (mock->polls_remaining > 0) {
        --mock->polls_remaining;
    }
    if (mock->polls_remaining == 0) {
        *status &= ~NPU_STATUS_BUSY;
        *status |= NPU_STATUS_DONE;
        /* Pending records completion regardless of external IRQ masking. */
        mock->registers[mock_index(NPU_REG_IRQ_STATUS)] = NPU_IRQ_PENDING;
    }
}

static uint32_t mock_read32(void *context, uint32_t offset)
{
    mock_npu_t *mock = (mock_npu_t *)context;

    if (offset == NPU_REG_STATUS) {
        mock_complete_if_ready(mock);
    }
    return mock->registers[mock_index(offset)];
}

static void mock_write32(void *context, uint32_t offset, uint32_t value)
{
    mock_npu_t *mock = (mock_npu_t *)context;
    uint32_t *status = &mock->registers[mock_index(NPU_REG_STATUS)];

    if (offset != NPU_REG_CONTROL) {
        mock->registers[mock_index(offset)] = value;
        return;
    }

    mock->registers[mock_index(NPU_REG_CONTROL)] =
        value & NPU_CONTROL_IRQ_ENABLE;
    if ((value & NPU_CONTROL_IRQ_CLEAR) != 0) {
        mock->registers[mock_index(NPU_REG_IRQ_STATUS)] = 0;
    }
    if ((value & NPU_CONTROL_STATUS_CLEAR) != 0) {
        *status &= ~(NPU_STATUS_DONE | NPU_STATUS_ERROR);
        mock->registers[mock_index(NPU_REG_ERROR_CODE)] = NPU_HW_ERROR_NONE;
    }
    if ((value & NPU_CONTROL_START) != 0) {
        *status = NPU_STATUS_BUSY;
        mock->polls_remaining = MOCK_COMPLETION_POLLS;
    }
}

static void mock_fence(void *context)
{
    (void)context;
}

int main(void)
{
    mock_npu_t mock;
    npu_device_t device;
    npu_descriptor_t descriptor;
    npu_status_t status;
    uint32_t version = 0;

    (void)memset(&mock, 0, sizeof(mock));
    mock.registers[mock_index(NPU_REG_VERSION)] = NPU_VERSION_0_1_0;

    device.context = &mock;
    device.read32 = mock_read32;
    device.write32 = mock_write32;
    device.fence = mock_fence;

    descriptor.input_addr = UINT64_C(0x0000000110000000);
    descriptor.weight_addr = UINT64_C(0x0000000120000000);
    descriptor.output_addr = UINT64_C(0x0000000130000000);
    descriptor.element_count = UINT32_C(64);
    descriptor.opcode = NPU_OPCODE_DOT;
    descriptor.quant_multiplier = 3;
    descriptor.quant_shift = UINT32_C(4);
    descriptor.output_zero_point = -7;
    descriptor.tag = UINT32_C(0x2a);
    descriptor.irq_enable = 1;

    CHECK(npu_probe(&device, &version) == NPU_OK);
    CHECK(version == NPU_VERSION_0_1_0);
    CHECK(npu_submit(&device, &descriptor) == NPU_OK);

    /* A second descriptor must not overwrite an in-flight descriptor. */
    CHECK(npu_submit(&device, &descriptor) == NPU_EBUSY);
    CHECK(mock.registers[mock_index(NPU_REG_DESC_INPUT_ADDR_LO)] ==
          (uint32_t)descriptor.input_addr);
    CHECK(mock.registers[mock_index(NPU_REG_DESC_INPUT_ADDR_HI)] ==
          (uint32_t)(descriptor.input_addr >> 32));
    CHECK(mock.registers[mock_index(NPU_REG_DESC_WEIGHT_ADDR_LO)] ==
          (uint32_t)descriptor.weight_addr);
    CHECK(mock.registers[mock_index(NPU_REG_DESC_WEIGHT_ADDR_HI)] ==
          (uint32_t)(descriptor.weight_addr >> 32));
    CHECK(mock.registers[mock_index(NPU_REG_DESC_OUTPUT_ADDR_LO)] ==
          (uint32_t)descriptor.output_addr);
    CHECK(mock.registers[mock_index(NPU_REG_DESC_OUTPUT_ADDR_HI)] ==
          (uint32_t)(descriptor.output_addr >> 32));
    CHECK(mock.registers[mock_index(NPU_REG_DESC_ELEMENT_COUNT)] ==
          descriptor.element_count);
    CHECK(mock.registers[mock_index(NPU_REG_DESC_QUANT_MULTIPLIER)] ==
          (uint32_t)(uint16_t)descriptor.quant_multiplier);
    CHECK(mock.registers[mock_index(NPU_REG_DESC_PARAMS)] ==
          NPU_PARAMS_PACK(descriptor.quant_shift,
                          descriptor.output_zero_point, descriptor.opcode,
                          descriptor.tag));

    CHECK(npu_wait(&device, UINT32_C(8), &status) == NPU_OK);
    CHECK(status.done != 0);
    CHECK(status.busy == 0);
    CHECK(status.error == 0);
    CHECK(status.irq_pending != 0);
    CHECK(mock.registers[mock_index(NPU_REG_IRQ_STATUS)] == NPU_IRQ_PENDING);

    CHECK(npu_ack_completion(&device) == NPU_OK);
    CHECK((mock.registers[mock_index(NPU_REG_CONTROL)] &
           NPU_CONTROL_IRQ_ENABLE) != 0);
    CHECK(npu_get_status(&device, &status) == NPU_OK);
    CHECK(status.done == 0);
    CHECK(status.irq_pending == 0);

    /* IRQ pending still records completion when the output interrupt is masked. */
    descriptor.irq_enable = 0;
    CHECK(npu_submit(&device, &descriptor) == NPU_OK);
    CHECK((mock.registers[mock_index(NPU_REG_CONTROL)] &
           NPU_CONTROL_IRQ_ENABLE) == 0);
    CHECK(npu_wait(&device, UINT32_C(8), &status) == NPU_OK);
    CHECK(status.done != 0);
    CHECK(status.irq_pending != 0);
    CHECK(npu_ack_completion(&device) == NPU_OK);

    /* Provisional v0.1 payload limits are enforced before MMIO submission. */
    descriptor.element_count = NPU_V01_MAX_ELEMENTS + UINT32_C(1);
    CHECK(npu_submit(&device, &descriptor) == NPU_EINVAL);
    descriptor.element_count = UINT32_C(64);
    descriptor.opcode = NPU_OPCODE_NOP;
    CHECK(npu_submit(&device, &descriptor) == NPU_EINVAL);

    (void)printf("PASS: single-Macro host MMIO submit/completion smoke\n");
    return 0;
}
