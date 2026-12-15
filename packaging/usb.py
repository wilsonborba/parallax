#!/usr/bin/env python3
"""Carry Parallax control and video over one authorized USB debugging device."""

import asyncio
import os
import socket
import struct
import subprocess
import sys
from contextlib import ExitStack
from pathlib import Path
from urllib.parse import urlsplit

CONTROL_PORT = 17400
STREAM_PORTS = range(17401, 17404)
LOOPBACK = "127.0.0.1"


def host_control_port():
    path = Path(os.getenv("PRLX_SOCKET_PATH", "~/.local/share/prlx/prlx.sock")).expanduser()
    with socket.socket(socket.AF_UNIX) as status:
        status.settimeout(3)
        status.connect(str(path))
        status.sendall(b"status\n")
        with status.makefile("rb") as reply:
            fields = dict(word.split("=", 1) for word in reply.readline(4096).decode().split())
        port = urlsplit(fields["qr"]).port
        if port is None:
            raise ValueError("Host has no pairing endpoint")
        return port


class VideoRelay(asyncio.DatagramProtocol):
    def __init__(self):
        self.client = None

    async def accept(self, reader, writer):
        if self.client:
            self.client.close()
        self.client = writer
        try:
            await reader.read(1)
        except ConnectionError:
            pass
        finally:
            if self.client is writer:
                self.client = None
            writer.close()

    def datagram_received(self, packet, address):
        client = self.client
        if client is None or client.is_closing():
            return
        if client.transport.get_write_buffer_size() > 1024 * 1024:
            client.close()
            return
        client.write(struct.pack("!H", len(packet)) + packet)


def reverse(*args, check=True):
    subprocess.run(["adb", "-d", "reverse", *args], check=check)


async def run():
    loop = asyncio.get_running_loop()
    control = host_control_port()
    with ExitStack() as resources:
        for port in STREAM_PORTS:
            relay = VideoRelay()
            udp, _ = await loop.create_datagram_endpoint(lambda: relay, local_addr=(LOOPBACK, port))
            resources.callback(udp.close)
            server = await asyncio.start_server(relay.accept, LOOPBACK, port)
            resources.callback(server.close)
        for device_port, host_port in [(CONTROL_PORT, control), *((p, p) for p in STREAM_PORTS)]:
            name = f"tcp:{device_port}"
            reverse("--no-rebind", name, f"tcp:{host_port}")
            resources.callback(reverse, "--remove", name, check=False)
        print("USB ready. Select Use USB cable on the headset, scan the host QR or enter PIN/fingerprint, and start streaming.", flush=True)
        print("Press Ctrl+C to disconnect.", flush=True)
        await asyncio.Future()


if __name__ == "__main__":
    try:
        asyncio.run(run())
    except KeyboardInterrupt:
        pass
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"USB setup failed: {error}. Open Parallax Host and connect one authorized USB device.")
