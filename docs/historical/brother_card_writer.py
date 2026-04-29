#!/usr/bin/env python3
"""
Brother PE-190D Card Writer
Writes a card binary (.bin) to a Brother PE-190D embroidery card via USB.

Usage:
    python3 brother_card_writer.py <card_binary.bin>

Requirements:
    pip install pyusb
    On macOS, you may need to install libusb:
        brew install libusb

Protocol notes:
    VID/PID: 04f9:2100 (also 2101, 2102, 2103)
    Endpoints: Control EP0, Bulk OUT EP1 (0x01), Bulk IN EP2 (0x82)

    The card binary must be exactly the right size (the machine checks it).
    Chunk size: 12,954 bytes. Chunks are written sequentially.
    After all data, two commit writes activate the partition:
      - 3 bytes at offset 0x018e
      - 1 byte  at offset 0x0100 (the 'b' byte that completes "brother_sewing")
"""

import sys
import time
import usb.core
import usb.util

VENDOR_ID  = 0x04f9
PRODUCT_IDS = [0x2100, 0x2101, 0x2102, 0x2103]

EP_BULK_OUT = 0x01
EP_BULK_IN  = 0x82
EP_CONTROL  = 0

CHUNK_SIZE = 12954

COMMIT_OFFSET_1 = 0x018e
COMMIT_LEN_1    = 3
COMMIT_OFFSET_2 = 0x0100
COMMIT_LEN_2    = 1


def vendor_in(dev, request, length=64, wValue=0, wIndex=0):
    """Send a vendor IN control request and return the response bytes."""
    return dev.ctrl_transfer(
        0xC0,        # bmRequestType: vendor, device-to-host
        request,
        wValue,
        wIndex,
        length,
        timeout=5000,
    )


def vendor_out(dev, request, data, wValue=0, wIndex=0):
    """Send a vendor OUT control request with data."""
    dev.ctrl_transfer(
        0x40,        # bmRequestType: vendor, host-to-device
        request,
        wValue,
        wIndex,
        data,
        timeout=5000,
    )


def clear_endpoint(dev, ep):
    """Clear (reset) a USB endpoint (standard CLEAR_FEATURE request)."""
    dev.ctrl_transfer(
        0x02,   # bmRequestType: standard, endpoint
        0x01,   # bRequest: CLEAR_FEATURE
        0x00,   # wValue: endpoint halt
        ep,
        None,
        timeout=1000,
    )


def encode_addr(addr, length):
    """Encode address and length as 8 LE bytes for flash commands."""
    import struct
    return struct.pack('<II', addr, length)


def challenge_response(hash_bytes):
    """Compute wValue and wIndex from the 4-byte hash."""
    h = hash_bytes
    wV = (((h[3] + 0x84) & 0xFF) << 8) | ((h[1] + 0x3D) & 0xFF)
    wI = (((h[0] + 0x3B) & 0xFF) << 8) | ((h[2] + 0x41) & 0xFF)
    return wV, wI


def read_flash_region(dev, addr, length):
    """Read a region from flash."""
    vendor_in(dev, 0x06)
    vendor_in(dev, 0x0E, 1)
    vendor_in(dev, 0x03, 2)
    h = vendor_in(dev, 0x05, 4)
    wV, wI = challenge_response(h)
    vendor_in(dev, 0x07, 1, wValue=wV, wIndex=wI)
    clear_endpoint(dev, EP_BULK_IN)
    vendor_out(dev, 0x08, encode_addr(addr, length))
    data = bytearray()
    while len(data) < length:
        chunk = dev.read(EP_BULK_IN, min(64, length - len(data)), timeout=2000)
        data.extend(chunk)
    return bytes(data)


def write_chunk(dev, offset, data):
    """Write one chunk of data to flash at the given offset."""
    vendor_in(dev, 0x01, 1)
    vendor_in(dev, 0x0E, 1)
    h = vendor_in(dev, 0x05, 4)
    wV, wI = challenge_response(h)
    vendor_in(dev, 0x07, 1, wValue=wV, wIndex=wI)
    clear_endpoint(dev, EP_BULK_OUT)
    vendor_out(dev, 0x09, encode_addr(offset, len(data)))
    # Send data in 16-byte USB packets
    for i in range(0, len(data), 16):
        pkt = data[i:i+16]
        dev.write(EP_BULK_OUT, pkt, timeout=2000)


def find_device():
    for pid in PRODUCT_IDS:
        dev = usb.core.find(idVendor=VENDOR_ID, idProduct=pid)
        if dev is not None:
            return dev, pid
    return None, None


def main():
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <card_binary.bin>")
        sys.exit(1)

    bin_path = sys.argv[1]
    with open(bin_path, 'rb') as f:
        card_data = f.read()

    print(f"Card binary: {bin_path} ({len(card_data):,} bytes)")

    # Find device
    dev, pid = find_device()
    if dev is None:
        print("ERROR: Brother card writer not found (VID 04f9, PIDs 2100-2103)")
        print("  Make sure the device is connected and the card is inserted.")
        sys.exit(1)

    print(f"Found device: 04f9:{pid:04x}")

    # Detach kernel driver if needed (macOS doesn't usually need this)
    try:
        if dev.is_kernel_driver_active(0):
            dev.detach_kernel_driver(0)
    except Exception:
        pass

    # Claim interface
    try:
        usb.util.claim_interface(dev, 0)
    except Exception as e:
        print(f"ERROR: Cannot claim interface: {e}")
        print("  Try: sudo python3 brother_card_writer.py <file>")
        sys.exit(1)

    try:
        # ── PHASE 1: OPEN ────────────────────────────────────────────────────
        print("\nPhase 1: Open device...")
        vendor_in(dev, 0x01, 1)    # GET_STATUS
        clear_endpoint(dev, EP_BULK_IN)
        vendor_out(dev, 0x0A, bytes([0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00]))
        # Read 2 × 64B device ID packets
        dev.read(EP_BULK_IN, 64, timeout=2000)
        dev.read(EP_BULK_IN, 64, timeout=2000)
        print("  OK")

        # ── PHASE 2: READ EXISTING CARD (twice) ─────────────────────────────
        print("Phase 2: Reading existing card data...")
        READ_REGIONS = [
            (0x0000, 768),
            (0x0800, 255),
            (0x0a00, 16),
            (0x1000, 16),
        ]
        for _pass in range(2):
            for addr, length in READ_REGIONS:
                read_flash_region(dev, addr, length)
        print("  OK")

        # ── PHASE 3: ERASE ───────────────────────────────────────────────────
        print("Phase 3: Erasing card (~3.5s)...")
        sys.stdout.flush()
        vendor_in(dev, 0x02, 1, timeout=10000)   # WAIT_ERASE — blocks until done
        print("  OK")

        # ── PHASE 4: WRITE ───────────────────────────────────────────────────
        # Compute chunks: all data EXCEPT the two commit regions
        # The commit regions are written last (Phase 5).
        # We write the card data in CHUNK_SIZE blocks, leaving commit bytes as 0xFF.
        #
        # The actual card binary already has the commit bytes in place; we must
        # temporarily replace them with 0xFF before writing, then write them in
        # Phase 5.
        card_buf = bytearray(card_data)

        # Temporarily blank the commit bytes so they're written as 0xFF initially
        # (Offset 0x0100: the 'b' byte. Offset 0x018e: 3 bytes.)
        commit2_saved = card_buf[COMMIT_OFFSET_2 : COMMIT_OFFSET_2 + COMMIT_LEN_2]
        commit1_saved = card_buf[COMMIT_OFFSET_1 : COMMIT_OFFSET_1 + COMMIT_LEN_1]
        card_buf[COMMIT_OFFSET_2 : COMMIT_OFFSET_2 + COMMIT_LEN_2] = b'\xff' * COMMIT_LEN_2
        card_buf[COMMIT_OFFSET_1 : COMMIT_OFFSET_1 + COMMIT_LEN_1] = b'\xff' * COMMIT_LEN_1

        # Only skip trailing 4 metadata bytes for template-sized files.
        # Larger buffers (extended PEC) must be written in full.
        trailing = 4 if len(card_buf) == 103642 else 0
        total = len(card_buf) - trailing
        offset = 0
        chunk_num = 0
        print(f"Phase 4: Writing {total:,} bytes in {CHUNK_SIZE}-byte chunks...")
        while offset < total:
            chunk = card_buf[offset : offset + CHUNK_SIZE]
            write_chunk(dev, offset, chunk)
            offset += len(chunk)
            chunk_num += 1
            pct = offset * 100 // total
            print(f"  Chunk {chunk_num}: offset=0x{offset-len(chunk):05x}  {pct}%")
        print("  Write complete")

        # ── PHASE 5: COMMIT ──────────────────────────────────────────────────
        print("Phase 5: Committing...")

        # 5a: write 3-byte secondary commit at 0x018e
        write_chunk(dev, COMMIT_OFFSET_1, bytes(commit1_saved))
        print(f"  Secondary commit at 0x{COMMIT_OFFSET_1:04x}: OK")

        # 5b: write the 'b' byte at 0x0100 — activates "brother_sewing"
        write_chunk(dev, COMMIT_OFFSET_2, bytes(commit2_saved))
        print(f"  Primary commit at 0x{COMMIT_OFFSET_2:04x}: OK")

        print("\nDone. Card written successfully.")

    except usb.core.USBError as e:
        print(f"\nUSB error: {e}")
        sys.exit(1)
    finally:
        usb.util.release_interface(dev, 0)
        usb.util.dispose_resources(dev)


if __name__ == '__main__':
    main()
