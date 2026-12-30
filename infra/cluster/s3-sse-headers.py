#!/usr/bin/env python3
"""Sign a request for one object with our own encryption key (SSE-C, #1035) and print it as curl
config lines. Used by s3_request in scw-backup-common.sh:

    s3-sse-headers.py <method> <url> <region> <SHA-256 of the body>

The access key, the secret key and the encryption key (base64) come on stdin, one a line. The URL
has no query, and its path needs no encoding.

Why not curl's --aws-sigv4: 8.5.0 (Ubuntu 24.04, so WSL and GitHub's runners) signs the header
`...-customer-key-md5` before `...-customer-key`, and a store refuses the request.
"""

import base64
import hashlib
import hmac
import sys
import urllib.parse
from datetime import datetime, timezone


def main(method, url, region, body_hash):
    access, secret, sse = sys.stdin.read().split()
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    customer = "x-amz-server-side-encryption-customer-"
    added = {
        "x-amz-date": stamp,
        customer + "algorithm": "AES256",
        customer + "key": sse,
        customer + "key-md5": base64.b64encode(hashlib.md5(base64.b64decode(sse)).digest()).decode(),
    }
    parts = urllib.parse.urlsplit(url)
    signed = sorted({**added, "host": parts.netloc, "x-amz-content-sha256": body_hash}.items())
    names = ";".join(name for name, _ in signed)
    request = "\n".join([method, parts.path, "", "".join(f"{n}:{v}\n" for n, v in signed), names,
                         body_hash])
    scope = f"{stamp[:8]}/{region}/s3/aws4_request"
    text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(request.encode()).hexdigest()])
    key = f"AWS4{secret}".encode()
    for part in scope.split("/"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    added["Authorization"] = (f"AWS4-HMAC-SHA256 Credential={access}/{scope},SignedHeaders={names},"
                              f"Signature={hmac.new(key, text.encode(), hashlib.sha256).hexdigest()}")
    for name, value in added.items():
        print(f'header = "{name}: {value}"')


if __name__ == "__main__":
    main(*sys.argv[1:])
