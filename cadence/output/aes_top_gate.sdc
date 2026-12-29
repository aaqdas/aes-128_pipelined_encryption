# ####################################################################

#  Created by Genus(TM) Synthesis Solution 25.11-s095_1 on Thu Apr 30 06:45:02 EDT 2026

# ####################################################################

set sdc_version 2.0

set_units -capacitance 1fF
set_units -time 1ps

# Set the current design
current_design AES_Top_Hardened

create_clock -name "clk" -period 900.0 -waveform {0.0 450.0} [get_ports clk]
set_clock_gating_check -setup 0.0 
