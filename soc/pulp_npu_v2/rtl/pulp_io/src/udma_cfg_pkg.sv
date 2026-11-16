/*
 * Alfio Di Mauro <adimauro@iis.ee.ethz.ch>
 *
 * Copyright (C) 2018-2020 ETH Zurich, University of Bologna
 * Copyright and related rights are licensed under the Solderpad Hardware
 * License, Version 0.51 (the "License"); you may not use this file except in
 * compliance with the License.  You may obtain a copy of the License at
 *
 *                http://solderpad.org/licenses/SHL-0.51.
 *
 * Unless required by applicable law
 * or agreed to in writing, software, hardware and materials distributed under
 * this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
 * CONDITIONS OF ANY KIND, either express or implied. See the License for the
 * specific language governing permissions and limitations under the License.
 */

 // this package holds all udma configuration
// SOC_CHANGE BEGIN F014_B001 | source lines 19-42 | annotated lines 21-44 | base lines 19-33
// SOC_CHANGE NOTE F014_B001 | Select zero I2C and one I2S instance by default while retaining legal pad array widths.
`ifndef PULP_N_I2C
`define PULP_N_I2C 0
`endif
`ifndef PULP_N_I2S
`define PULP_N_I2S 1
`endif
package udma_cfg_pkg;

  // Instantiated peripherals and linear channels.
  localparam N_QSPIM = 1;
  localparam N_UART = 1;
  localparam N_I2C = `PULP_N_I2C;
  localparam N_I2S = `PULP_N_I2S;
  localparam N_I2C_PAD = (N_I2C > 0) ? N_I2C : 1;
  localparam N_I2S_PAD = (N_I2S > 0) ? N_I2S : 1;
// SOC_CHANGE END F014_B001 | annotated lines 21-44

  localparam N_STREAMS = 0;
  localparam N_TX_EXT_CHANNELS = 0;
  localparam N_RX_EXT_CHANNELS = 0;

  localparam CH_ID_LIN_TX_UART = 0;
  localparam CH_ID_LIN_TX_QSPIM = CH_ID_LIN_TX_UART + N_UART;
  localparam CH_ID_LIN_TX_CMD_QSPIM = CH_ID_LIN_TX_QSPIM + N_QSPIM;
  localparam CH_ID_LIN_TX_I2C = CH_ID_LIN_TX_CMD_QSPIM + N_QSPIM;
  localparam CH_ID_LIN_TX_CMD_I2C = CH_ID_LIN_TX_I2C + N_I2C;
  localparam CH_ID_LIN_TX_I2S = CH_ID_LIN_TX_CMD_I2C + N_I2C;
  localparam N_TX_LIN_CHANNELS = CH_ID_LIN_TX_I2S + N_I2S;

  localparam CH_ID_LIN_RX_UART = 0;
  localparam CH_ID_LIN_RX_QSPIM = CH_ID_LIN_RX_UART + N_UART;
  localparam CH_ID_LIN_RX_I2C = CH_ID_LIN_RX_QSPIM + N_QSPIM;
  localparam CH_ID_LIN_RX_I2S = CH_ID_LIN_RX_I2C + N_I2C;
  localparam N_RX_LIN_CHANNELS = CH_ID_LIN_RX_I2S + N_I2S;

  // Peripheral slots define the APB pages, CG bits, and four-event groups.
  localparam PER_ID_UART = 0;
  localparam PER_ID_QSPIM = PER_ID_UART + N_UART;
  localparam PER_ID_I2C = PER_ID_QSPIM + N_QSPIM;
  localparam PER_ID_I2S = PER_ID_I2C + N_I2C + 1; // Reserve the former SDIO slot.
  localparam N_PERIPHS = PER_ID_I2S + N_I2S;
  localparam logic [31:0] I2S_SLOT_MASK =
      (32'hffff_ffff >> (32 - N_I2S)) << PER_ID_I2S;
  localparam logic [31:0] ACTIVE_SLOT_MASK =
      (32'hffff_ffff >> (32 - (PER_ID_I2C + N_I2C))) | I2S_SLOT_MASK;

  // Optional I2C error/NACK groups keep their original event indices.
  localparam I2C_EXTRA_EVENT_BASE = N_PERIPHS + 4;

endpackage
