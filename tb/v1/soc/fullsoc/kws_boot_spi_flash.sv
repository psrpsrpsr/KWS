`timescale 1ns/1ps
// Pin-level SPI NOR read model for the ROM's mode-0, single-lane 03h command.
module kws_boot_spi_flash #(
    parameter int IMAGE_BYTES = 84
) (
    input wire cs_n, sck, mosi,
    output wire miso
);
  logic [7:0] contents [0:IMAGE_BYTES-1];
  bit [IMAGE_BYTES-1:0] bytes_read = '0;
  int unsigned transactions = 0;
  logic [23:0] last_read_addr;
  int unsigned last_read_size;
  string path;

  initial begin
    if (!$value$plusargs("FLASH=%s", path)) $fatal(1, "FLASH image is required");
    $readmemh(path, contents);
    foreach (contents[i])
      if ($isunknown(contents[i])) $fatal(1, "FLASH missing image byte %0d", i);
  end

  int unsigned clocks = 0;
  logic [31:0] header = '0;
  logic [23:0] address;
  logic miso_bit;
  bit drive_miso = 0;
  assign miso = (cs_n === 1'b0 && drive_miso) ? miso_bit : 1'bz;

  always @(posedge sck or posedge cs_n) begin
    if (cs_n !== 1'b0) begin
      if (clocks >= 32) begin
        if (clocks == 32 || (clocks - 32) % 8 != 0)
          $fatal(1, "FLASH partial READ address=%06h clocks=%0d", header[23:0], clocks);
        last_read_addr = header[23:0];
        last_read_size = (clocks-32)/8;
        transactions++;
        $display("FLASH_READ addr=%06h bytes=%0d", last_read_addr, last_read_size);
      end
      clocks = 0;
      header = '0;
    end else begin
      if (clocks < 32) begin
        if ($isunknown(mosi)) $fatal(1, "FLASH unknown MOSI in command/address bit %0d", clocks);
        header = {header[30:0], mosi};
        if (clocks == 7 && header[7:0] != 8'h03)
          $fatal(1, "FLASH unexpected opcode %02h", header[7:0]);
        if (clocks == 31) address = header[23:0];
      end else if (clocks % 8 == 7) begin
        if (address >= IMAGE_BYTES) $fatal(1, "FLASH read beyond smoke image %06h", address);
        bytes_read[address] = 1;
        address++;
      end
      clocks++;
    end
  end

  always @(negedge sck or posedge cs_n) begin
    if (cs_n !== 1'b0 || clocks < 32) drive_miso = 0;
    else begin
      drive_miso = 1;
      // The master can release CS on the falling edge following the last bit.
      // End-of-image is diagnosed only when the master actually clocks another byte.
      miso_bit = (address < IMAGE_BYTES) ? contents[address][7-(clocks % 8)] : 1'b1;
    end
  end
endmodule
