import binascii

# --- AES Constants (Unchanged) ---
SBOX = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
]
RCON = [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1B, 0x36]

# --- Helper Functions ---
def sub_bytes(state): return [SBOX[b] for b in state]
def add_round_key(s, k): return [a ^ b for a, b in zip(s, k)]
def xtime(a): return ((a << 1) ^ 0x1B) & 0xFF if (a & 0x80) else (a << 1)

def shift_rows(s):
    return [s[0], s[5], s[10], s[15],
            s[4], s[9], s[14], s[3],
            s[8], s[13], s[2],  s[7],
            s[12], s[1], s[6],  s[11]]

def mix_columns(s):
    out = [0] * 16
    for i in range(4):
        c = s[i*4 : i*4+4]
        out[i*4+0] = xtime(c[0]) ^ (xtime(c[1]) ^ c[1]) ^ c[2] ^ c[3]
        out[i*4+1] = c[0] ^ xtime(c[1]) ^ (xtime(c[2]) ^ c[2]) ^ c[3]
        out[i*4+2] = c[0] ^ c[1] ^ xtime(c[2]) ^ (xtime(c[3]) ^ c[3])
        out[i*4+3] = (xtime(c[0]) ^ c[0]) ^ c[1] ^ c[2] ^ xtime(c[3])
    return out
def key_expansion(key):
    w = list(key)
    
    print(f"\n{'ROUND':<9} | {'STEP':<12} | {'STATE'}")
    print("-" * 50)
    
    # Round 0 is just the original key
    print(f"Round  0 | Initial Key  | {''.join(f'{b:02x}' for b in w[:16])}")

    for i in range(4, 44):
        # The 'temp' word is the word we are currently processing
        temp = w[(i-1)*4 : i*4]
        round_idx = i // 4
        
        # Every 4th word undergoes the complex transformation
        if i % 4 == 0:
            # 1. RotWord
            temp = temp[1:] + temp[:1]
            print(f"Round {round_idx:2} | RotWord      | {''.join(f'{b:02x}' for b in temp)}")
            
            # 2. SubWord (S-Box)
            temp = [SBOX[b] for b in temp]
            print(f"Round {round_idx:2} | SubWord      | {''.join(f'{b:02x}' for b in temp)}")
            
            # 3. Rcon XOR
            temp[0] ^= RCON[round_idx]
            print(f"Round {round_idx:2} | Rcon XOR     | {''.join(f'{b:02x}' for b in temp)}")
        
        # 4. XOR with the word 4 positions back
        prev = w[(i-4)*4 : (i-3)*4]
        new_word = [a ^ b for a, b in zip(prev, temp)]
        w.extend(new_word)
        
        # Print the final word produced for this index
        word_hex = ''.join(f'{b:02x}' for b in new_word)
        print(f"Round {round_idx:2} | Word W[{i:02d}]    | {word_hex}")
        
        # Every 4 words, we have a complete 128-bit Round Key
        if i % 4 == 3:
            full_key = w[round_idx*16 : (round_idx+1)*16]
            print(f"Round {round_idx:2} | FULL KEY     | {''.join(f'{b:02x}' for b in full_key)}")
            print("-" * 50)

    return [w[i*16:(i+1)*16] for i in range(11)]
    
def print_step(round_idx, step_name, state):
    s_hex = "".join(f"{b:02x}" for b in state)
    print(f"Round {round_idx:2} | {step_name:12} | {s_hex}")

def aes_encrypt(plaintext_hex, key_hex):
    state = list(binascii.unhexlify(plaintext_hex))
    key = list(binascii.unhexlify(key_hex))
    round_keys = key_expansion(key)
    
    print(f"{'ROUND':<9} | {'STEP':<12} | {'STATE'}")
    print("-" * 50)

    # Initial Round
    state = add_round_key(state, round_keys[0])
    print_step(0, "AddRoundKey", state)
    
    # Rounds 1 to 9
    for i in range(1, 10):
        state = sub_bytes(state)
        print_step(i, "SubBytes", state)
        
        state = shift_rows(state)
        print_step(i, "ShiftRows", state)
        
        state = mix_columns(state)
        print_step(i, "MixColumns", state)
        
        state = add_round_key(state, round_keys[i])
        print_step(i, "AddRoundKey", state)
        
    # Final Round (No MixColumns)
    state = sub_bytes(state)
    print_step(10, "SubBytes", state)
    
    state = shift_rows(state)
    print_step(10, "ShiftRows", state)
    
    state = add_round_key(state, round_keys[10])
    print_step(10, "AddRoundKey", state)
    
    return "".join(f"{b:02x}" for b in state)

# --- Usage ---
pt = "f34481ec3cc627bacd5dc3fb08f273e6"
key = "00000000000000000000000000000000"
cipher = aes_encrypt(pt, key)
print(f"\nFinal Ciphertext: {cipher}")