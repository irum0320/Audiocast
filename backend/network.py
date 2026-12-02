"""LAN IP detection, QR SVG generation, and mDNS service advertisement."""

from __future__ import annotations

import logging
import socket

import qrcode
import qrcode.image.svg
from zeroconf import ServiceInfo
from zeroconf.asyncio import AsyncZeroconf

log = logging.getLogger("myaudiocast.network")


def get_lan_ip() -> str:
    """Determine the primary outbound LAN IPv4 address using a non-sending UDP probe."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        pass
    finally:
        sock.close()
    return "127.0.0.1"


def generate_qr_svg(url: str) -> str:
    """Generate a crisp inline SVG QR code for the given URL."""
    qr = qrcode.QRCode(
        version=None,
        error_correction=qrcode.constants.ERROR_CORRECT_M,
        box_size=8,
        border=2,
    )
    qr.add_data(url)
    qr.make(fit=True)
    img = qr.make_image(image_factory=qrcode.image.svg.SvgPathImage)
    return img.to_string(encoding="unicode")


class MdnsAdvertiser:
    """Advertises _myaudiocast._tcp.local. on the LAN via Zeroconf."""

    def __init__(self, host_ip: str, port: int, name: str | None = None) -> None:
        self._ip = host_ip
        self._port = port
        self._name = name or socket.gethostname() or "MyAudioCast"
        self._azc: AsyncZeroconf | None = None
        self._info: ServiceInfo | None = None

    async def start(self) -> None:
        try:
            self._azc = AsyncZeroconf()
            service_type = "_myaudiocast._tcp.local."
            service_name = f"{self._name}.{service_type}"
            self._info = ServiceInfo(
                service_type,
                service_name,
                addresses=[socket.inet_aton(self._ip)],
                port=self._port,
                properties={
                    b"version": b"1",
                    b"codecs": b"opus,pcm",
                    b"ws": b"/ws/receiver",
                },
                server=f"{self._name}.local.",
            )
            await self._azc.async_register_service(self._info)
            log.info("mDNS registered %s at %s:%d", service_name, self._ip, self._port)
        except Exception as exc:
            log.warning("mDNS advertisement unavailable: %s", exc)
            await self.stop()

    async def stop(self) -> None:
        if self._azc is not None:
            try:
                if self._info is not None:
                    await self._azc.async_unregister_service(self._info)
            except Exception:
                pass
            try:
                await self._azc.async_close()
            except Exception:
                pass
            self._azc = None
            self._info = None
