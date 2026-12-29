# AI Agent Guidelines: Secure Hardware Development

## 1. Architectural Constraints
* **Masking Integrity:** This project utilizes HPC (Hardware Private Circuits) and DOM (Domain Oriented Masking). 
* **Zero Leakage:** No combinational paths may exist between shares of the same secret variable.
* **Control Logic:** Stall and valid signals must be applied to masked stages without violating the "Independent Leakage" or "Glitch-Resistance" properties.

## 2. Mandatory Gadget Usage
* **Prohibited Syntax:** Do not use behavioral operators (`&`, `|`, `^`, `*`, `+`) or direct register inference (`always_ff @(posedge clk) q <= d;`) for any logic that touches secret shares. Do not use MSKreg_en. Only use MSKreg with blanking.
* **Allowed Gadgets:** All available hardware primitives are available in the `/rtl/gadgets` directory. 
* **Reference Library:**
    - **Registers:** Use gadgets from `/gadgets/reg_masked.v` (or equivalent).
    - **Logic:** Use secure gadgets (e.g., `DOM_AND`, `HPC_XOR`) for all bitwise operations.
    - **Muxing:** Use secure, glitch-free multiplexer gadgets for flow control.
    - **Others:** Find other available gadgets in the gadgets directroy as well

## 3. Tooling & Handshakes
* When implementing Ready/Valid handshakes, ensure the "Ready" signal does not create a timing path that collapses the security barriers (e.g., via operand gating that interacts with multiple shares).
* Always maintain existing Physical Separation (attr) and Gating signals.