xrun -gui -elaborate -s +linedebug +access+rwc -timescale 1ps/1ps -sv +incdir+./hdl +define+SYNTHESIS -f ./src.args -q -top AES_top_hardened_tb
xrun -gui -R -input ./restore.tcl