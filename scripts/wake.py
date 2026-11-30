#!/usr/bin/env python3
"""Send a wake-on-LAN magic packet. Standard library only.

Usage: scripts/wake.py MAC [BROADCAST_ADDRESS]     send it (UDP port 9), three times
       scripts/wake.py --hex MAC                   print the packet as hex and send nothing

A magic packet is six bytes of 0xFF followed by the machine's hardware address sixteen times.
It only works when wake-on-LAN is switched on in the machine's firmware and for its network
card, and when the machine is on the same network segment as the sender.
"""
import re
import socket
import sys


def packet(mac):
    digits = re.sub(r"[^0-9A-Fa-f]", "", mac)
    if len(digits) != 12:
        sys.exit(f"not a hardware address: {mac}")
    return b"\xff" * 6 + bytes.fromhex(digits) * 16


def main(argv):
    if len(argv) == 2 and argv[0] == "--hex":
        print(packet(argv[1]).hex())
        return 0
    if not 1 <= len(argv) <= 2:
        sys.exit(__doc__.strip())
    data = packet(argv[0])
    targets = {"255.255.255.255", *(argv[1:])}
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        for _ in range(3):
            for target in targets:
                sock.sendto(data, (target, 9))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
