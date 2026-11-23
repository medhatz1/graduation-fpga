import hashlib
import numpy as np
import matplotlib.pyplot as plt
from PIL import Image
from skimage.metrics import structural_similarity as ssim

# --- 0. HARDWARE CONSTANTS ---
INITIAL_BASE_SEED_X = 16384  # 0.25 in Q16
INITIAL_BASE_SEED_Y = 6553   # 0.10 in Q16
LFSR_INITIAL_SEED   = 0xACE1 
LFSR_POLYS          = [0xB400, 0x8016, 0x8021, 0x820A]

A_Q16 = 91750
B_Q16 = 19660
ONE_Q16 = 65536

def force_int32(val):
    return np.int32(val)

# --- 1. HARDWARE-ACCURATE GENERATOR ---
def generate_henon_hardware_accurate(seed_x, seed_y, lfsr_seed, length):
    key_bytes = np.zeros(length, dtype=np.uint8)
    shift_amts = np.zeros(length, dtype=np.uint8)
    x = force_int32(seed_x)
    y = force_int32(seed_y)
    lfsr_state = np.uint16(lfsr_seed)
    
    for i in range(length):
        poly_idx = (int(abs(y)) & 0x3000) >> 12
        current_poly = LFSR_POLYS[poly_idx]
        lsb = lfsr_state & 1
        lfsr_state = np.uint16(lfsr_state >> 1)
        if lsb == 1:
            lfsr_state ^= np.uint16(current_poly)
            
        b_lfsr = force_int32(lfsr_state & 0x07)
        x_sq = force_int32((int(x) * int(x)) >> 16)
        ax2  = force_int32((A_Q16 * int(x_sq)) >> 16)
        x_next = force_int32(ONE_Q16 - ax2 + y + b_lfsr)
        y_next = force_int32((B_Q16 * int(x)) >> 16)
        
        kb = (int(x_next) & 0xFF) ^ ((int(x_next) >> 16) & 0xFF)
        sa = int(abs(x_next)) & 0x0F
        
        key_bytes[i] = kb
        shift_amts[i] = sa
        x, y = x_next, y_next
        
    return key_bytes, shift_amts

# --- 2. HARDWARE-FRIENDLY CONFUSION ---
def hardware_friendly_confusion(flat_data, shift_seq, block_size=16, reverse=False):
    permuted = np.zeros_like(flat_data)
    num_blocks = len(flat_data) // block_size
    for i in range(num_blocks):
        start_idx = i * block_size
        end_idx = start_idx + block_size
        block = flat_data[start_idx:end_idx]
        shift_amount = int(shift_seq[start_idx])
        if reverse: shift_amount = -shift_amount
        permuted[start_idx:end_idx] = np.roll(block, shift_amount)
    remainder = len(flat_data) % block_size
    if remainder > 0:
        permuted[-remainder:] = flat_data[-remainder:]
    return permuted

# --- 3. PROCESSING FUNCTIONS ---
def encrypt_image(image_path):
    # Load and convert to RGB
    img = Image.open(image_path).convert('RGB')
    img_array = np.array(img)
    shape = img_array.shape
    
    # Pre-processing: Quantize as bytes
    flat = img_array.flatten()
    
    # Dynamic Seed Generation
    hasher = hashlib.sha256()
    hasher.update(flat.tobytes())
    hash_res = hasher.hexdigest()
    hash_val_x = int(hash_res[:3], 16) % 1024
    hash_val_y = int(hash_res[3:6], 16) % 1024
    active_seed_x = force_int32(hash_val_x ^ INITIAL_BASE_SEED_X)
    active_seed_y = force_int32(hash_val_y ^ INITIAL_BASE_SEED_Y)
    
    # Key Generation
    keys, shifts = generate_henon_hardware_accurate(active_seed_x, active_seed_y, LFSR_INITIAL_SEED, len(flat))
    
    # Encryption: Confusion -> Diffusion
    confused = hardware_friendly_confusion(flat, shifts, block_size=16, reverse=False)
    cipher_flat = np.bitwise_xor(confused, keys)
    
    return cipher_flat.reshape(shape), (active_seed_x, active_seed_y), img_array

def decrypt_image(cipher_array, seeds):
    shape = cipher_array.shape
    flat_cipher = cipher_array.flatten()
    
    # Re-generate Key
    keys, shifts = generate_henon_hardware_accurate(seeds[0], seeds[1], LFSR_INITIAL_SEED, len(flat_cipher))
    
    # Decryption: Reverse Diffusion -> Reverse Confusion
    decipher_flat = np.bitwise_xor(flat_cipher, keys)
    original_flat = hardware_friendly_confusion(decipher_flat, shifts, block_size=16, reverse=True)
    
    return original_flat.reshape(shape)

# --- 4. EXECUTION WRAPPER ---
def run_image_crypto_pipeline(image_path):
    # Step 1: Encrypt
    encrypted_img, seeds, original_img = encrypt_image(image_path)
    
    # Step 2: Decrypt
    decrypted_img = decrypt_image(encrypted_img, seeds)
    
    # Calculate SSIM for verification
    score = ssim(original_img, decrypted_img, channel_axis=2)
    
    # Step 3: Visualization
    plt.figure(figsize=(15, 5))
    
    plt.subplot(1, 3, 1)
    plt.title("Original Photo")
    plt.imshow(original_img)
    plt.axis('off')
    
    plt.subplot(1, 3, 2)
    plt.title("Encrypted Result")
    plt.imshow(encrypted_img)
    plt.axis('off')
    
    plt.subplot(1, 3, 3)
    plt.title(f"Decrypted Result\nSSIM: {score:.4f}")
    plt.imshow(decrypted_img)
    plt.axis('off')
    
    plt.tight_layout()
    plt.show()
    
    # Optional: Save results
    Image.fromarray(encrypted_img).save("encrypted_output.png")
    Image.fromarray(decrypted_img).save("decrypted_output.png")
    print(f"Seeds used: X={seeds[0]}, Y={seeds[1]}")

# Usage:
run_image_crypto_pipeline("image.jpeg")
