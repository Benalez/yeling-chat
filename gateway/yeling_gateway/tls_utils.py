"""Self-signed TLS certificate generation and SHA-256 fingerprint pinning."""

from __future__ import annotations

import datetime as dt
import ipaddress
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID


def _cert_sha256(cert: x509.Certificate) -> str:
    return cert.fingerprint(hashes.SHA256()).hex().upper()


def ensure_tls_certificate(
    certs_dir: str | Path,
    extra_sans: list[str] | None = None,
) -> tuple[Path, Path, str]:
    """Ensure a self-signed TLS cert & key exist and return (cert_path, key_path, sha256_hex)."""
    directory = Path(certs_dir)
    directory.mkdir(parents=True, exist_ok=True)
    cert_path = directory / "server.crt"
    key_path = directory / "server.key"

    if cert_path.exists() and key_path.exists():
        cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
        return cert_path, key_path, _cert_sha256(cert)

    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = issuer = x509.Name(
        [
            x509.NameAttribute(NameOID.COMMON_NAME, "YelingChatGateway"),
            x509.NameAttribute(NameOID.ORGANIZATION_NAME, "YelingPrivateCompanion"),
        ]
    )

    san_items: list[x509.GeneralName] = []
    seen: set[str] = set()
    for raw in ["127.0.0.1", "localhost", *(extra_sans or [])]:
        item = str(raw).strip()
        if not item or item in seen:
            continue
        seen.add(item)
        try:
            ip = ipaddress.ip_address(item)
            san_items.append(x509.IPAddress(ip))
        except ValueError:
            san_items.append(x509.DNSName(item))

    now = dt.datetime.now(dt.timezone.utc)
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(private_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - dt.timedelta(minutes=5))
        .not_valid_after(now + dt.timedelta(days=3650))
        .add_extension(
            x509.SubjectAlternativeName(san_items),
            critical=False,
        )
        .add_extension(
            x509.BasicConstraints(ca=False, path_length=None),
            critical=True,
        )
        .sign(private_key, hashes.SHA256())
    )

    key_bytes = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    )
    cert_bytes = cert.public_bytes(serialization.Encoding.PEM)

    key_path.write_bytes(key_bytes)
    cert_path.write_bytes(cert_bytes)
    return cert_path, key_path, _cert_sha256(cert)
