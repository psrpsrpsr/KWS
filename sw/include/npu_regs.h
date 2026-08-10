#ifndef NPU_REGS_H
#define NPU_REGS_H

#include <stdint.h>

/*
 * Single-Macro NPU v0.1 control register map.
 *
 * All registers are 32-bit little-endian MMIO words. 64-bit descriptor
 * addresses are written low word first and sampled atomically when START is
 * accepted, so software must write every descriptor register before START.
 */
#define NPU_REG_VERSION                  UINT32_C(0x000)
#define NPU_REG_CONTROL                  UINT32_C(0x004)
#define NPU_REG_STATUS                   UINT32_C(0x008)
#define NPU_REG_IRQ_STATUS               UINT32_C(0x00c)
#define NPU_REG_DESC_INPUT_ADDR_LO       UINT32_C(0x010)
#define NPU_REG_DESC_INPUT_ADDR_HI       UINT32_C(0x014)
#define NPU_REG_DESC_WEIGHT_ADDR_LO      UINT32_C(0x018)
#define NPU_REG_DESC_WEIGHT_ADDR_HI      UINT32_C(0x01c)
#define NPU_REG_DESC_OUTPUT_ADDR_LO      UINT32_C(0x020)
#define NPU_REG_DESC_OUTPUT_ADDR_HI      UINT32_C(0x024)
#define NPU_REG_DESC_ELEMENT_COUNT       UINT32_C(0x028)
#define NPU_REG_DESC_QUANT_MULTIPLIER    UINT32_C(0x02c)
#define NPU_REG_DESC_PARAMS              UINT32_C(0x030)
#define NPU_REG_ERROR_CODE               UINT32_C(0x034)
#define NPU_REG_SPACE_BYTES              UINT32_C(0x038)

/* START/IRQ_CLEAR/STATUS_CLEAR are write-one pulses; IRQ_ENABLE is retained. */
#define NPU_CONTROL_START                (UINT32_C(1) << 0)
#define NPU_CONTROL_IRQ_ENABLE           (UINT32_C(1) << 1)
#define NPU_CONTROL_IRQ_CLEAR            (UINT32_C(1) << 2)
#define NPU_CONTROL_STATUS_CLEAR         (UINT32_C(1) << 3)
#define NPU_CONTROL_DONE_CLEAR           NPU_CONTROL_STATUS_CLEAR

/* STATUS: BUSY/QUEUE_FULL are live; DONE/ERROR are sticky until STATUS_CLEAR. */
#define NPU_STATUS_BUSY                  (UINT32_C(1) << 0)
#define NPU_STATUS_DONE                  (UINT32_C(1) << 1)
#define NPU_STATUS_ERROR                 (UINT32_C(1) << 2)
#define NPU_STATUS_DESC_QUEUE_FULL       (UINT32_C(1) << 3)

#define NPU_IRQ_PENDING                  (UINT32_C(1) << 0)

/* Keep these values identical to macro_opcode_e in npu_types_pkg.sv. */
#define NPU_OPCODE_NOP                   UINT32_C(0)
#define NPU_OPCODE_DOT                   UINT32_C(1)
#define NPU_OPCODE_ADD                   UINT32_C(2)
#define NPU_OPCODE_MUL                   UINT32_C(3)
#define NPU_OPCODE_MAX                   UINT32_C(3)
#define NPU_V01_MAX_ELEMENTS             UINT32_C(256)

/* DESC_PARAMS fields: shift[4:0], zero_point[15:8], opcode[17:16], tag[31:24]. */
#define NPU_PARAMS_SHIFT_SHIFT           0U
#define NPU_PARAMS_SHIFT_MASK            UINT32_C(0x0000001f)
#define NPU_PARAMS_ZERO_POINT_SHIFT      8U
#define NPU_PARAMS_ZERO_POINT_MASK       UINT32_C(0x0000ff00)
#define NPU_PARAMS_OPCODE_SHIFT          16U
#define NPU_PARAMS_OPCODE_MASK           UINT32_C(0x00030000)
#define NPU_PARAMS_TAG_SHIFT             24U
#define NPU_PARAMS_TAG_MASK              UINT32_C(0xff000000)

#define NPU_PARAMS_PACK(shift, zero_point, opcode, tag)                         \
    ((((uint32_t)(shift) << NPU_PARAMS_SHIFT_SHIFT) & NPU_PARAMS_SHIFT_MASK) |  \
     (((uint32_t)(zero_point) << NPU_PARAMS_ZERO_POINT_SHIFT) &                 \
      NPU_PARAMS_ZERO_POINT_MASK) |                                             \
     (((uint32_t)(opcode) << NPU_PARAMS_OPCODE_SHIFT) &                         \
      NPU_PARAMS_OPCODE_MASK) |                                                 \
     (((uint32_t)(tag) << NPU_PARAMS_TAG_SHIFT) & NPU_PARAMS_TAG_MASK))

/* Hardware error codes exposed through NPU_REG_ERROR_CODE. */
#define NPU_HW_ERROR_NONE                UINT32_C(0)
#define NPU_HW_ERROR_BAD_DESCRIPTOR      UINT32_C(1)
#define NPU_HW_ERROR_DMA                 UINT32_C(2)
#define NPU_HW_ERROR_DMA_READ            NPU_HW_ERROR_DMA
#define NPU_HW_ERROR_DMA_WRITE           NPU_HW_ERROR_DMA
#define NPU_HW_ERROR_MACRO               UINT32_C(3)
#define NPU_HW_ERROR_PROTOCOL            UINT32_C(4)
#define NPU_HW_ERROR_TIMEOUT             UINT32_C(5)

/* VERSION encoding: major[31:24], minor[23:16], patch[15:0]. */
#define NPU_VERSION_MAKE(major, minor, patch) \
    ((((uint32_t)(major) & UINT32_C(0xff)) << 24) | \
     (((uint32_t)(minor) & UINT32_C(0xff)) << 16) | \
     ((uint32_t)(patch) & UINT32_C(0xffff)))
#define NPU_VERSION_MAJOR(version) (((uint32_t)(version) >> 24) & UINT32_C(0xff))
#define NPU_VERSION_MINOR(version) (((uint32_t)(version) >> 16) & UINT32_C(0xff))
#define NPU_VERSION_PATCH(version) ((uint32_t)(version) & UINT32_C(0xffff))
#define NPU_VERSION_0_1_0 NPU_VERSION_MAKE(0, 1, 0)

#endif /* NPU_REGS_H */
