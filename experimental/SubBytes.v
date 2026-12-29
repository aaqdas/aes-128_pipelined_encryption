  /*
  Project        : AES
  Standard doc.  : FIPS 197
  Module name    : SubBytes block
  Dependancy     :
  Design doc.    : 
  References     : 
  Description    : uses SBox module to substitute every bytein the 128bit data
  Owner          : Amr Salah
  */
  `define GENUS_SYNTHESIS
  `timescale 1 ns/1 ps

  module SubBytes
  #
  (
  parameter DATA_W   = 128,            //data width
  parameter NO_BYTES = DATA_W >> 3,  //no of bytes = data width / 8
  parameter d        = 2               // number of shares  
  )
  (
    input clk,                        //system clock
    input reset,                      //asynch active low reset
    input valid_in,                   //input valid signal  
    input [d * DATA_W - 1 : 0] data_in,   //input data
    output valid_out,                      //output valid signal
    output [d * DATA_W - 1 : 0] data_out,  //output data
    output [(NO_BYTES*4)*d*(d-1)-1:0]   rnd_bus0w,  // rnd_bus0 = 4*d*(d-1) bits = 4 * 2 = 8
    output [(NO_BYTES*2)*d*(d-1)-1:0]   rnd_bus1w,  // rnd_bus1 = 2*d*(d-1) bits = 2 * 2 = 4
    output [(NO_BYTES*4)*d*(d-1)-1:0]   rnd_bus2w,  // rnd_bus2 = 4*d*(d-1) bits = 4 * 2 = 8 
    output [(NO_BYTES*8)*d*(d-1)-1:0]   rnd_bus3w   // rnd_bus3 = 8*d*(d-1) bits = 8 * 2 = 16
  )
  ;

  reg valid_in_sync;
  reg valid_out;
  

  generate
  genvar i;
  for(i=0;i<NO_BYTES;i=i+1) begin: sbox
      SBox #(.d(d)) U_SBOX (
          .clk(clk),
          .reset(reset),
          .valid_in(valid_in),
          .sh_data_in(data_in[i*8+: 8*d]),
          .sh_data_out(data_out[i*8+: 8*d]),
          .rnd_bus0w(rnd_bus0w[i*4*d*(d-1)+: 4*d*(d-1)]),
          .rnd_bus1w(rnd_bus1w[i*2*d*(d-1)+: 2*d*(d-1)]),
          .rnd_bus2w(rnd_bus2w[i*4*d*(d-1)+: 4*d*(d-1)]),
          .rnd_bus3w(rnd_bus3w[i*8*d*(d-1)+: 8*d*(d-1)])
      );
  end
  endgenerate 


  always @(posedge clk or negedge reset) begin
    if(!reset) begin
      valid_out <= 1'b0;
      valid_in_sync <= 1'b0;
    end else begin
      valid_in_sync <= valid_in;
      valid_out <= valid_in_sync; 
    end
  end   


  endmodule




