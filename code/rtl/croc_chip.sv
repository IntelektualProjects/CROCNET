module croc_chip
  (
   input wire  top_0,  // clk_i
   input wire  top_1,  // rst_ni
   input wire  top_2,  // scan_en_i
   input wire  top_3,  // scan_mode_i
   input wire  top_4,  // ref_clk_i
   input wire  top_5,  // tdi_i
   output wire  top_6,  // tdo_o
   input wire  top_7,  // unused 
   input wire  top_8,  // unused 
   input wire  top_9,  // unused 
   input wire  top_10, // unused 
   input wire  top_11, // unused 

   input wire  left_0,  // jtag_tck_i,
   input wire  left_1,  // jtag_trst_ni,,
   input wire  left_2,  // jtag_tms_i,,
   input wire  left_3,  // jtag_tdi_i,
   input wire  left_4,  // uart_rx_i,
   input wire  left_5,  // fetch_en_i,
   input wire  left_6,  // unused
   input wire  left_7,  // unused
   input wire  left_8,  // unused 
   input wire  left_9,  // unused  
   input wire  left_10, // unused 
   input wire  left_11, // unused 

   output wire bottom_0,  // jtag_tdo_o,
   output wire bottom_1,  // uart_tx_o,,
   output wire bottom_2,  // status_o,
   output wire bottom_3,  // gpio0_io,
   output wire bottom_4,  // gpio1_io,
   output wire bottom_5,  // unused
   output wire bottom_6,  // unused
   output wire bottom_7,  // unused
   output wire bottom_8,  // unused 
   input  wire bottom_9,  // unused  
   input wire  bottom_10, // unused 
   input wire  bottom_11, // unused 

   input wire  right_0,  // unused
   input wire  right_1,  // unused
   input wire  right_2,  // unused
   input wire  right_3,  // unused
   input wire  right_4,  // unused 
   input wire  right_5,  // unused 
   input wire  right_6,  // unused
   input wire  right_7,  // unused
   input wire  right_8,  // unused  
   input wire  right_9,  // unused  
   input wire  right_10, // unused 
   input wire  right_11, // unused 

   inout       VDDIO,
   inout       VSSIO,
   inout       VDD,
   inout       VSS
   );
 
   
    logic clk_i;
    logic rst_ni;
    logic ref_clk_i;
    logic testmode_i;

    logic jtag_tck_i;
    logic jtag_trst_ni;
    logic jtag_tms_i;
    logic jtag_tdi_i;
    logic jtag_tdo_o;

    logic fetch_en_i;
    logic status_o;

    localparam int unsigned GpioCount = 2;

    logic [GpioCount-1:0] gpio_i;
    logic [GpioCount-1:0] gpio_o;
    logic [GpioCount-1:0] gpio_out_en_o; // Output enable signal; 0 -> input, 1 -> output

    logic scan_en_i;
    logic scan_mode_i;
    //logic soc_scan_clk_i;
    logic tdi_i;
    logic tdo_o;

    wire tiehi = 1'b1;
    wire tielo = 1'b0;


     croc_soc #(
    .GpioCount( GpioCount )
  )
  i_croc_soc (
    .clk_i          ( clk_i      ),
    .rst_ni         ( rst_ni     ),
    .ref_clk_i      ( ref_clk_i  ),
    .testmode_i     ( testmode_i ),
    .fetch_en_i     ( fetch_en_i ),
    .status_o       ( status_o   ),

    .jtag_tck_i     ( jtag_tck_i   ),
    .jtag_tdi_i     ( jtag_tdi_i   ),
    .jtag_tdo_o     ( jtag_tdo_o   ),
    .jtag_tms_i     ( jtag_tms_i   ),
    .jtag_trst_ni   ( jtag_trst_ni ),

    .uart_rx_i      ( uart_rx_i ),
    .uart_tx_o      ( uart_tx_o ),

    .gpio_i         ( gpio_i        ),
    .gpio_o         ( gpio_o        ),
    .gpio_out_en_o  ( gpio_out_en_o ),

    .scan_en_i      ( scan_en_i  ),
    .scan_mode_i    ( scan_mode_i),
    .scan_clk_i     ( scan_clk_i ),
    .tdi_i      ( tdi_i  ),
    .tdo_o     ( tdo_o )
  );

`define PADIN(PADNAME, SIG) \
    PDDW0812SCDG IO_``PADNAME ( .I(tielo), .OEN(tiehi), .DS(tiehi), .PE(tiehi), .PAD(PADNAME), .C(SIG), .IE(tiehi) )

`define PADUNUSED(PADNAME) \
   PDDW0812SCDG IO_``PADNAME ( .I(tielo), .OEN(tiehi), .DS(tiehi), .PE(tiehi), .PAD(PADNAME), .C(), .IE(tiehi) )

`define PADOUT(PADNAME, SIG) \
    PDDW0812SCDG IO_``PADNAME ( .I(SIG), .OEN(tielo), .DS(tiehi), .PE(tiehi), .PAD(PADNAME), .C(), .IE(tielo) )
 
 `define PADINOUT(PADNAME, SIG_I, SIG_OEN, SIG_C) \
    PDDW0812SCDG IO_``PADNAME ( .I(SIG_I), .OEN(SIG_OEN), .DS(tiehi), .PE(tiehi), .PAD(PADNAME), .C(SIG_C), .IE(tielo) )
    
    //PDDW0812CDG  pad_gpio0_io (.I(soc_gpio_o[0]),.OEN(soc_gpio_out_en_o[0]),.DS(1'b1),.PE(1'b1),.PAD(gpio0_io),.C(soc_gpio_i[0]),.IE(1'b1));
    //PDDW0812CDG  pad_gpio1_io (.I(soc_gpio_o[1]),.OEN(soc_gpio_out_en_o[1]),.DS(1'b1),.PE(1'b1),.PAD(gpio1_io),.C(soc_gpio_i[1]),.IE(1'b1));


   `PADIN    (top_0, clk_i);
   `PADIN    (top_1, rst_ni);
   `PADIN    (top_2, scan_en_i);
   `PADIN    (top_3, scan_mode_i);
   `PADIN    (top_4, ref_clk_i);
   `PADIN    (top_5, tdi_i);
   `PADOUT   (top_6, tdo_o);
   `PADUNUSED(top_7);
   `PADUNUSED(top_8);
   `PADUNUSED(top_9);
   `PADUNUSED(top_10);
   `PADUNUSED(top_11);

   `PADIN    (left_0, jtag_tck_i);
   `PADIN    (left_1, jtag_trst_ni);
   `PADIN    (left_2, jtag_tms_i);
   `PADIN    (left_3, jtag_tdi_i);
   `PADIN    (left_4, uart_rx_i);
   `PADIN    (left_5, fetch_en_i);
   `PADUNUSED(left_6);
   `PADUNUSED(left_7);
   `PADUNUSED(left_8);
   `PADUNUSED(left_9);
   `PADUNUSED(left_10);
   `PADUNUSED(left_11);

   `PADOUT   (bottom_0, jtag_tdo_o);
   `PADOUT   (bottom_1, uart_tx_o);
   `PADOUT   (bottom_2, status_o);
   `PADINOUT   (bottom_3,gpio_o[0], gpio_out_en_o[0], gpio_i[0]);
   `PADINOUT   (bottom_4,gpio_o[1], gpio_out_en_o[1], gpio_i[1]);
   `PADUNUSED(bottom_5);
   `PADUNUSED(bottom_6);
   `PADUNUSED(bottom_7);
   `PADUNUSED(bottom_8);
   `PADUNUSED(bottom_9);
   `PADUNUSED(bottom_10);
   `PADUNUSED(bottom_11);
   
   `PADUNUSED(right_0);
   `PADUNUSED(right_1);
   `PADUNUSED(right_2);
   `PADUNUSED(right_3);
   `PADUNUSED(right_4);
   `PADUNUSED(right_5);
   `PADUNUSED(right_6);
   `PADUNUSED(right_7);
   `PADUNUSED(right_8);
   `PADUNUSED(right_9);
   `PADUNUSED(right_10);
   `PADUNUSED(right_11);

   PVDD1CDG IO_VDD_top(.VDD(VDD));
   PVSS1CDG IO_VSS_top(.VSS(VSS));
   PVDD1CDG IO_VDD_left(.VDD(VDD));
   PVSS1CDG IO_VSS_left(.VSS(VSS));
   PVDD1CDG IO_VDD_right(.VDD(VDD));
   PVSS1CDG IO_VSS_right(.VSS(VSS));
   PVDD1CDG IO_VDD_bottom(.VDD(VDD));
   PVSS1CDG IO_VSS_bottom(.VSS(VSS));

   PVDD2CDG IO_VDDIO_top(.VDDPST(VDDIO));
   PVSS2CDG IO_VSSIO_top(.VSSPST(VSSIO));
   PVDD2CDG IO_VDDIO_left(.VDDPST(VDDIO));
   PVSS2CDG IO_VSSIO_left(.VSSPST(VSSIO));
   PVDD2CDG IO_VDDIO_right(.VDDPST(VDDIO));
   PVSS2CDG IO_VSSIO_right(.VSSPST(VSSIO));
   PVDD2CDG IO_VDDIO_bottom(.VDDPST(VDDIO));
   PVSS2CDG IO_VSSIO_bottom(.VSSPST(VSSIO));

endmodule
                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   


